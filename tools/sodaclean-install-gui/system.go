// Author: by zt

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
)

const cliEnvironmentKey = "SODACLEAN_INSTALL_CLI"

type system interface {
	LocateCLI() (string, error)
	OpenLoginConsole(cliPath, email, dataRoot string) error
}

func defaultDataRoot() (string, error) {
	if runtime.GOOS == "windows" {
		if local := os.Getenv("LOCALAPPDATA"); local != "" {
			return filepath.Join(local, "sodaclean-install", "gui"), nil
		}
	}
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "sodaclean-install", "gui"), nil
}

func locateCLIFromEnvironment() (string, error) {
	if env := os.Getenv(cliEnvironmentKey); env != "" {
		if fileIsExecutable(env) {
			return env, nil
		}
		return "", fmt.Errorf("未找到安装组件")
	}
	var candidates []string
	if exe, err := os.Executable(); err == nil {
		dir := filepath.Dir(exe)
		candidates = append(candidates, filepath.Join(dir, "sodaclean-install.exe"))
		if runtime.GOOS != "windows" {
			candidates = append(candidates, filepath.Join(dir, "sodaclean-install"))
		}
	}
	name := "sodaclean-install"
	if runtime.GOOS == "windows" {
		name = "sodaclean-install.exe"
	}
	for _, dir := range filepath.SplitList(os.Getenv("PATH")) {
		if dir == "" {
			continue
		}
		candidates = append(candidates, filepath.Join(dir, name))
	}
	seen := map[string]bool{}
	for _, candidate := range candidates {
		if seen[candidate] {
			continue
		}
		seen[candidate] = true
		if fileIsExecutable(candidate) {
			return candidate, nil
		}
	}
	return "", fmt.Errorf("未找到安装组件")
}
