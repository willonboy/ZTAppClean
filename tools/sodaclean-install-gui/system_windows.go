//go:build windows

// Author: by zt

package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
)

type platformSystem struct {
	mu       sync.Mutex
	cliCache string
}

func newSystem() system { return &platformSystem{} }

func (s *platformSystem) LocateCLI() (string, error) {
	if override := os.Getenv(cliEnvironmentKey); override != "" {
		if fileIsExecutable(override) {
			return override, nil
		}
		return "", fmt.Errorf("未找到安装组件")
	}
	s.mu.Lock()
	cached := s.cliCache
	s.mu.Unlock()
	if cached != "" && fileIsExecutable(cached) {
		return cached, nil
	}
	// The Windows GUI ships as a single exe with the CLI embedded. Avoid
	// executing an arbitrary same-named binary from PATH when extraction fails.
	path, err := s.extractEmbeddedCLI()
	if err != nil || path == "" {
		return "", fmt.Errorf("未找到安装组件")
	}
	s.mu.Lock()
	s.cliCache = path
	s.mu.Unlock()
	return path, nil
}

func (s *platformSystem) extractEmbeddedCLI() (string, error) {
	if len(embeddedCLI) == 0 {
		return "", fmt.Errorf("未内置安装组件")
	}
	sum := sha256.Sum256(embeddedCLI)
	name := "sodaclean-install-" + hex.EncodeToString(sum[:])[:12] + ".exe"
	base := strings.TrimSpace(os.Getenv("LOCALAPPDATA"))
	if base == "" {
		dir, err := os.UserConfigDir()
		if err != nil {
			return "", err
		}
		base = filepath.Join(dir, "sodaclean-install")
	} else {
		base = filepath.Join(base, "sodaclean-install")
	}
	dir := filepath.Join(base, "bin")
	target := filepath.Join(dir, name)
	if fi, err := os.Stat(target); err == nil && !fi.IsDir() && fi.Size() == int64(len(embeddedCLI)) {
		return target, nil
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	tmp, err := os.CreateTemp(dir, ".cli-*")
	if err != nil {
		return "", err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(embeddedCLI); err != nil {
		tmp.Close()
		os.Remove(tmpName)
		return "", err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpName)
		return "", err
	}
	if err := os.Rename(tmpName, target); err != nil {
		os.Remove(tmpName)
		if fileIsExecutable(target) {
			return target, nil
		}
		return "", err
	}
	cleanupOldCLI(dir, filepath.Base(target))
	return target, nil
}

func cleanupOldCLI(dir, keep string) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		if name == keep || !strings.HasPrefix(name, "sodaclean-install-") || !strings.HasSuffix(name, ".exe") {
			continue
		}
		_ = os.Remove(filepath.Join(dir, name))
	}
}

func (s *platformSystem) OpenLoginConsole(cliPath, email, dataRoot string) error {
	script, err := windowsLoginScript(cliPath, email)
	if err != nil {
		return err
	}
	dir := filepath.Join(dataRoot, "login")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if entries, readErr := os.ReadDir(dir); readErr == nil {
		for _, entry := range entries {
			if strings.HasPrefix(entry.Name(), "login-") {
				_ = os.Remove(filepath.Join(dir, entry.Name()))
			}
		}
	}
	var suffix [8]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		return err
	}
	path := filepath.Join(dir, "login-"+hex.EncodeToString(suffix[:])+".bat")
	if err := os.WriteFile(path, []byte(script), 0o600); err != nil {
		return err
	}
	cmd := exec.Command("cmd.exe", "/c", "start", "", path)
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}
