//go:build windows

// Author: by zt

package main

import (
	"os"
	"path/filepath"
)

// defaultSpec returns the experimental Windows configuration. Keeping Windows
// details in this build-tagged file ensures changes cannot affect macOS builds.
func defaultSpec() platformSpec {
	return platformSpec{
		GOOS:            "windows",
		DisplayName:     "Windows",
		SupportLevel:    "experimental",
		CiderBinaryName: "cider.exe",
		ArchiveKind:     "zip",
		Assets: map[string]ciderAsset{
			"amd64": {
				URL:    "https://github.com/Battzz/cider-cli/releases/download/v0.1.6/cider-x86_64-pc-windows-msvc.zip",
				SHA256: "417c5d11c701edd27bcc067e5ff46eebc2f9234354858987bebb15c05fa0c00a",
			},
		},
		Notes: []string{
			"Windows 为实验性支持：已交叉编译 CLI 并校验 cider 预编译包，但尚未在真实 Windows + iPhone 环境完成端到端签名安装验收。",
			"如 Windows 流程受阻，请改用 macOS 稳定方案；该路径不会影响 macOS 构建与使用。",
			"若运行 cider 提示缺少 VCRUNTIME140.dll，请安装 Microsoft Visual C++ 2015-2022 Redistributable (x64) 后重试。",
		},
		DriverHint: "请先安装 Apple 设备驱动（iTunes 或 Microsoft Store 的 Apple Devices），确认 Apple Mobile Device Service 已启动，再重新连接并解锁设备。",
	}
}

func platformDataRoot() (string, error) {
	if local := os.Getenv("LOCALAPPDATA"); local != "" {
		return filepath.Join(local, "ztappclean-install"), nil
	}
	dir, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "ztappclean-install"), nil
}
