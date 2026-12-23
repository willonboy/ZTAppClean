//go:build !windows

// Author: by zt

package main

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

type platformSystem struct{}

func newSystem() system { return &platformSystem{} }

func (s *platformSystem) LocateCLI() (string, error) {
	return locateCLIFromEnvironment()
}

func (s *platformSystem) OpenLoginConsole(cliPath, email, dataRoot string) error {
	dir := filepath.Join(dataRoot, "login")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if entries, err := os.ReadDir(dir); err == nil {
		for _, entry := range entries {
			if strings.HasPrefix(entry.Name(), "login-") {
				_ = os.Remove(filepath.Join(dir, entry.Name()))
			}
		}
	}
	if runtime.GOOS != "darwin" {
		return fmt.Errorf("当前系统不支持打开登录终端")
	}
	var suffix [8]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		return err
	}
	path := filepath.Join(dir, "login-"+hex.EncodeToString(suffix[:])+".command")
	if err := os.WriteFile(path, []byte(unixLoginScript(cliPath, email)), 0o700); err != nil {
		return err
	}
	if _, err := exec.LookPath("open"); err != nil {
		return fmt.Errorf("无法打开终端")
	}
	return exec.Command("open", "-a", "Terminal", path).Start()
}
