// Author: by zt

package main

import (
	"context"
	"encoding/json"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/egoist/mygo/ui"
)

type cliCall struct {
	Executable string
	Args       []string
}

type fakeRunner struct {
	mu      sync.Mutex
	calls   []cliCall
	handler func(args []string) CLIResult
}

func (f *fakeRunner) Run(_ context.Context, executable string, args ...string) CLIResult {
	f.mu.Lock()
	f.calls = append(f.calls, cliCall{Executable: executable, Args: append([]string(nil), args...)})
	handler := f.handler
	f.mu.Unlock()
	if handler == nil {
		return CLIResult{ExitCode: 1, Output: "not configured"}
	}
	return handler(args)
}

func (f *fakeRunner) callsMatching(prefix ...string) []cliCall {
	f.mu.Lock()
	defer f.mu.Unlock()
	var matched []cliCall
	for _, call := range f.calls {
		if len(call.Args) < len(prefix) {
			continue
		}
		ok := true
		for i := range prefix {
			if call.Args[i] != prefix[i] {
				ok = false
				break
			}
		}
		if ok {
			matched = append(matched, call)
		}
	}
	return matched
}

type fakeSystem struct {
	cli      string
	cliErr   error
	loginErr error
	logins   []string
}

func (f *fakeSystem) LocateCLI() (string, error) {
	if f.cliErr != nil {
		return "", f.cliErr
	}
	if f.cli == "" {
		return "/fake/bin/sodaclean-install", nil
	}
	return f.cli, nil
}

func (f *fakeSystem) OpenLoginConsole(cliPath, email, dataRoot string) error {
	if f.loginErr != nil {
		return f.loginErr
	}
	f.logins = append(f.logins, cliPath+"|"+email+"|"+dataRoot)
	return nil
}

func mustJSON(t *testing.T, value any) string {
	t.Helper()
	data, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func testDoctor(ciderReady, loggedIn bool, devices []doctorDevice, deps []dependencyStatus) doctorReport {
	report := doctorReport{
		SchemaVersion: 1,
		CLIVersion:    "1.0.0",
		Platform:      "windows/amd64",
		SupportLevel:  "experimental",
		DataRoot:      `C:\Users\tester\AppData\Local\sodaclean-install`,
		Devices:       devices,
		LoggedIn:      loggedIn,
		Dependencies:  deps,
	}
	report.Cider.Available = ciderReady
	if !ciderReady {
		report.Cider.Error = "cider 尚未安装，请先运行 sodaclean-install setup（路径 C:\\Users\\tester\\AppData\\Local\\sodaclean-install）"
	}
	return report
}

func newTestApp(t *testing.T, runner Runner, sys system) *app {
	t.Helper()
	root := t.TempDir()
	application := newApp(sys, runner, root)
	application.now = func() time.Time {
		return time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	}
	application.async = func(fn func()) { fn() }
	application.post = func(fn func()) { fn() }
	application.frame = func() {}
	return application
}

func standardHealthHandler(doctor doctorReport, statuses map[string]statusReport) func(args []string) CLIResult {
	return func(args []string) CLIResult {
		if len(args) == 0 {
			return CLIResult{ExitCode: 2}
		}
		switch args[0] {
		case "doctor":
			return CLIResult{ExitCode: 0, Output: mustJSONValue(doctor)}
		case "status":
			udid := ""
			for i := 1; i+1 < len(args); i++ {
				if args[i] == "--udid" {
					udid = args[i+1]
				}
			}
			if udid == "" {
				if status, ok := statuses[""]; ok {
					return CLIResult{ExitCode: 0, Output: mustJSONValue(status)}
				}
				return CLIResult{ExitCode: 0, Output: `{"schemaVersion":1,"recorded":false}`}
			}
			if status, ok := statuses[udid]; ok {
				return CLIResult{ExitCode: 0, Output: mustJSONValue(status)}
			}
			return CLIResult{ExitCode: 0, Output: `{"schemaVersion":1,"recorded":false}`}
		case "setup":
			return CLIResult{ExitCode: 0, Output: "setup ok"}
		case "deps":
			return CLIResult{ExitCode: 0, Output: "deps ok"}
		case "install":
			return CLIResult{ExitCode: 0, Output: "install ok"}
		case "refresh":
			return CLIResult{ExitCode: 0, Output: "refresh ok"}
		default:
			return CLIResult{ExitCode: 2, Output: "unknown command"}
		}
	}
}

func mustJSONValue(value any) string {
	data, err := json.Marshal(value)
	if err != nil {
		panic(err)
	}
	return string(data)
}

func TestLoginScriptContainsOnlyCLIAndEmail(t *testing.T) {
	script, err := windowsLoginScript(`C:\Soda Clean\sodaclean-install.exe`, "user&name@example.com")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(script, `"C:\Soda Clean\sodaclean-install.exe" "login" "--apple-id" "user&name@example.com"`) {
		t.Fatalf("unexpected script: %s", script)
	}
	if strings.Contains(strings.ToLower(script), "password") || strings.Contains(script, "验证码输入") {
		t.Fatalf("script must not contain credential handling: %s", script)
	}
	if args := loginArguments("  user@example.com  "); len(args) != 3 || args[0] != "login" || args[1] != "--apple-id" || args[2] != "user@example.com" {
		t.Fatalf("unexpected login args: %v", args)
	}
	if _, err := windowsLoginScript(`C:\cli.exe`, "bad\"email"); err == nil {
		t.Fatal("expected quote rejection")
	}
	if _, err := windowsLoginScript(`C:\cli.exe`, "line\nbreak"); err == nil {
		t.Fatal("expected newline rejection")
	}
	quoted, err := batchQuoted("100%@example.com")
	if err != nil {
		t.Fatal(err)
	}
	if quoted != `"100%%@example.com"` {
		t.Fatalf("percent must be escaped, got %s", quoted)
	}
}

func TestInstallAndRefreshArgumentsNeverContainCredentials(t *testing.T) {
	args := installArguments(" 00008110-ABC ", " com.zt.appclean ", " https://example.com/app.ipa ", " abcdef ")
	joined := strings.Join(args, " ")
	for _, want := range []string{"install", "--udid", "00008110-ABC", "--bundle-id", "com.zt.appclean", "--ipa-url", "https://example.com/app.ipa", "--sha256", "abcdef"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("args %v missing %q", args, want)
		}
	}
	local := installArguments("U", "", ` C:\Users\me\app.ipa `, "")
	if strings.Contains(strings.Join(local, " "), "--ipa-url") || !strings.Contains(strings.Join(local, " "), "--ipa C:\\Users\\me\\app.ipa") {
		t.Fatalf("unexpected local install args: %v", local)
	}
	automatic := installArguments("UDID-AUTO", "com.zt.appclean", "", "")
	if got := strings.Join(automatic, " "); got != "install --udid UDID-AUTO --bundle-id com.zt.appclean" {
		t.Fatalf("automatic release install must omit IPA arguments: %s", got)
	}
	if got := strings.Join(refreshArguments("UDID", "com.zt.appclean"), " "); got != "refresh --udid UDID --bundle-id com.zt.appclean" {
		t.Fatalf("unexpected refresh args: %s", got)
	}
	if got := strings.Join(logoutArguments(), " "); got != "logout" {
		t.Fatalf("unexpected logout args: %s", got)
	}
	for _, arg := range append(args, refreshArguments("UDID", "bundle")...) {
		lower := strings.ToLower(arg)
		if strings.Contains(lower, "password") || strings.Contains(lower, "verification") || strings.Contains(lower, "--code") {
			t.Fatalf("unexpected credential argument in %v", args)
		}
	}
	if got := strings.Join(dependencyInstallArguments("vc-runtime"), " "); got != "deps --install vc-runtime --yes" {
		t.Fatalf("unexpected dependency args: %s", got)
	}
}

func TestRecordStoreAndStatusMerge(t *testing.T) {
	root := t.TempDir()
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	status := statusReport{
		SchemaVersion:   1,
		Recorded:        true,
		UDID:            "UDID-1",
		BundleID:        "com.zt.appclean",
		SourceIPA:       `C:\app.ipa`,
		SourceSHA256:    "abc",
		TeamID:          "TEAM",
		InstalledAtUnix: now.Add(-48 * time.Hour).Unix(),
		ExpiresAtUnix:   now.Add(5 * 24 * time.Hour).Unix(),
	}
	record, ok := recordFromStatus(status, "iPhone", now)
	if !ok || record.Name != "iPhone" || record.LastStatus != "installed" {
		t.Fatalf("unexpected record: %+v ok=%v", record, ok)
	}
	if record.isExpired(now) || record.remainingDays(now) != 5 {
		t.Fatalf("unexpected expiry: %+v", record)
	}
	existing := installRecord{UDID: "UDID-1", Name: "My iPhone", BundleID: "existing", TeamID: "OLD"}
	imported := statusReport{SchemaVersion: 1, Recorded: true, UDID: "UDID-1", ExpiresAtUnix: now.Add(7 * 24 * time.Hour).Unix(), RefreshedAtUnix: now.Unix()}
	merged, ok := mergeStatusRecord(imported, &existing, "", now)
	if !ok || merged.Name != "My iPhone" || merged.BundleID != "existing" || merged.TeamID != "OLD" || merged.LastStatus != "refreshed" {
		t.Fatalf("unexpected merged record: %+v", merged)
	}
	if got := preferredDeviceName("", "UDID-1", "Connected iPhone"); got != "Connected iPhone" {
		t.Fatalf("preferred name: %s", got)
	}
	if got := preferredDeviceName("UDID-1", "UDID-1", ""); got != "UDID-1" {
		t.Fatalf("fallback name: %s", got)
	}
	if err := saveRecords(root, map[string]installRecord{"UDID-1": merged}); err != nil {
		t.Fatal(err)
	}
	loaded := loadRecords(root)
	if loaded["UDID-1"].Name != "My iPhone" || loaded["UDID-1"].ExpiresAt.Unix() != merged.ExpiresAt.Unix() {
		t.Fatalf("record did not round trip: %+v", loaded)
	}
	if err := saveSettings(root, guiSettings{BundleID: "com.zt.appclean", AppleID: "user@example.com"}); err != nil {
		t.Fatal(err)
	}
	settings := loadSettings(root)
	if settings.BundleID != "com.zt.appclean" || settings.AppleID != "user@example.com" {
		t.Fatalf("settings did not round trip: %+v", settings)
	}
	if expiryText(record, now) != "已安装 · 到期 "+record.ExpiresAt.Local().Format("2006-01-02 15:04")+" · 剩余 5 天" {
		t.Fatalf("unexpected expiry text: %s", expiryText(record, now))
	}
	if !strings.HasPrefix(expiryText(installRecord{ExpiresAt: now.Add(-time.Hour)}, now), "已过期 · ") {
		t.Fatal("expected expired text")
	}
}

func TestNewAppGeneratesHiddenLocalBundleIDAndPersistsIt(t *testing.T) {
	root := t.TempDir()
	runner := &fakeRunner{handler: standardHealthHandler(testDoctor(true, true, nil, nil), map[string]statusReport{})}
	first := newApp(&fakeSystem{}, runner, root)
	generated := first.settings.BundleID
	if generated == "" || generated == legacyDefaultBundleID || !strings.HasPrefix(generated, "com.sodaclean.app.a") {
		t.Fatalf("unexpected generated bundle ID: %q", generated)
	}
	persisted := loadSettings(root)
	if persisted.BundleID != generated {
		t.Fatalf("generated bundle ID not persisted: %+v", persisted)
	}

	second := newApp(&fakeSystem{}, runner, root)
	if second.settings.BundleID != generated {
		t.Fatalf("bundle ID must stay stable across launches: got %q want %q", second.settings.BundleID, generated)
	}

	if err := saveSettings(root, guiSettings{BundleID: legacyDefaultBundleID}); err != nil {
		t.Fatal(err)
	}
	migrated := newApp(&fakeSystem{}, runner, root)
	if migrated.settings.BundleID == legacyDefaultBundleID || migrated.settings.BundleID == "" {
		t.Fatalf("legacy default bundle ID must be replaced: %q", migrated.settings.BundleID)
	}
	if loadSettings(root).BundleID != migrated.settings.BundleID {
		t.Fatalf("migrated bundle ID not persisted: %+v", loadSettings(root))
	}
}

func TestVisibleOutputHidesBundleAndTeamIdentifiers(t *testing.T) {
	application := newTestApp(t, &fakeRunner{}, &fakeSystem{})
	application.records["UDID-1"] = installRecord{UDID: "UDID-1", BundleID: "com.example.private", TeamID: "TEAMPRIVATE"}
	raw := "[OK] 已签名并安装到设备 UDID-1，Bundle ID: com.example.private\n" +
		"Team ID: TEAMPRIVATE\n" +
		"设备: UDID-1\n" +
		"signing com.example.private\n" +
		"签名组件已就绪"
	visible := application.sanitizeVisible(raw)
	for _, forbidden := range []string{"Bundle ID", "Team ID", "com.example.private", "TEAMPRIVATE", "bundle-id", "team-id"} {
		if strings.Contains(strings.ToLower(visible), strings.ToLower(forbidden)) {
			t.Fatalf("visible output leaked %q: %s", forbidden, visible)
		}
	}
	for _, want := range []string{"已签名并安装到设备 UDID-1", "设备: UDID-1", "签名组件已就绪"} {
		if !strings.Contains(visible, want) {
			t.Fatalf("visible output missing %q: %s", want, visible)
		}
	}
}

func TestRefreshHydratesDevicesAndSanitizesVisibleText(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	doctor := testDoctor(false, false, []doctorDevice{{UDID: "UDID-1", Name: "iPhone 17"}}, []dependencyStatus{
		{ID: "vc-runtime", Title: "Microsoft Visual C++ 运行库", Status: "missing", Action: "install", CanAutoInstall: true, Detail: "未检测到 VCRUNTIME140.dll，签名组件需要它才能运行。"},
	})
	status := statusReport{
		SchemaVersion:   1,
		Recorded:        true,
		UDID:            "UDID-1",
		BundleID:        "com.zt.appclean",
		SourceIPA:       `C:\app.ipa`,
		InstalledAtUnix: now.Add(-24 * time.Hour).Unix(),
		ExpiresAtUnix:   now.Add(6 * 24 * time.Hour).Unix(),
	}
	statuses := map[string]statusReport{"UDID-1": status}
	runner := &fakeRunner{handler: standardHealthHandler(doctor, statuses)}
	sys := &fakeSystem{}
	application := newTestApp(t, runner, sys)
	application.installSelectedAsync()
	if len(runner.calls) != 0 {
		t.Fatal("install without doctor state must not invoke CLI")
	}
	if !application.errorOpen || !strings.Contains(application.errorMessage, "请先选择") {
		t.Fatalf("expected validation error, got %q", application.errorMessage)
	}
	application.dismissError()
	application.refreshAsync()
	if application.doctor == nil || len(application.deviceRows()) != 1 || !application.deviceRows()[0].Connected {
		t.Fatalf("device rows not refreshed: %+v", application.deviceRows())
	}
	if application.selectedUDID != "UDID-1" {
		t.Fatalf("expected UDID-1 selected, got %q", application.selectedUDID)
	}
	if record, ok := application.records["UDID-1"]; !ok || record.Name != "iPhone 17" || record.BundleID != "com.zt.appclean" {
		t.Fatalf("expected merged record, got %+v", application.records)
	}
	if application.statusText != "需要先下载签名组件" {
		t.Fatalf("unexpected status: %q", application.statusText)
	}
	// Render the view and ensure internal names and paths never reach the UI.
	tt := ui.NewTester(application.view, 1100, 1800)
	visible := strings.Join(tt.Texts(), "\n")
	if strings.Contains(strings.ToLower(visible), "cider") || strings.Contains(strings.ToLower(visible), "sodaclean-install") {
		t.Fatalf("visible UI leaked internal names: %s", visible)
	}
	if strings.Contains(visible, `C:\Users\tester`) || strings.Contains(visible, application.cliPath) {
		t.Fatalf("visible UI leaked install paths: %s", visible)
	}
	if !strings.Contains(visible, "签名组件") || !tt.HasText("iPhone 17") || !tt.HasText("未就绪") {
		t.Fatalf("expected sanitized component and device texts, got %s", visible)
	}
	if !tt.HasText("安装运行库") {
		t.Fatalf("expected dependency action button, got %s", visible)
	}
}

func TestDependencyConfirmationDefaultsToCancelAndRunsAfterConfirm(t *testing.T) {
	doctor := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, []dependencyStatus{
		{ID: "vc-runtime", Title: "Microsoft Visual C++ 运行库", Status: "missing", Action: "install", CanAutoInstall: true, Detail: "未检测到运行库。"},
		{ID: "apple-service", Title: "Apple 设备驱动与服务", Status: "stopped", Action: "start-service", CanAutoInstall: true, Detail: "服务未运行。"},
	})
	runner := &fakeRunner{handler: standardHealthHandler(doctor, map[string]statusReport{})}
	sys := &fakeSystem{}
	application := newTestApp(t, runner, sys)
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)

	if err := tt.Click("安装运行库"); err != nil {
		t.Fatal(err)
	}
	if len(runner.callsMatching("deps", "--install")) != 0 {
		t.Fatal("dependency must not install before confirmation")
	}
	if !tt.HasText("确认安装 Microsoft Visual C++ 运行库") {
		t.Fatalf("expected confirmation dialog, texts: %v", tt.Texts())
	}
	tt.Key(0, ui.KeyEnter)
	if len(runner.callsMatching("deps", "--install")) != 0 {
		t.Fatal("Enter on confirmation must cancel by default")
	}

	if err := tt.Click("安装运行库"); err != nil {
		t.Fatal(err)
	}
	if err := tt.Click("确认安装"); err != nil {
		t.Fatal(err)
	}
	depsCalls := runner.callsMatching("deps", "--install")
	if len(depsCalls) != 1 || strings.Join(depsCalls[0].Args, " ") != "deps --install vc-runtime --yes" {
		t.Fatalf("unexpected dependency calls: %+v", depsCalls)
	}

	if err := tt.Click("启动服务"); err != nil {
		t.Fatal(err)
	}
	if !tt.HasText("确认启动 Apple 设备驱动与服务") {
		t.Fatalf("expected start-service confirmation, texts: %v", tt.Texts())
	}
	if err := tt.Click("确认启动"); err != nil {
		t.Fatal(err)
	}
	depsCalls = runner.callsMatching("deps", "--install")
	if len(depsCalls) != 2 || depsCalls[1].Args[2] != "apple-service" {
		t.Fatalf("unexpected dependency calls after start: %+v", depsCalls)
	}
}

func TestLoggedInAppleIDIsDisplayedWithoutTeamID(t *testing.T) {
	doctor := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	doctor.AppleID = "user@example.com"
	doctor.AccountLines = []string{"Saved accounts", "● user@example.com name · TEAMPRIVATE"}
	runner := &fakeRunner{handler: standardHealthHandler(doctor, map[string]statusReport{})}
	application := newTestApp(t, runner, &fakeSystem{})
	application.records["UDID-1"] = installRecord{UDID: "UDID-1", Name: "iPhone", TeamID: "TEAMPRIVATE"}
	application.refreshAsync()
	if got := application.loggedInAppleID(); got != "user@example.com" {
		t.Fatalf("logged in Apple ID = %q", got)
	}
	application.doctor.AppleID = ""
	if got := application.loggedInAppleID(); got != "user@example.com" {
		t.Fatalf("fallback Apple ID = %q", got)
	}
	tt := ui.NewTester(application.view, 1100, 1800)
	visible := strings.Join(tt.Texts(), "\n")
	if !strings.Contains(visible, "user@example.com") || !strings.Contains(visible, "当前 Apple ID") {
		t.Fatalf("expected logged in Apple ID in view, got %s", visible)
	}
	if strings.Contains(visible, "TEAMPRIVATE") {
		t.Fatalf("visible UI leaked team ID: %s", visible)
	}
}

func TestAccountSectionShowsSingleAppleIDAndAllowsLogout(t *testing.T) {
	doctorLoggedOut := testDoctor(true, false, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	doctorLoggedIn := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	doctorLoggedIn.AccountLines = []string{"Saved accounts", "user@old.example", "● user@example.com name · TEAMPRIVATE"}
	loggedIn := true
	runner := &fakeRunner{handler: func(args []string) CLIResult {
		if len(args) == 0 {
			return CLIResult{ExitCode: 2}
		}
		switch args[0] {
		case "doctor":
			if loggedIn {
				return CLIResult{ExitCode: 0, Output: mustJSONValue(doctorLoggedIn)}
			}
			return CLIResult{ExitCode: 0, Output: mustJSONValue(doctorLoggedOut)}
		case "logout":
			loggedIn = false
			return CLIResult{ExitCode: 0, Output: "已退出"}
		case "status":
			return CLIResult{ExitCode: 0, Output: `{"schemaVersion":1,"recorded":false}`}
		default:
			return CLIResult{ExitCode: 0}
		}
	}}
	application := newTestApp(t, runner, &fakeSystem{})
	application.settings.AppleID = "user@example.com"
	application.persistSettings()
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	visible := strings.Join(tt.Texts(), "\n")
	if !strings.Contains(visible, "user@example.com") || !strings.Contains(visible, "退出登录") {
		t.Fatalf("expected single Apple ID and sign out button, got: %s", visible)
	}
	for _, forbidden := range []string{"user@old.example", "TEAMPRIVATE", "打开登录窗口"} {
		if strings.Contains(visible, forbidden) {
			t.Fatalf("unexpected logged-in account UI content %q: %s", forbidden, visible)
		}
	}
	if err := tt.Click("退出登录"); err != nil {
		t.Fatal(err)
	}
	if calls := runner.callsMatching("logout"); len(calls) != 1 || len(calls[0].Args) != 1 {
		t.Fatalf("expected one logout call, got %+v", calls)
	}
	if application.settings.AppleID != "" || loadSettings(application.root).AppleID != "" {
		t.Fatalf("logout must clear saved Apple ID: %+v", application.settings)
	}
	if application.statusText != "已退出 Apple ID 登录" {
		t.Fatalf("unexpected status after logout: %q", application.statusText)
	}
	visible = strings.Join(tt.Texts(), "\n")
	if strings.Contains(visible, "退出登录") || !strings.Contains(visible, "打开登录窗口") {
		t.Fatalf("expected logged-out account UI after logout: %s", visible)
	}
}

func TestLoginOpensConsoleAndPollsLoginStatus(t *testing.T) {
	doctorLoggedOut := testDoctor(true, false, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	doctorLoggedIn := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	loggedIn := false
	runner := &fakeRunner{handler: func(args []string) CLIResult {
		if len(args) > 0 && args[0] == "doctor" {
			if loggedIn {
				return CLIResult{ExitCode: 0, Output: mustJSONValue(doctorLoggedIn)}
			}
			return CLIResult{ExitCode: 0, Output: mustJSONValue(doctorLoggedOut)}
		}
		if len(args) > 0 && args[0] == "status" {
			return CLIResult{ExitCode: 0, Output: `{"schemaVersion":1,"recorded":false}`}
		}
		return CLIResult{ExitCode: 0}
	}}
	sys := &fakeSystem{}
	application := newTestApp(t, runner, sys)
	application.settings.AppleID = "user@example.com"
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	if err := tt.Click("打开登录窗口"); err != nil {
		t.Fatal(err)
	}
	if len(sys.logins) != 1 {
		t.Fatalf("expected login console launch, got %v", sys.logins)
	}
	if !strings.Contains(sys.logins[0], "|user@example.com|") || !strings.HasPrefix(sys.logins[0], application.cliPath+"|") {
		t.Fatalf("unexpected login launch: %s", sys.logins[0])
	}
	if !application.loginPending || application.statusText != "请在打开的窗口完成 Apple ID 登录" {
		t.Fatalf("expected pending login, pending=%v status=%q", application.loginPending, application.statusText)
	}
	loggedIn = true
	tt.Frame()
	tt.Advance(2 * time.Second)
	if application.loginPending {
		t.Fatalf("login should clear after doctor reports logged in; calls=%+v", runner.calls)
	}
	if application.statusText != "已登录 Apple ID" {
		t.Fatalf("unexpected status after login: %q", application.statusText)
	}
	if strings.Contains(strings.Join(tt.Texts(), " "), "cider") {
		t.Fatal("visible UI leaked internal tool name")
	}
}

func TestInstallSelectedAndRefreshSignature(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	doctor := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	statuses := map[string]statusReport{
		"UDID-1": {
			SchemaVersion:   1,
			Recorded:        true,
			UDID:            "UDID-1",
			BundleID:        "com.zt.custom",
			SourceIPA:       `C:\Users\me\app.ipa`,
			SourceSHA256:    "sha-value",
			TeamID:          "TEAM1",
			InstalledAtUnix: now.Unix(),
			ExpiresAtUnix:   now.Add(7 * 24 * time.Hour).Unix(),
		},
	}
	runner := &fakeRunner{handler: standardHealthHandler(doctor, statuses)}
	sys := &fakeSystem{}
	application := newTestApp(t, runner, sys)
	application.settings.BundleID = "com.zt.custom"
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	if err := tt.Click("安装到选中设备"); err != nil {
		t.Fatal(err)
	}
	installs := runner.callsMatching("install")
	if len(installs) != 1 {
		t.Fatalf("expected one install call, got %+v", runner.calls)
	}
	wantArgs := "install --udid UDID-1 --bundle-id com.zt.custom"
	if got := strings.Join(installs[0].Args, " "); got != wantArgs {
		t.Fatalf("unexpected install args: %s", got)
	}
	if record, ok := application.records["UDID-1"]; !ok || record.BundleID != "com.zt.custom" || record.SHA256 != "sha-value" {
		t.Fatalf("record not updated after install: %+v", application.records)
	}
	if application.statusText != "安装完成" {
		t.Fatalf("unexpected status after install: %q", application.statusText)
	}
	reloaded := loadRecords(application.root)
	if reloaded["UDID-1"].BundleID != "com.zt.custom" {
		t.Fatalf("record not persisted: %+v", reloaded)
	}

	signature := now.Add(5 * 24 * time.Hour).Unix()
	statuses["UDID-1"] = statusReport{
		SchemaVersion:   1,
		Recorded:        true,
		UDID:            "UDID-1",
		BundleID:        "com.zt.custom",
		InstalledAtUnix: now.Unix(),
		ExpiresAtUnix:   signature,
		RefreshedAtUnix: now.Unix(),
	}
	if err := tt.Click("续签选中设备"); err != nil {
		t.Fatal(err)
	}
	refreshes := runner.callsMatching("refresh")
	if len(refreshes) != 1 || strings.Join(refreshes[0].Args, " ") != "refresh --udid UDID-1 --bundle-id com.zt.custom" {
		t.Fatalf("unexpected refresh calls: %+v", refreshes)
	}
	if got := application.records["UDID-1"].ExpiresAt.Unix(); got != signature {
		t.Fatalf("expected refreshed expiry %d, got %d", signature, got)
	}
	if application.statusText != "续签完成" {
		t.Fatalf("unexpected status after refresh: %q", application.statusText)
	}
}

func TestDeviceSelectionAndOfflineDevice(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	doctor := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone 17"}}, nil)
	runner := &fakeRunner{handler: standardHealthHandler(doctor, map[string]statusReport{})}
	sys := &fakeSystem{}
	application := newTestApp(t, runner, sys)
	expired := now.Add(-24 * time.Hour)
	application.records["UDID-OFFLINE"] = installRecord{
		UDID:        "UDID-OFFLINE",
		Name:        "Offline iPhone",
		BundleID:    "com.zt.appclean",
		InstalledAt: now.Add(-8 * 24 * time.Hour),
		ExpiresAt:   expired,
	}
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	if !tt.HasText("Offline iPhone") || !tt.HasText("离线") || !tt.HasText("有设备签名已过期") {
		t.Fatalf("expected offline/expired device texts: %v", tt.Texts())
	}
	if err := tt.Click("Offline iPhone"); err != nil {
		t.Fatal(err)
	}
	if application.selectedUDID != "UDID-OFFLINE" {
		t.Fatalf("expected offline device selected, got %q", application.selectedUDID)
	}
	application.refreshSignatureAsync("UDID-OFFLINE")
	if !application.errorOpen || !strings.Contains(application.errorMessage, "设备未连接") {
		t.Fatalf("expected offline validation error, got %q", application.errorMessage)
	}
}

func TestExecRunnerCapturesCombinedOutputAndExitCode(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses POSIX shell")
	}
	result := execRunner{}.Run(context.Background(), "sh", "-c", "echo out; echo err >&2; exit 3")
	if result.ExitCode != 3 {
		t.Fatalf("unexpected exit code: %+v", result)
	}
	if !strings.Contains(result.Output, "out") || !strings.Contains(result.Output, "err") {
		t.Fatalf("combined output missing streams: %q", result.Output)
	}
}

func TestRefreshFailureClearsPendingStatusAndSanitizesInstallRoot(t *testing.T) {
	t.Setenv("LOCALAPPDATA", `C:\Users\tester\AppData\Local`)
	runner := &fakeRunner{handler: func(args []string) CLIResult {
		if len(args) > 0 && args[0] == "doctor" {
			return CLIResult{
				ExitCode: 1,
				Output:   `failed to run C:\Users\tester\AppData\Local\sodaclean-install\bin\cider.exe`,
			}
		}
		return CLIResult{}
	}}
	application := newTestApp(t, runner, &fakeSystem{})
	application.afterRefreshStatus = "安装完成"
	application.statusText = "正在安装 iOS 端..."
	application.refreshAsync()
	if application.statusText != "刷新状态失败" || application.afterRefreshStatus != "" {
		t.Fatalf("stale status after refresh failure: status=%q pending=%q", application.statusText, application.afterRefreshStatus)
	}
	if !application.errorOpen {
		t.Fatal("expected refresh error dialog")
	}
	visible := application.sanitizeVisible(application.errorMessage)
	if strings.Contains(strings.ToLower(visible), "cider") || strings.Contains(visible, `C:\Users\tester`) {
		t.Fatalf("visible error leaked install path or tool name: %q", visible)
	}
	if !strings.Contains(visible, "应用数据目录") || !strings.Contains(visible, "签名组件") {
		t.Fatalf("expected sanitized error text, got %q", visible)
	}
}

func TestViewAutoSelectsLatestReleasePackage(t *testing.T) {
	doctor := testDoctor(true, true, []doctorDevice{{UDID: "UDID-1", Name: "iPhone"}}, nil)
	runner := &fakeRunner{handler: standardHealthHandler(doctor, map[string]statusReport{})}
	application := newTestApp(t, runner, &fakeSystem{})
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	visible := strings.Join(tt.Texts(), "\n")
	if tt.HasText("安装包") || tt.HasText("运行日志") {
		t.Fatalf("package and log sections must not be shown, got %s", visible)
	}
	for _, forbidden := range []string{"选择本地 IPA...", "IPA 路径或 HTTPS 下载地址", "SHA256（可选）"} {
		if tt.HasText(forbidden) {
			t.Fatalf("manual IPA selection control must not be shown: %s", forbidden)
		}
	}
	if err := tt.Click("安装到选中设备"); err != nil {
		t.Fatal(err)
	}
	installs := runner.callsMatching("install")
	if len(installs) != 1 {
		t.Fatalf("expected install without manual IPA selection, got %+v", runner.calls)
	}
	if got, want := strings.Join(installs[0].Args, " "), "install --udid UDID-1 --bundle-id "+application.settings.BundleID; got != want {
		t.Fatalf("unexpected automatic install args: %s", got)
	}
	for _, forbidden := range []string{"Bundle ID", "Team ID", "com.zt.appclean", application.settings.BundleID} {
		if strings.Contains(visible, forbidden) {
			t.Fatalf("visible UI must hide %q: %s", forbidden, visible)
		}
	}
}

func TestCloseButtonsInvokeClose(t *testing.T) {
	doctor := testDoctor(true, false, nil, nil)
	runner := &fakeRunner{handler: standardHealthHandler(doctor, map[string]statusReport{})}
	application := newTestApp(t, runner, &fakeSystem{})
	closed := 0
	application.closeFn = func() { closed++ }
	application.refreshAsync()
	tt := ui.NewTester(application.view, 1100, 1800)
	if err := tt.Click("稍后"); err != nil {
		t.Fatal(err)
	}
	if closed != 1 {
		t.Fatalf("expected close to be called once, got %d", closed)
	}
}

func TestRefreshUsesDeviceInstallDetectionForRowsAndSteps(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	doctor := testDoctor(true, true, []doctorDevice{
		{UDID: "UDID-1", Name: "iPhone 1"},
		{UDID: "UDID-2", Name: "iPhone 2"},
	}, nil)
	statuses := map[string]statusReport{
		"UDID-1": {
			SchemaVersion:   1,
			Recorded:        true,
			UDID:            "UDID-1",
			BundleID:        "com.sodaclean.app.a666f188ca346",
			TeamID:          "TEAM1",
			InstalledAtUnix: now.Add(-24 * time.Hour).Unix(),
			ExpiresAtUnix:   now.Add(6 * 24 * time.Hour).Unix(),
			InstallState:    installStateNotInstalled,
			DetectionMethod: "devicectl",
		},
		"UDID-2": {
			SchemaVersion:   1,
			UDID:            "UDID-2",
			InstallState:    installStateInstalled,
			DetectionMethod: "devicectl",
		},
	}
	runner := &fakeRunner{handler: standardHealthHandler(doctor, statuses)}
	application := newTestApp(t, runner, &fakeSystem{})
	application.settings.BundleID = "com.sodaclean.app.a666f188ca346"
	application.refreshAsync()
	if got := application.installStates["UDID-1"]; got != installStateNotInstalled {
		t.Fatalf("stale device state = %q", got)
	}
	if got := application.installStates["UDID-2"]; got != installStateInstalled {
		t.Fatalf("unrecorded device state = %q", got)
	}
	if _, ok := application.records["UDID-1"]; !ok {
		t.Fatal("local record should be preserved for offline/renewal use")
	}
	calls := runner.callsMatching("status", "--json", "--udid", "UDID-2", "--bundle-id", application.settings.BundleID)
	if len(calls) != 1 {
		t.Fatalf("expected detection status call with bundle id, got %+v", runner.calls)
	}
	tt := ui.NewTester(application.view, 1100, 1800)
	if !tt.HasText("未安装") || !tt.HasText("已安装") {
		t.Fatalf("expected detected states in rows: %v", tt.Texts())
	}
	if strings.Contains(strings.Join(tt.Texts(), "\n"), "已安装 · 到期") {
		t.Fatalf("stale local record must not be shown as installed: %v", tt.Texts())
	}
	if application.selectedRow() == nil || application.selectedRow().InstallState != installStateNotInstalled {
		t.Fatalf("selected row state mismatch: %+v", application.selectedRow())
	}
	if err := tt.Click("iPhone 2"); err != nil {
		t.Fatal(err)
	}
	if application.selectedUDID != "UDID-2" || application.selectedRow().InstallState != installStateInstalled {
		t.Fatalf("selection/detection mismatch: selected=%q row=%+v", application.selectedUDID, application.selectedRow())
	}
	if installStateLabel("") != "无法检测安装状态" {
		t.Fatalf("unknown state label = %q", installStateLabel(""))
	}
}
