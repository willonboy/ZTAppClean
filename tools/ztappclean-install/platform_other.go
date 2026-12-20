//go:build !darwin && !windows

// Author: by zt

package main

import (
	"os"
	"path/filepath"
)

// defaultSpec marks unsupported platforms so the package still compiles for
// development or CI checks outside macOS and Windows.
func defaultSpec() platformSpec {
	return platformSpec{
		GOOS:            "other",
		DisplayName:     "当前系统",
		SupportLevel:    "unsupported",
		CiderBinaryName: "cider",
		ArchiveKind:     "tar.gz",
		Assets:          map[string]ciderAsset{},
		Notes: []string{
			"当前平台没有预编译 cider 资源，请改用 macOS（稳定）或 Windows（实验性）。",
		},
	}
}

func platformDataRoot() (string, error) {
	dir, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "ztappclean-install"), nil
}
