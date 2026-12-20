//go:build darwin

// Author: by zt

package main

import (
	"os"
	"path/filepath"
)

// defaultSpec returns the stable macOS configuration. The pinned cider asset
// hashes are verified before the binary is executed.
func defaultSpec() platformSpec {
	return platformSpec{
		GOOS:            "darwin",
		DisplayName:     "macOS",
		SupportLevel:    "stable",
		CiderBinaryName: "cider",
		ArchiveKind:     "tar.gz",
		Assets: map[string]ciderAsset{
			"arm64": {
				URL:    "https://github.com/Battzz/cider-cli/releases/download/v0.1.6/cider-aarch64-apple-darwin.tar.gz",
				SHA256: "4d2b127fed60e891dcf1a554af05ff175f98f46a4be0dbeefda87f85183d3a9a",
			},
			"amd64": {
				URL:    "https://github.com/Battzz/cider-cli/releases/download/v0.1.6/cider-x86_64-apple-darwin.tar.gz",
				SHA256: "da470d9fbdf7b44e1855a9d638ac76703029957e21031e7fc9feadfed03eb98f",
			},
		},
		Notes: []string{
			"macOS 为稳定支持平台：直接使用系统 usbmuxd 与预编译 cider，无需安装 Xcode 或 Homebrew。",
			"仍需要 iPhone/iPad 在首次连接时点“信任”，并在系统设置中开启开发者模式。",
		},
	}
}

func platformDataRoot() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Library", "Application Support", "ztappclean-install"), nil
}
