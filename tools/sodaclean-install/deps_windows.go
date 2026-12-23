//go:build windows

// Author: by zt

package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const (
	vcRedistURL          = "https://aka.ms/vs/17/release/vc_redist.x64.exe"
	appleDevicesStoreID  = "9NP83LWLPZ9K"
	appleDevicesStoreURL = "ms-windows-store://pdp/?ProductId=" + appleDevicesStoreID
	appleServiceName     = "Apple Mobile Device Service"
	vcRedistDownloadName = "vc_redist.x64.exe"
	powerShellExecutable = "powershell.exe"
)

type windowsDependencyManager struct{}

func platformDependencyManager() dependencyManager { return windowsDependencyManager{} }

func (windowsDependencyManager) Supported() bool { return true }

func (windowsDependencyManager) Probe(a *installer) []dependencyStatus {
	return []dependencyStatus{probeVCRuntime(), probeAppleService(a)}
}

func probeVCRuntime() dependencyStatus {
	status := dependencyStatus{
		ID:             depVCRuntime,
		Title:          "Microsoft Visual C++ 运行库",
		Action:         depActionInstall,
		CanAutoInstall: true,
		Hint:           "安装时需要 Windows 管理员授权（UAC）。",
	}
	systemRoot := strings.TrimSpace(os.Getenv("SystemRoot"))
	if systemRoot == "" {
		systemRoot = `C:\Windows`
	}
	dll := filepath.Join(systemRoot, "System32", "VCRUNTIME140.dll")
	if fi, err := os.Stat(dll); err == nil && !fi.IsDir() {
		status.Installed = true
		status.Ready = true
		status.Status = depStatusOK
		status.Action = depActionNone
		status.Detail = "运行库已就绪。"
		return status
	}
	status.Status = depStatusMissing
	status.Detail = "未检测到 VCRUNTIME140.dll，签名组件需要它才能运行。"
	return status
}

func probeAppleService(a *installer) dependencyStatus {
	out, err := a.runner.Output("sc.exe", "query", appleServiceName)
	lower := strings.ToLower(out)
	if err != nil {
		if strings.Contains(out, "1060") || strings.Contains(lower, "does not exist") || strings.Contains(out, "指定的服务未安装") {
			return dependencyStatus{
				ID:             depAppleDevices,
				Title:          "Apple 设备驱动与服务",
				Status:         depStatusMissing,
				Detail:         "未安装 Apple Mobile Device Service，Windows 无法通过 USB 发现并连接 iPhone/iPad。",
				Action:         depActionInstall,
				CanAutoInstall: true,
				Hint:           appleDevicesHint(a),
			}
		}
		detail := strings.TrimSpace(out)
		if detail == "" {
			detail = err.Error()
		}
		return dependencyStatus{
			ID:             depAppleService,
			Title:          "Apple 设备驱动与服务",
			Status:         depStatusUnknown,
			Detail:         "无法读取 Apple Mobile Device Service 状态：" + detail,
			Action:         depActionNone,
			CanAutoInstall: false,
		}
	}
	status := dependencyStatus{
		ID:             depAppleService,
		Title:          "Apple 设备驱动与服务",
		Action:         depActionNone,
		CanAutoInstall: true,
	}
	upper := strings.ToUpper(out)
	if strings.Contains(upper, "RUNNING") {
		status.Installed = true
		status.Ready = true
		status.Status = depStatusOK
		status.Detail = "Apple Mobile Device Service 正在运行。"
		return status
	}
	if strings.Contains(upper, "STOPPED") || strings.Contains(upper, "PAUSED") || strings.Contains(upper, "START_PENDING") {
		status.Installed = true
		status.Status = depStatusStopped
		status.Action = depActionStart
		status.Detail = "Apple Mobile Device Service 已安装但未运行，Windows 无法发现 iPhone/iPad。"
		status.Hint = "启动服务需要 Windows 管理员授权（UAC）。"
		return status
	}
	status.Status = depStatusUnknown
	status.CanAutoInstall = false
	status.Detail = "无法确认 Apple Mobile Device Service 状态：" + strings.TrimSpace(out)
	return status
}

func appleDevicesHint(a *installer) string {
	if _, err := a.runner.Output("winget", "--version"); err == nil {
		return "将优先通过 winget 安装 Microsoft Store 的 Apple Devices；winget 不可用时打开 Microsoft Store 页面。"
	}
	return "将打开 Microsoft Store 的 Apple Devices 页面，由你在页面中确认安装。"
}

func (m windowsDependencyManager) Install(a *installer, id string, progress func(string)) error {
	if progress == nil {
		progress = func(string) {}
	}
	switch id {
	case depVCRuntime:
		return installVCRuntime(a, progress)
	case depAppleDevices:
		return installAppleDevices(a, progress)
	case depAppleService:
		return startAppleService(a, progress)
	default:
		return fail(exitUsage, "未知的依赖项 %q", id)
	}
}

func installVCRuntime(a *installer, progress func(string)) error {
	if probeVCRuntime().Ready {
		progress("Microsoft Visual C++ 运行库已安装。")
		return nil
	}
	dest := filepath.Join(a.dataRoot, "downloads", vcRedistDownloadName)
	progress("正在从 Microsoft 官方地址下载 Microsoft Visual C++ 运行库（x64）...")
	if err := a.download(vcRedistURL, "", dest, false); err != nil {
		return err
	}
	progress("正在校验 Microsoft 安装包的数字签名...")
	if err := verifyVCRedistSignature(a, dest); err != nil {
		return err
	}
	progress("正在请求管理员授权并安装 Microsoft Visual C++ 运行库...")
	script := elevatedInstallScript(dest, "/install", "/quiet", "/norestart")
	out, err := runWindowsPowerShell(a, script)
	if err != nil {
		return fail(exitDependency, "Microsoft Visual C++ 运行库安装失败或已取消管理员授权：%s", windowsCommandDetail(out, err))
	}
	progress("Microsoft Visual C++ 运行库安装完成。")
	if !probeVCRuntime().Ready {
		progress("安装程序已完成，但运行库可能需要在重启电脑后生效。")
	}
	return nil
}

func verifyVCRedistSignature(a *installer, path string) error {
	script := fmt.Sprintf(
		`$s = Get-AuthenticodeSignature -LiteralPath %s; if ($s.Status -ne 'Valid') { Write-Output ('STATUS=' + $s.Status); exit 3 }; $subject = $s.SignerCertificate.Subject; Write-Output ('SUBJECT=' + $subject); if ($subject -notmatch 'O=Microsoft Corporation') { exit 4 }`,
		psQuote(path),
	)
	out, err := runWindowsPowerShell(a, script)
	if err != nil {
		return fail(exitDependency, "Microsoft 安装包数字签名校验失败：%s", windowsCommandDetail(out, err))
	}
	return nil
}

func installAppleDevices(a *installer, progress func(string)) error {
	progress("正在通过 winget 安装 Microsoft Store 的 Apple Devices...")
	out, err := a.runner.Output("winget", "install", "--id", appleDevicesStoreID, "--source", "msstore", "--accept-package-agreements", "--accept-source-agreements")
	if err == nil {
		progress("Apple Devices 安装命令已完成。")
		return nil
	}
	progress("winget 不可用或安装未完成，正在打开 Microsoft Store 的 Apple Devices 页面...")
	storeOut, storeErr := a.runner.Output("cmd.exe", "/c", "start", "", appleDevicesStoreURL)
	if storeErr != nil {
		return fail(exitDependency, "自动安装 Apple Devices 失败（%s），且无法打开 Microsoft Store（%s），请手动安装 Apple Devices 后重试。",
			windowsCommandDetail(out, err), windowsCommandDetail(storeOut, storeErr))
	}
	progress("请在打开的 Microsoft Store 页面中确认安装 Apple Devices，安装完成后点击“重新检查”。")
	return nil
}

func startAppleService(a *installer, progress func(string)) error {
	current := probeAppleService(a)
	if current.Ready {
		progress("Apple Mobile Device Service 正在运行。")
		return nil
	}
	if current.ID != depAppleService {
		return fail(exitDependency, "尚未安装 Apple 设备驱动与服务，请先安装 Apple Devices。")
	}
	progress("正在请求管理员授权并启动 Apple Mobile Device Service...")
	script := fmt.Sprintf(
		`try { $p = Start-Process -FilePath "$env:SystemRoot\System32\sc.exe" -ArgumentList @('start', '"%s"') -Verb RunAs -Wait -PassThru; Write-Output ('EXITCODE=' + $p.ExitCode); if ($p.ExitCode -in @(0, 1056)) { exit 0 }; exit 1 } catch { Write-Output ('ERROR=' + $_.Exception.Message); exit 1 }`,
		appleServiceName,
	)
	out, err := runWindowsPowerShell(a, script)
	if err != nil {
		return fail(exitDependency, "启动 Apple Mobile Device Service 失败或已取消管理员授权：%s", windowsCommandDetail(out, err))
	}
	if !probeAppleService(a).Ready {
		return fail(exitDependency, "服务启动命令已完成，但 Apple Mobile Device Service 仍未运行，请重启电脑或手动检查服务。")
	}
	progress("Apple Mobile Device Service 已启动。")
	return nil
}

func runWindowsPowerShell(a *installer, script string) (string, error) {
	return a.runner.Output(powerShellExecutable, "-NoProfile", "-NonInteractive", "-Command", script)
}

func elevatedInstallScript(path string, args ...string) string {
	quoted := make([]string, 0, len(args))
	for _, arg := range args {
		quoted = append(quoted, psQuote(arg))
	}
	return fmt.Sprintf(
		`try { $p = Start-Process -FilePath %s -ArgumentList @(%s) -Verb RunAs -Wait -PassThru; Write-Output ('EXITCODE=' + $p.ExitCode); if ($p.ExitCode -in @(0, 3010, 1641)) { exit 0 }; exit 1 } catch { Write-Output ('ERROR=' + $_.Exception.Message); exit 1 }`,
		psQuote(path), strings.Join(quoted, ", "),
	)
}

func psQuote(value string) string {
	return "'" + strings.ReplaceAll(value, "'", "''") + "'"
}

func windowsCommandDetail(out string, err error) string {
	detail := strings.TrimSpace(out)
	if detail == "" && err != nil {
		detail = err.Error()
	}
	if detail == "" {
		detail = "未知错误"
	}
	return detail
}
