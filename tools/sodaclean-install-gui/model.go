// Author: by zt

package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"os"
	"regexp"
	"sort"
	"strings"
	"time"
)

const legacyDefaultBundleID = "com.zt.appclean"

var appleIDPattern = regexp.MustCompile(`[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}`)

type app struct {
	sys    system
	runner Runner
	root   string

	cliPath string
	now     func() time.Time
	async   func(func())
	post    func(func())
	frame   func()
	closeFn func()

	settings      guiSettings
	records       map[string]installRecord
	installStates map[string]string
	doctor        *doctorReport
	selectedUDID  string
	statusText    string
	errorMessage  string
	errorOpen     bool

	loginPending   bool
	loginPollDue   time.Time
	loginPollCount int

	confirmDepOpen bool
	confirmDep     *dependencyStatus

	isRefreshing       bool
	isPreparing        bool
	isInstalling       bool
	isRefreshingSig    bool
	isInstallingDep    bool
	installingDepID    string
	isOpeningLogin     bool
	isLoggingOut       bool
	afterRefreshStatus string
}

func newApp(sys system, runner Runner, root string) *app {
	a := &app{
		sys:           sys,
		runner:        runner,
		root:          root,
		now:           time.Now,
		records:       loadRecords(root),
		installStates: map[string]string{},
		statusText:    "准备就绪",
	}
	a.settings = loadSettings(root)
	a.ensureLocalBundleID()
	if len(a.records) > 0 {
		keys := make([]string, 0, len(a.records))
		for key := range a.records {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		a.selectedUDID = keys[0]
	}
	return a
}

func generateBundleID() string {
	var suffix [6]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		now := uint64(time.Now().UnixNano())
		for i := range suffix {
			suffix[i] = byte(now >> (8 * i))
		}
	}
	return "com.sodaclean.app.a" + hex.EncodeToString(suffix[:])
}

func (a *app) ensureLocalBundleID() {
	current := strings.TrimSpace(a.settings.BundleID)
	if current != "" && current != legacyDefaultBundleID {
		a.settings.BundleID = current
		return
	}
	a.settings.BundleID = generateBundleID()
	_ = saveSettings(a.root, a.settings)
}

func (a *app) isBusy() bool {
	return a.isRefreshing || a.isPreparing || a.isInstalling || a.isRefreshingSig ||
		a.isInstallingDep || a.isOpeningLogin || a.isLoggingOut
}

func (a *app) isLoggedIn() bool {
	return a.doctor != nil && a.doctor.LoggedIn
}

func (a *app) ciderAvailable() bool {
	return a.doctor != nil && a.doctor.Cider.Available
}

func (a *app) loggedInAppleID() string {
	if a.doctor == nil || !a.doctor.LoggedIn {
		return ""
	}
	if id := strings.TrimSpace(a.doctor.AppleID); id != "" {
		return id
	}
	var fallback string
	for _, line := range a.doctor.AccountLines {
		id := appleIDPattern.FindString(line)
		if id == "" {
			continue
		}
		if strings.Contains(line, "●") {
			return id
		}
		if fallback == "" {
			fallback = id
		}
	}
	return fallback
}

func (a *app) canInstall() bool {
	row := a.selectedRow()
	return row != nil && row.Connected && !a.isBusy() && a.isLoggedIn() && a.ciderAvailable()
}

func (a *app) requestFrame() {
	if a.frame != nil {
		a.frame()
	}
}

func (a *app) resolveCLI() (string, error) {
	if a.cliPath != "" {
		return a.cliPath, nil
	}
	path, err := a.sys.LocateCLI()
	if err != nil {
		return "", err
	}
	a.cliPath = path
	return path, nil
}

func (a *app) persistSettings() {
	_ = saveSettings(a.root, a.settings)
}

func (a *app) saveRecords() {
	_ = saveRecords(a.root, a.records)
}

func (a *app) showError(message string) {
	a.errorMessage = message
	a.errorOpen = message != ""
}

func (a *app) dismissError() {
	a.errorOpen = false
	a.errorMessage = ""
}

func (a *app) sanitizeVisible(text string) string {
	if text == "" {
		return text
	}
	replacements := []string{}
	if a.cliPath != "" {
		replacements = append(replacements, a.cliPath)
	}
	if a.doctor != nil && a.doctor.DataRoot != "" {
		replacements = append(replacements, a.doctor.DataRoot)
	}
	if a.root != "" {
		replacements = append(replacements, a.root)
		replacements = append(replacements, filepathParent(a.root))
	}
	if local := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); local != "" {
		replacements = append(replacements, local+`\sodaclean-install`)
	}
	for _, path := range replacements {
		if path != "" {
			text = strings.ReplaceAll(text, path, "应用数据目录")
		}
	}
	text = a.stripHiddenIdentifiers(text)
	text = replaceCaseInsensitive(text, "sodaclean-install", "安装组件")
	text = replaceCaseInsensitive(text, "cider", "签名组件")
	return strings.TrimRight(text, "\n")
}

func (a *app) stripHiddenIdentifiers(text string) string {
	if text == "" {
		return text
	}
	hidden := map[string]bool{}
	if id := strings.TrimSpace(a.settings.BundleID); id != "" {
		hidden[id] = true
	}
	for _, record := range a.records {
		if id := strings.TrimSpace(record.BundleID); id != "" {
			hidden[id] = true
		}
		if team := strings.TrimSpace(record.TeamID); team != "" {
			hidden[team] = true
		}
	}
	markers := []string{"bundle id", "bundle-id", "bundleid", "team id", "team-id", "teamid"}
	var kept []string
	for _, line := range strings.Split(text, "\n") {
		if strings.TrimSpace(line) == "" {
			continue
		}
		lower := strings.ToLower(line)
		cut := -1
		for _, marker := range markers {
			if idx := strings.Index(lower, marker); idx >= 0 && (cut < 0 || idx < cut) {
				cut = idx
			}
		}
		if cut >= 0 {
			line = strings.TrimRight(line[:cut], " \t,;:，；：-—")
		}
		if strings.TrimSpace(line) == "" {
			continue
		}
		leaked := false
		for id := range hidden {
			if strings.Contains(line, id) {
				leaked = true
				break
			}
		}
		if leaked {
			continue
		}
		kept = append(kept, line)
	}
	return strings.Join(kept, "\n")
}

func filepathParent(path string) string {
	trimmed := strings.TrimRight(path, `/\`)
	idx := strings.LastIndexAny(trimmed, `/\`)
	if idx <= 0 {
		return ""
	}
	return trimmed[:idx]
}

func replaceCaseInsensitive(text, old, replacement string) string {
	if old == "" || text == "" {
		return text
	}
	lowerOld := strings.ToLower(old)
	var builder strings.Builder
	for {
		idx := strings.Index(strings.ToLower(text), lowerOld)
		if idx < 0 {
			builder.WriteString(text)
			break
		}
		builder.WriteString(text[:idx])
		builder.WriteString(replacement)
		text = text[idx+len(old):]
	}
	return builder.String()
}

func failureText(result CLIResult) string {
	base := "安装组件执行失败"
	switch result.ExitCode {
	case 10:
		base = "需要先登录 Apple ID"
	case 11:
		base = "设备连接、信任或开发者模式异常"
	case 12:
		base = "签名组件未就绪，请先下载或修复签名组件"
	case 13:
		base = "安装包下载或 SHA256 校验失败"
	}
	lines := strings.Split(strings.TrimSpace(result.Output), "\n")
	if len(lines) > 6 {
		lines = lines[len(lines)-6:]
	}
	tail := strings.TrimSpace(strings.Join(lines, "\n"))
	if tail == "" {
		return base
	}
	return base + "\n" + tail
}

func (a *app) confirmDependencyAction(dep dependencyStatus) {
	a.confirmDep = &dep
	a.confirmDepOpen = true
}

func (a *app) refreshAsync() {
	if a.isRefreshing {
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.isRefreshing = true
	a.requestFrame()
	runner := a.runner
	bundleID := a.settings.BundleID
	a.async(func() {
		result := runRefresh(runner, cli, bundleID)
		a.post(func() {
			a.isRefreshing = false
			a.applyRefresh(cli, result)
			a.requestFrame()
		})
	})
}

type refreshResult struct {
	doctor   *doctorReport
	statuses []statusReport
	cli      CLIResult
	parseErr bool
	ranCLI   bool
}

func runRefresh(runner Runner, cli, bundleID string) refreshResult {
	ctx := context.Background()
	doctorResult := runner.Run(ctx, cli, "doctor", "--json")
	if doctorResult.ExitCode != 0 {
		return refreshResult{cli: doctorResult, ranCLI: true}
	}
	var report doctorReport
	if err := json.Unmarshal([]byte(doctorResult.Output), &report); err != nil {
		return refreshResult{cli: doctorResult, parseErr: true, ranCLI: true}
	}
	result := refreshResult{doctor: &report, ranCLI: true}
	seen := map[string]bool{}
	if active := runStatus(runner, cli, "", ""); active != nil {
		result.statuses = append(result.statuses, *active)
		if active.Recorded && active.UDID != "" {
			seen[active.UDID] = true
		}
	}
	for _, device := range report.Devices {
		if seen[device.UDID] {
			continue
		}
		seen[device.UDID] = true
		if status := runStatus(runner, cli, device.UDID, bundleID); status != nil {
			result.statuses = append(result.statuses, *status)
		}
	}
	return result
}

func runStatus(runner Runner, cli, udid, bundleID string) *statusReport {
	result := runner.Run(context.Background(), cli, statusArguments(udid, bundleID)...)
	if result.ExitCode != 0 {
		return nil
	}
	var report statusReport
	if json.Unmarshal([]byte(result.Output), &report) != nil {
		return nil
	}
	return &report
}

func (a *app) applyRefresh(cli string, result refreshResult) {
	if result.ranCLI && result.cli.ExitCode != 0 {
		a.showError(failureText(result.cli))
		a.afterRefreshStatus = ""
		a.statusText = "刷新状态失败"
		return
	}
	if result.doctor == nil {
		a.showError("安装组件返回的数据无法解析。")
		a.afterRefreshStatus = ""
		a.statusText = "刷新状态失败"
		return
	}
	a.doctor = result.doctor
	now := a.now()
	changed := a.syncConnectedDeviceNames(result.doctor.Devices)
	connectedNames := map[string]string{}
	connectedUDIDs := map[string]bool{}
	installStates := map[string]string{}
	for _, device := range result.doctor.Devices {
		connectedNames[device.UDID] = deviceName(device)
		connectedUDIDs[device.UDID] = true
		installStates[device.UDID] = installStateUnknown
	}
	for _, status := range result.statuses {
		if status.UDID != "" && connectedUDIDs[status.UDID] {
			installStates[status.UDID] = normalizeInstallState(status.InstallState)
		}
		imported, ok := recordFromStatus(status, "", now)
		if !ok {
			continue
		}
		existing, hasExisting := a.records[imported.UDID]
		if hasExisting {
			existingStamp := existing.InstalledAt
			if existing.RefreshedAt != nil {
				existingStamp = *existing.RefreshedAt
			}
			importedStamp := imported.InstalledAt
			if imported.RefreshedAt != nil {
				importedStamp = *imported.RefreshedAt
			}
			if !importedStamp.After(existingStamp) {
				continue
			}
		}
		var existingPtr *installRecord
		existingName := ""
		if hasExisting {
			copied := existing
			existingPtr = &copied
			existingName = copied.Name
		}
		name := preferredDeviceName(existingName, imported.UDID, connectedNames[imported.UDID])
		merged, ok := mergeStatusRecord(status, existingPtr, name, now)
		if !ok {
			continue
		}
		a.records[merged.UDID] = merged
		changed = true
	}
	a.installStates = installStates
	if changed {
		a.saveRecords()
	}
	if result.doctor.LoggedIn {
		a.loginPending = false
		a.loginPollCount = 0
	}
	rows := a.deviceRows()
	selectedExists := false
	for _, row := range rows {
		if row.UDID == a.selectedUDID {
			selectedExists = true
			break
		}
	}
	if !selectedExists {
		if len(result.doctor.Devices) > 0 {
			a.selectedUDID = result.doctor.Devices[0].UDID
		} else if len(a.records) > 0 {
			keys := make([]string, 0, len(a.records))
			for key := range a.records {
				keys = append(keys, key)
			}
			sort.Strings(keys)
			a.selectedUDID = keys[0]
		} else {
			a.selectedUDID = ""
		}
	}
	if !result.doctor.Cider.Available {
		a.statusText = "需要先下载签名组件"
	} else if !result.doctor.LoggedIn {
		a.statusText = "需要登录 Apple ID"
	} else {
		a.statusText = "已登录 Apple ID"
	}
	if a.afterRefreshStatus != "" {
		a.statusText = a.afterRefreshStatus
		a.afterRefreshStatus = ""
	}
}

func (a *app) syncConnectedDeviceNames(devices []doctorDevice) bool {
	changed := false
	for _, device := range devices {
		record, ok := a.records[device.UDID]
		if !ok {
			continue
		}
		name := preferredDeviceName(record.Name, record.UDID, deviceName(device))
		if name != record.Name {
			record.Name = name
			a.records[record.UDID] = record
			changed = true
		}
	}
	return changed
}

func (a *app) prepareComponentAsync() {
	if a.isBusy() {
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.isPreparing = true
	a.statusText = "正在下载并校验签名组件..."
	a.requestFrame()
	runner := a.runner
	a.async(func() {
		result := runner.Run(context.Background(), cli, "setup")
		a.post(func() {
			a.isPreparing = false
			if result.ExitCode != 0 {
				a.showError(failureText(result))
				a.statusText = "签名组件未就绪"
				a.requestFrame()
				return
			}
			a.refreshAsync()
		})
	})
}

func (a *app) startDependencyAsync(dep dependencyStatus) {
	if a.isBusy() {
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.isInstallingDep = true
	a.installingDepID = dep.ID
	a.statusText = "正在处理系统依赖..."
	a.requestFrame()
	runner := a.runner
	args := dependencyInstallArguments(dep.ID)
	a.async(func() {
		result := runner.Run(context.Background(), cli, args...)
		a.post(func() {
			a.isInstallingDep = false
			a.installingDepID = ""
			if result.ExitCode != 0 {
				a.showError(failureText(result))
				a.statusText = "系统依赖处理未完成"
				a.requestFrame()
				return
			}
			a.afterRefreshStatus = "系统依赖处理完成"
			a.refreshAsync()
		})
	})
}

func (a *app) openLoginAsync() {
	if a.isBusy() {
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.persistSettings()
	email := strings.TrimSpace(a.settings.AppleID)
	a.isOpeningLogin = true
	a.requestFrame()
	runnerSys := a.sys
	root := a.root
	a.async(func() {
		err := runnerSys.OpenLoginConsole(cli, email, root)
		a.post(func() {
			a.isOpeningLogin = false
			if err != nil {
				a.showError("无法打开登录终端。请重试。")
				a.requestFrame()
				return
			}
			a.loginPending = true
			a.loginPollDue = time.Time{}
			a.loginPollCount = 0
			a.statusText = "请在打开的窗口完成 Apple ID 登录"
			a.requestFrame()
		})
	})
}

func (a *app) logoutAsync() {
	if a.isBusy() {
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.isLoggingOut = true
	a.statusText = "正在退出 Apple ID 登录..."
	a.requestFrame()
	runner := a.runner
	a.async(func() {
		result := runner.Run(context.Background(), cli, logoutArguments()...)
		a.post(func() {
			a.isLoggingOut = false
			if result.ExitCode != 0 {
				a.showError(failureText(result))
				a.statusText = "退出登录未完成"
				a.requestFrame()
				return
			}
			a.loginPending = false
			a.loginPollCount = 0
			a.settings.AppleID = ""
			a.persistSettings()
			if a.doctor != nil {
				a.doctor.LoggedIn = false
				a.doctor.AppleID = ""
				a.doctor.AccountLines = nil
				a.doctor.AccountError = ""
			}
			a.afterRefreshStatus = "已退出 Apple ID 登录"
			a.refreshAsync()
		})
	})
}

func (a *app) checkLoginAsync() {
	if a.isRefreshing {
		return
	}
	a.refreshAsync()
}

func (a *app) installSelectedAsync() {
	if a.isBusy() {
		return
	}
	row := a.selectedRow()
	if row == nil {
		a.showError("请先选择一台设备")
		return
	}
	if !row.Connected {
		a.showError("设备未连接，请先用数据线连接并解锁。")
		return
	}
	if !a.ciderAvailable() {
		a.showError("需要先下载签名组件")
		return
	}
	if !a.isLoggedIn() {
		a.showError("需要先登录 Apple ID")
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.persistSettings()
	settings := a.settings
	target := *row
	a.isInstalling = true
	a.statusText = "正在安装到设备..."
	a.requestFrame()
	runner := a.runner
	args := installArguments(target.UDID, settings.BundleID, "", "")
	a.async(func() {
		result := runner.Run(context.Background(), cli, args...)
		var status *statusReport
		if result.ExitCode == 0 {
			status = runStatus(runner, cli, target.UDID, settings.BundleID)
		}
		a.post(func() {
			a.isInstalling = false
			if result.ExitCode != 0 {
				a.showError(failureText(result))
				a.statusText = "安装未完成"
				a.requestFrame()
				return
			}
			a.updateRecordAfterInstall(target, settings, "", status)
			a.afterRefreshStatus = "安装完成"
			a.refreshAsync()
		})
	})
}

func (a *app) updateRecordAfterInstall(row deviceRow, settings guiSettings, sha string, status *statusReport) {
	now := a.now()
	matching := status == nil || status.UDID == "" || status.UDID == row.UDID
	installedAt := now
	expiresAt := now.Add(7 * 24 * time.Hour)
	bundleID := strings.TrimSpace(settings.BundleID)
	source := ""
	sourceSHA := sha
	teamID := ""
	if matching && status != nil {
		if status.InstalledAtUnix > 0 {
			installedAt = time.Unix(status.InstalledAtUnix, 0)
		}
		if status.ExpiresAtUnix > 0 {
			expiresAt = time.Unix(status.ExpiresAtUnix, 0)
		}
		if status.BundleID != "" {
			bundleID = status.BundleID
		}
		if status.SourceIPA != "" {
			source = status.SourceIPA
		}
		if status.SourceSHA256 != "" {
			sourceSHA = status.SourceSHA256
		}
		if status.TeamID != "" {
			teamID = status.TeamID
		}
	}
	a.records[row.UDID] = installRecord{
		UDID:        row.UDID,
		Name:        row.Name,
		BundleID:    bundleID,
		Source:      source,
		SHA256:      sourceSHA,
		TeamID:      teamID,
		InstalledAt: installedAt,
		ExpiresAt:   expiresAt,
		LastStatus:  "installed",
	}
	a.installStates[row.UDID] = installStateInstalled
	a.saveRecords()
}

func (a *app) refreshSignatureAsync(udid string) {
	if a.isBusy() {
		return
	}
	record, ok := a.records[udid]
	if !ok {
		a.showError("该设备没有安装记录。")
		return
	}
	var connected bool
	for _, row := range a.deviceRows() {
		if row.UDID == udid && row.Connected {
			connected = true
			break
		}
	}
	if !connected {
		a.showError("设备未连接，请先用数据线连接并解锁。")
		return
	}
	cli, err := a.resolveCLI()
	if err != nil {
		a.showError("未找到安装组件。请重新安装苏打清理。")
		return
	}
	a.isRefreshingSig = true
	a.statusText = "正在续签..."
	a.requestFrame()
	runner := a.runner
	bundleID := record.BundleID
	args := refreshArguments(udid, bundleID)
	a.async(func() {
		result := runner.Run(context.Background(), cli, args...)
		var status *statusReport
		if result.ExitCode == 0 {
			status = runStatus(runner, cli, udid, bundleID)
		}
		a.post(func() {
			a.isRefreshingSig = false
			if result.ExitCode != 0 {
				a.showError(failureText(result))
				a.statusText = "续签未完成"
				a.requestFrame()
				return
			}
			a.updateRecordAfterRefresh(udid, status)
			a.afterRefreshStatus = "续签完成"
			a.refreshAsync()
		})
	})
}

func (a *app) updateRecordAfterRefresh(udid string, status *statusReport) {
	record, ok := a.records[udid]
	if !ok {
		return
	}
	now := a.now()
	matching := status == nil || status.UDID == "" || status.UDID == udid
	if matching {
		if status != nil && status.ExpiresAtUnix > 0 {
			record.ExpiresAt = time.Unix(status.ExpiresAtUnix, 0)
		} else {
			record.ExpiresAt = now.Add(7 * 24 * time.Hour)
		}
		if status != nil && status.BundleID != "" {
			record.BundleID = status.BundleID
		}
	} else {
		record.ExpiresAt = now.Add(7 * 24 * time.Hour)
	}
	refreshed := now
	record.RefreshedAt = &refreshed
	record.LastStatus = "refreshed"
	a.records[udid] = record
	a.installStates[udid] = installStateInstalled
	a.saveRecords()
}

func (a *app) pollLogin(now time.Time) {
	if !a.loginPending {
		return
	}
	if a.loginPollDue.IsZero() {
		a.loginPollDue = now.Add(2 * time.Second)
		return
	}
	if now.Before(a.loginPollDue) || a.isRefreshing || a.isBusy() {
		return
	}
	if a.loginPollCount >= 60 {
		a.loginPending = false
		a.loginPollDue = time.Time{}
		return
	}
	a.loginPollCount++
	a.loginPollDue = now.Add(2 * time.Second)
	a.checkLoginAsync()
}

func (a *app) selectDevice(udid string) {
	a.selectedUDID = udid
}

func (a *app) closeWindow() {
	if a.closeFn != nil {
		a.closeFn()
	}
}
