// Author: by zt

package main

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const testUDID = "00008110-0123456789ABCDEF"

var fixedNow = time.Date(2026, 12, 19, 12, 0, 0, 0, time.UTC)

type runnerCall struct {
	name string
	args []string
}

type fakeRunner struct {
	calls      []runnerCall
	outputs    map[string]string
	outputErrs map[string]error
	runErrs    map[string]error
}

func newFakeRunner() *fakeRunner {
	return &fakeRunner{
		outputs:    map[string]string{},
		outputErrs: map[string]error{},
		runErrs:    map[string]error{},
	}
}

func argsKey(args ...string) string {
	return strings.Join(args, " ")
}

func (f *fakeRunner) Output(name string, args ...string) (string, error) {
	f.calls = append(f.calls, runnerCall{name: name, args: append([]string(nil), args...)})
	key := argsKey(args...)
	out := f.outputs[key]
	if err, ok := f.outputErrs[key]; ok {
		return out, err
	}
	return out, nil
}

func (f *fakeRunner) Run(name string, args ...string) error {
	f.calls = append(f.calls, runnerCall{name: name, args: append([]string(nil), args...)})
	key := argsKey(args...)
	return f.runErrs[key]
}

type sequenceVersionRunner struct {
	fake         *fakeRunner
	versionCalls int
	failFirst    bool
}

func (r *sequenceVersionRunner) Output(name string, args ...string) (string, error) {
	if argsKey(args...) == "--version" {
		r.versionCalls++
		if r.failFirst && r.versionCalls == 1 {
			return "cannot run", errors.New("boom")
		}
		return "cider 0.1.6\n", nil
	}
	return r.fake.Output(name, args...)
}

func (r *sequenceVersionRunner) Run(name string, args ...string) error {
	return r.fake.Run(name, args...)
}

func (f *fakeRunner) runs() [][]string {
	var out [][]string
	for _, call := range f.calls {
		if call.name == "" {
			continue
		}
		if len(call.args) == 0 {
			continue
		}
		if call.args[0] == "device" && len(call.args) > 1 && call.args[1] == "trust" ||
			call.args[0] == "sign" ||
			call.args[0] == "refresh" ||
			call.args[0] == "account" && len(call.args) > 1 && (call.args[1] == "login" || call.args[1] == "team") {
			out = append(out, append([]string(nil), call.args...))
		}
	}
	return out
}

func newTestInstaller(t *testing.T, runner commandRunner) (*installer, *bytes.Buffer, *bytes.Buffer) {
	t.Helper()
	var out, errOut bytes.Buffer
	home := t.TempDir()
	return &installer{
		out:      &out,
		errOut:   &errOut,
		in:       strings.NewReader(""),
		runner:   runner,
		deps:     silentDependencyManager{},
		dataRoot: home,
		goos:     runtime.GOOS,
		goarch:   runtime.GOARCH,
		spec:     defaultSpec(),
		now:      func() time.Time { return fixedNow },
		stdinTTY: func() bool { return true },
	}, &out, &errOut
}

func installFakeCider(t *testing.T, a *installer, content string) string {
	t.Helper()
	path := a.ciderPath()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
	return path
}

func fakeLoginOutputs(runner *fakeRunner, udid, account string) {
	runner.outputs[argsKey("device", "list")] = fmt.Sprintf("  iPhone [USB] iPhone\n    %s\n", udid)
	runner.outputs[argsKey("account", "list")] = account
	runner.outputs[argsKey("--version")] = "cider 0.1.6\n"
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func TestPlatformSpecsArePinned(t *testing.T) {
	spec := defaultSpec()
	switch runtime.GOOS {
	case "darwin":
		if spec.SupportLevel != "stable" {
			t.Fatalf("darwin must stay stable, got %q", spec.SupportLevel)
		}
		for _, arch := range []string{"arm64", "amd64"} {
			asset, ok := spec.Assets[arch]
			if !ok {
				t.Fatalf("darwin asset missing for %s", arch)
			}
			if !strings.HasPrefix(asset.URL, "https://github.com/Battzz/cider-cli/releases/download/v0.1.6/") {
				t.Fatalf("unexpected darwin asset URL: %s", asset.URL)
			}
			if !isValidSHA256(asset.SHA256) {
				t.Fatalf("invalid SHA256 for darwin/%s: %q", arch, asset.SHA256)
			}
		}
		if spec.CiderBinaryName != "cider" || spec.ArchiveKind != "tar.gz" {
			t.Fatalf("unexpected darwin binary config: %q %q", spec.CiderBinaryName, spec.ArchiveKind)
		}
	case "windows":
		if spec.SupportLevel != "experimental" {
			t.Fatalf("windows support must remain explicitly experimental, got %q", spec.SupportLevel)
		}
		asset, ok := spec.Assets["amd64"]
		if !ok || !isValidSHA256(asset.SHA256) {
			t.Fatalf("windows amd64 asset missing or invalid: %+v", asset)
		}
		if !strings.HasPrefix(asset.URL, "https://github.com/Battzz/cider-cli/releases/download/v0.1.6/") {
			t.Fatalf("unexpected windows asset URL: %s", asset.URL)
		}
		if spec.CiderBinaryName != "cider.exe" || spec.ArchiveKind != "zip" {
			t.Fatalf("unexpected windows binary config: %q %q", spec.CiderBinaryName, spec.ArchiveKind)
		}
		if spec.DriverHint == "" {
			t.Fatal("windows driver hint must be present")
		}
	default:
		if spec.SupportLevel != "unsupported" {
			t.Fatalf("other platforms must be unsupported, got %q", spec.SupportLevel)
		}
	}
}

func TestBuildCiderArgsNeverCarryPassword(t *testing.T) {
	if got := loginArgs(""); !reflect.DeepEqual(got, []string{"account", "login"}) {
		t.Fatalf("loginArgs empty = %v", got)
	}
	got := loginArgs(" user@example.com ")
	if !reflect.DeepEqual(got, []string{"account", "login", "-u", "user@example.com"}) {
		t.Fatalf("loginArgs email = %v", got)
	}
	for _, arg := range got {
		if arg == "-p" || arg == "--password" {
			t.Fatalf("login args must never contain password flags: %v", got)
		}
	}
	got = signArgs("/tmp/app.ipa", testUDID, defaultBundleID)
	want := []string{"sign", "/tmp/app.ipa", "--apple-id", "--install", "--refresh", "-u", testUDID}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("signArgs default = %v, want %v", got, want)
	}
	got = signArgs("/tmp/app.ipa", testUDID, "com.example.alt")
	want = append(append([]string(nil), want...), "--custom-identifier", "com.example.alt")
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("signArgs custom = %v, want %v", got, want)
	}
	for _, arg := range got {
		if arg == "-p" || arg == "--password" {
			t.Fatalf("sign args must never contain password flags: %v", got)
		}
	}
	if got := trustArgs(testUDID); !reflect.DeepEqual(got, []string{"device", "trust", "-u", testUDID}) {
		t.Fatalf("trustArgs = %v", got)
	}
	if got := refreshArgs(testUDID, "com.zt.appclean"); !reflect.DeepEqual(got, []string{"refresh", "run", "--udid", testUDID, "--bundle-id", "com.zt.appclean"}) {
		t.Fatalf("refreshArgs = %v", got)
	}
	if got := refreshArgs(testUDID, ""); !reflect.DeepEqual(got, []string{"refresh", "run", "--udid", testUDID}) {
		t.Fatalf("refreshArgs empty bundle = %v", got)
	}
}

func TestParseDeviceUDIDs(t *testing.T) {
	out := `  My Mac local
    mac

  iPhone [USB] iPhone
    00008110-0123456789ABCDEF
    00008110-0123456789abcdef
  old device
    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  note 11223344556677889900aabbccddeeff00112233
`
	got := parseDeviceUDIDs(out)
	want := []string{testUDID, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("parseDeviceUDIDs = %v, want %v", got, want)
	}
	if udids := parseDeviceUDIDs("  My Mac local\n    mac\n"); len(udids) != 0 {
		t.Fatalf("local mac must not be treated as device: %v", udids)
	}
}

func TestSHAHelpers(t *testing.T) {
	sum := strings.Repeat("a", 64)
	if !isValidSHA256(sum) || !isValidSHA256("sha256:"+strings.ToUpper(sum)) {
		t.Fatal("valid sha256 rejected")
	}
	for _, invalid := range []string{"", "abc", strings.Repeat("z", 64), strings.Repeat("a", 63)} {
		if isValidSHA256(invalid) {
			t.Fatalf("invalid sha256 accepted: %q", invalid)
		}
	}
	if got := normalizeSHA("  SHA256:" + strings.ToUpper(sum) + " "); got != sum {
		t.Fatalf("normalizeSHA = %q", got)
	}
}

func TestDownloadAndReplace(t *testing.T) {
	var hits int32
	payload := []byte("ipa-payload")
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		switch r.URL.Path {
		case "/ok.ipa":
			_, _ = w.Write(payload)
		case "/missing":
			http.NotFound(w, r)
		default:
			_, _ = w.Write([]byte("other"))
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	dest := filepath.Join(a.dataRoot, "dl", "app.ipa")
	sum := sha256Hex(payload)
	if err := a.download(server.URL+"/ok.ipa", "sha256:"+sum, dest, false); err != nil {
		t.Fatalf("download failed: %v", err)
	}
	got, err := os.ReadFile(dest)
	if err != nil || !bytes.Equal(got, payload) {
		t.Fatalf("downloaded content mismatch: %q %v", got, err)
	}
	if err := a.download(server.URL+"/ok.ipa", sum, dest, true); err != nil {
		t.Fatalf("cached download failed: %v", err)
	}
	if atomic.LoadInt32(&hits) != 1 {
		t.Fatalf("expected cached download to skip network, hits=%d", hits)
	}
	dest2 := filepath.Join(a.dataRoot, "dl", "app2.ipa")
	if err := a.download(server.URL+"/other", "sha256:"+sum, dest2, false); err == nil {
		t.Fatal("expected sha mismatch")
	} else if exitCode(err) != exitDownload {
		t.Fatalf("sha mismatch exit code = %d, err=%v", exitCode(err), err)
	}
	if _, err := os.Stat(dest2); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("mismatched download must not be kept: %v", err)
	}
	if err := a.download(server.URL+"/missing", "", dest2, false); err == nil || exitCode(err) != exitDownload {
		t.Fatalf("HTTP 404 error = %v", err)
	}
	if err := a.download("ftp://example.com/a.ipa", "", dest2, false); err == nil || exitCode(err) != exitDownload {
		t.Fatalf("invalid scheme error = %v", err)
	}
	if err := a.download("not a url", "", dest2, false); err == nil || exitCode(err) != exitDownload {
		t.Fatalf("invalid url error = %v", err)
	}

	replacement := filepath.Join(a.dataRoot, "replacement")
	if err := os.WriteFile(replacement, []byte("new"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := replaceFile(replacement, dest); err != nil {
		t.Fatalf("replaceFile failed: %v", err)
	}
	got, _ = os.ReadFile(dest)
	if string(got) != "new" {
		t.Fatalf("replaceFile content = %q", got)
	}
}

func makeTarGz(t *testing.T, name, content string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gz := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gz)
	if err := tw.WriteHeader(&tar.Header{Name: "dir/readme.txt", Mode: 0o644, Size: int64(len("readme")), Typeflag: tar.TypeReg}); err != nil {
		t.Fatal(err)
	}
	if _, err := tw.Write([]byte("readme")); err != nil {
		t.Fatal(err)
	}
	if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o755, Size: int64(len(content)), Typeflag: tar.TypeReg}); err != nil {
		t.Fatal(err)
	}
	if _, err := tw.Write([]byte(content)); err != nil {
		t.Fatal(err)
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	if err := gz.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func makeZip(t *testing.T, name, content string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	if _, err := zw.Create("dir/readme.txt"); err != nil {
		t.Fatal(err)
	}
	w, err := zw.Create(name)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write([]byte(content)); err != nil {
		t.Fatal(err)
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestExtractArchive(t *testing.T) {
	dir := t.TempDir()
	tarPath := filepath.Join(dir, "a.tar.gz")
	if err := os.WriteFile(tarPath, makeTarGz(t, "nested/cider", "mac-binary"), 0o600); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "out-cider")
	if err := extractFileFromTarGz(tarPath, "cider", out); err != nil {
		t.Fatalf("tar extract failed: %v", err)
	}
	data, _ := os.ReadFile(out)
	if string(data) != "mac-binary" {
		t.Fatalf("tar extracted = %q", data)
	}
	if err := extractFileFromTarGz(tarPath, "missing", out); err == nil {
		t.Fatal("expected missing tar entry error")
	}
	zipPath := filepath.Join(dir, "a.zip")
	if err := os.WriteFile(zipPath, makeZip(t, "nested/cider.exe", "win-binary"), 0o600); err != nil {
		t.Fatal(err)
	}
	outWin := filepath.Join(dir, "out-cider.exe")
	if err := extractFileFromZip(zipPath, "cider.exe", outWin); err != nil {
		t.Fatalf("zip extract failed: %v", err)
	}
	data, _ = os.ReadFile(outWin)
	if string(data) != "win-binary" {
		t.Fatalf("zip extracted = %q", data)
	}
	if err := extractFileFromZip(zipPath, "missing.exe", outWin); err == nil {
		t.Fatal("expected missing zip entry error")
	}
}

func TestEnsureCiderDownloadVerifyAndForce(t *testing.T) {
	content := "fake-cider-binary"
	archive := makeTarGz(t, "cider", content)
	if runtime.GOOS == "windows" {
		archive = makeZip(t, "cider.exe", content)
	}
	var hits int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		_, _ = w.Write(archive)
	}))
	defer server.Close()

	runner := newFakeRunner()
	runner.outputs[argsKey("--version")] = "cider 0.1.6\n"
	a, out, _ := newTestInstaller(t, runner)
	a.spec.Assets[a.goarch] = ciderAsset{URL: server.URL + "/cider", SHA256: sha256Hex(archive)}
	path, err := a.ensureCider(false)
	if err != nil {
		t.Fatalf("ensureCider failed: %v", err)
	}
	if path != a.ciderPath() {
		t.Fatalf("path = %q, want %q", path, a.ciderPath())
	}
	data, err := os.ReadFile(path)
	if err != nil || string(data) != content {
		t.Fatalf("cider content = %q, err=%v", data, err)
	}
	if runtime.GOOS != "windows" {
		fi, _ := os.Stat(path)
		if fi.Mode().Perm()&0o111 == 0 {
			t.Fatalf("cider is not executable: %v", fi.Mode())
		}
	}
	if hits != 1 {
		t.Fatalf("download hits = %d, want 1", hits)
	}
	if !strings.Contains(out.String(), "cider 已就绪") {
		t.Fatalf("missing setup output: %s", out.String())
	}
	if _, err := a.ensureCider(false); err != nil {
		t.Fatalf("second ensureCider failed: %v", err)
	}
	if hits != 1 {
		t.Fatalf("existing cider should not re-download, hits=%d", hits)
	}
	if _, err := a.ensureCider(true); err != nil {
		t.Fatalf("force ensureCider failed: %v", err)
	}
	if hits != 2 {
		t.Fatalf("force should re-download, hits=%d", hits)
	}

	badSHA, _, _ := newTestInstaller(t, newFakeRunner())
	badSHA.spec.Assets[badSHA.goarch] = ciderAsset{URL: server.URL + "/cider", SHA256: "bad"}
	if _, err := badSHA.ensureCider(false); err == nil || exitCode(err) != exitDependency {
		t.Fatalf("invalid SHA spec error = %v", err)
	}
	if hits != 2 {
		t.Fatalf("invalid SHA spec must not download, hits=%d", hits)
	}

	missingArch, _, _ := newTestInstaller(t, newFakeRunner())
	missingArch.spec.Assets = map[string]ciderAsset{}
	if _, err := missingArch.ensureCider(false); err == nil || exitCode(err) != exitDependency {
		t.Fatalf("missing arch error = %v", err)
	}
}

func TestEnsureCiderCustomPathAndVersionFailure(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	custom := filepath.Join(t.TempDir(), "custom-cider")
	t.Setenv(ciderPathEnv, custom)
	if _, err := a.ensureCider(false); err == nil || exitCode(err) != exitDependency {
		t.Fatalf("missing custom cider error = %v", err)
	}
	if err := os.WriteFile(custom, []byte("x"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got, err := a.ensureCider(false); err != nil || got != custom {
		t.Fatalf("custom cider = %q, %v", got, err)
	}

	t.Setenv(ciderPathEnv, "")
	runner.outputErrs[argsKey("--version")] = errors.New("boom")
	runner.outputs[argsKey("--version")] = "cannot run"
	archive := makeTarGz(t, "cider", "bin")
	if runtime.GOOS == "windows" {
		archive = makeZip(t, "cider.exe", "bin")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(archive)
	}))
	defer server.Close()
	b, _, _ := newTestInstaller(t, runner)
	b.spec.Assets[b.goarch] = ciderAsset{URL: server.URL + "/c", SHA256: sha256Hex(archive)}
	if _, err := b.ensureCider(false); err == nil || exitCode(err) != exitDependency || !strings.Contains(err.Error(), "无法运行") {
		t.Fatalf("bad cider run error = %v", err)
	}
}

func TestDoctorReportsDependenciesDeviceAndAccount(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	if code, err := a.Execute([]string{"doctor"}); code != 0 || err != nil {
		t.Fatalf("doctor without cider = %d, %v", code, err)
	}
	if !strings.Contains(out.String(), "[缺失] cider") {
		t.Fatalf("doctor missing cider output: %s", out.String())
	}

	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "  > user@example.com\n")
	runner.outputs[argsKey("account", "list")] = "  * user@example.com\n"
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatalf("doctor failed: %v", err)
	}
	text := out.String()
	for _, want := range []string{"[OK] cider", "[OK] 发现设备: " + testUDID, "[账号] * user@example.com", "支持级别: " + a.spec.SupportLevel} {
		if !strings.Contains(text, want) {
			t.Fatalf("doctor output missing %q:\n%s", want, text)
		}
	}

	runner.outputs[argsKey("account", "list")] = "  › No accounts found. Use 'cider account login' to add one.\n"
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "Apple ID: 未登录") {
		t.Fatalf("doctor missing login hint: %s", out.String())
	}

	runner.outputErrs[argsKey("device", "list")] = errors.New("usbmux down")
	a.spec.DriverHint = "install driver"
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "设备枚举失败") || !strings.Contains(out.String(), "install driver") {
		t.Fatalf("doctor device failure output: %s", out.String())
	}

	runner.outputs[argsKey("account", "list")] = ""
	runner.outputs[argsKey("device", "list")] = "  My Mac local\n    mac\n"
	runner.outputErrs[argsKey("device", "list")] = nil
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "未发现通过 USB 连接的 iPhone/iPad") {
		t.Fatalf("doctor no device output: %s", out.String())
	}
	runner.outputErrs[argsKey("--version")] = errors.New("bad")
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "[异常] cider 无法运行") {
		t.Fatalf("doctor bad cider output: %s", out.String())
	}
	runner.outputErrs[argsKey("account", "list")] = errors.New("account fail")
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "读取 Apple ID 状态失败") {
		t.Fatalf("doctor account error output: %s", out.String())
	}

	a.stdinTTY = func() bool { return false }
	out.Reset()
	if _, err := a.Execute([]string{"doctor"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "当前不是交互终端") {
		t.Fatalf("doctor non-tty output: %s", out.String())
	}
}

func TestLoginRequiresTTYAndPassesOnlyEmail(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	a.stdinTTY = func() bool { return false }
	code, err := a.Execute([]string{"login", "--apple-id", "user@example.com"})
	if code != exitNeedsLogin || err == nil || !strings.Contains(err.Error(), "可交互终端") {
		t.Fatalf("non-tty login = %d, %v", code, err)
	}
	if len(runner.calls) != 0 {
		t.Fatalf("non-tty login must not call cider: %+v", runner.calls)
	}

	a.stdinTTY = func() bool { return true }
	installFakeCider(t, a, "bin")
	code, err = a.Execute([]string{"login", "--apple-id", " user@example.com "})
	if code != 0 || err != nil {
		t.Fatalf("login = %d, %v", code, err)
	}
	if len(runner.calls) != 1 {
		t.Fatalf("login calls = %+v", runner.calls)
	}
	want := []string{"account", "login", "-u", "user@example.com"}
	if !reflect.DeepEqual(runner.calls[0].args, want) {
		t.Fatalf("login args = %v, want %v", runner.calls[0].args, want)
	}
	if !strings.Contains(out.String(), "不会保存密码") {
		t.Fatalf("login output: %s", out.String())
	}

	runner.runErrs[argsKey("account", "login", "-u", "user@example.com")] = errors.New("bad credentials")
	code, err = a.Execute([]string{"login", "--apple-id", "user@example.com"})
	if code != exitNeedsLogin || err == nil {
		t.Fatalf("failed login = %d, %v", code, err)
	}

	code, err = a.Execute([]string{"login", "--help"})
	if code != 0 || err != nil || !strings.Contains(out.String(), "用法：") {
		t.Fatalf("login help = %d, %v", code, err)
	}
}

func TestLogoutCallsCiderAccountLogout(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	code, err := a.Execute([]string{"logout"})
	if code != 0 || err != nil {
		t.Fatalf("logout = %d, %v", code, err)
	}
	want := []string{"account", "logout"}
	if len(runner.calls) != 1 || !reflect.DeepEqual(runner.calls[0].args, want) {
		t.Fatalf("logout calls = %+v, want %v", runner.calls, want)
	}
	if !strings.Contains(out.String(), "已退出 Apple ID 登录") {
		t.Fatalf("logout output: %s", out.String())
	}
	runner.runErrs[argsKey("account", "logout")] = errors.New("keychain locked")
	code, err = a.Execute([]string{"logout"})
	if code != exitGeneral || err == nil || !strings.Contains(err.Error(), "退出 Apple ID 登录失败") {
		t.Fatalf("failed logout = %d, %v", code, err)
	}
}

func TestLoginChecksDependenciesOnlyInInteractiveTerminal(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	deps := &fakeDependencyManager{supported: true, statuses: missingDependencyStatuses()[:1]}
	a.deps = deps

	a.stdinTTY = func() bool { return false }
	if code, err := a.Execute([]string{"login", "--apple-id", "user@example.com"}); code != exitNeedsLogin || err == nil {
		t.Fatalf("non-tty login = %d, %v", code, err)
	}
	if len(deps.installed) != 0 {
		t.Fatalf("non-tty login must not install dependencies: %v", deps.installed)
	}

	a.stdinTTY = func() bool { return true }
	a.in = strings.NewReader("n\n")
	a.promptReader = nil
	out.Reset()
	if code, err := a.Execute([]string{"login", "--apple-id", "user@example.com"}); code != 0 || err != nil {
		t.Fatalf("declined login dependency = %d, %v\n%s", code, err, out.String())
	}
	if len(deps.installed) != 0 || !strings.Contains(out.String(), "已跳过") {
		t.Fatalf("declined dependency must be skipped: %v, %s", deps.installed, out.String())
	}
	if len(runner.runs()) != 1 || runner.runs()[0][0] != "account" {
		t.Fatalf("login should continue after declining dependency: %+v", runner.runs())
	}

	a.in = strings.NewReader("y\n")
	a.promptReader = nil
	out.Reset()
	if code, err := a.Execute([]string{"login", "--apple-id", "user@example.com"}); code != 0 || err != nil {
		t.Fatalf("confirmed login dependency = %d, %v\n%s", code, err, out.String())
	}
	if !reflect.DeepEqual(deps.installed, []string{depVCRuntime}) {
		t.Fatalf("interactive login installed = %v", deps.installed)
	}

	a.deps = &fakeDependencyManager{
		supported: true,
		statuses:  missingDependencyStatuses()[:1],
		err:       errors.New("user canceled UAC"),
	}
	a.in = strings.NewReader("y\n")
	a.promptReader = nil
	before := len(runner.calls)
	if code, err := a.Execute([]string{"login", "--apple-id", "user@example.com"}); err == nil || !strings.Contains(err.Error(), "user canceled UAC") {
		t.Fatalf("login dependency failure = %d, %v", code, err)
	}
	if len(runner.calls) != before {
		t.Fatalf("cider login must not run after dependency failure: %+v", runner.calls[before:])
	}
}

func TestInstallFlowSavesStateAndUsesExpectedCommands(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	ipaData := []byte("unsigned-ipa")
	ipaPath := filepath.Join(t.TempDir(), "SodaClean-unsigned.ipa")
	if err := os.WriteFile(ipaPath, ipaData, 0o600); err != nil {
		t.Fatal(err)
	}
	fakeLoginOutputs(runner, testUDID, "  * user@example.com\n")

	code, err := a.Execute([]string{
		"install", "--ipa", ipaPath, "--team-id", "TEAM123456", "--bundle-id", "com.example.alt",
	})
	if code != 0 || err != nil {
		t.Fatalf("install = %d, %v\n%s", code, err, out.String())
	}
	wants := [][]string{
		{"device", "list"},
		{"account", "list"},
		{"account", "team", "-t", "TEAM123456"},
		{"device", "trust", "-u", testUDID},
		{"sign", ipaPath, "--apple-id", "--install", "--refresh", "-u", testUDID, "--custom-identifier", "com.example.alt"},
		{"--version"},
	}
	if len(runner.calls) != len(wants) {
		t.Fatalf("calls = %+v, want %d calls", runner.calls, len(wants))
	}
	for i, want := range wants {
		if !reflect.DeepEqual(runner.calls[i].args, want) {
			t.Fatalf("call %d = %v, want %v", i, runner.calls[i].args, want)
		}
	}
	st, err := a.loadState()
	if err != nil {
		t.Fatalf("loadState failed: %v", err)
	}
	if st.UDID != testUDID || st.TeamID != "TEAM123456" || st.BundleID != "com.example.alt" {
		t.Fatalf("state identity mismatch: %+v", st)
	}
	if !st.InstalledAt.Equal(fixedNow) || !st.ExpiresAt.Equal(fixedNow.Add(freeProfileExpiry)) {
		t.Fatalf("state timestamps mismatch: %+v", st)
	}
	if st.SourceIPA != ipaPath || st.SourceSHA256 != sha256Hex(ipaData) || st.SourceURL != "" {
		t.Fatalf("state source mismatch: %+v", st)
	}
	if st.CiderVersion != "cider 0.1.6" {
		t.Fatalf("state cider version = %q", st.CiderVersion)
	}
	text := out.String()
	for _, want := range []string{"[OK] 已签名并安装到设备 " + testUDID, "到期前请连接设备并运行：sodaclean-install refresh"} {
		if !strings.Contains(text, want) {
			t.Fatalf("install output missing %q:\n%s", want, text)
		}
	}
}

func TestInstallDefaultBundleAndErrors(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	ipaPath := filepath.Join(t.TempDir(), "app.ipa")
	if err := os.WriteFile(ipaPath, []byte("ipa"), 0o600); err != nil {
		t.Fatal(err)
	}
	fakeLoginOutputs(runner, testUDID, "user@example.com")

	if code, err := a.Execute([]string{"install", "--ipa", ipaPath}); code != 0 || err != nil {
		t.Fatalf("default install = %d, %v", code, err)
	}
	lastSign := runner.runs()[len(runner.runs())-1]
	if strings.Contains(strings.Join(lastSign, " "), "--custom-identifier") {
		t.Fatalf("default bundle id should not pass custom identifier: %v", lastSign)
	}
	st, _ := a.loadState()
	if st.BundleID != defaultBundleID {
		t.Fatalf("default state bundle = %q", st.BundleID)
	}

	noLogin := newFakeRunner()
	b, _, _ := newTestInstaller(t, noLogin)
	installFakeCider(t, b, "bin")
	noLogin.outputs[argsKey("device", "list")] = fmt.Sprintf("    %s\n", testUDID)
	noLogin.outputs[argsKey("account", "list")] = "No accounts found. Use 'cider account login'"
	code, err := b.Execute([]string{"install", "--ipa", ipaPath})
	if code != exitNeedsLogin || err == nil || !strings.Contains(err.Error(), "尚未登录 Apple ID") {
		t.Fatalf("not logged in = %d, %v", code, err)
	}
	for _, call := range noLogin.calls {
		if len(call.args) > 1 && (call.args[0] == "sign" || call.args[0] == "device" && call.args[1] == "trust") {
			t.Fatalf("must not sign/trust before login: %+v", call)
		}
	}

	multi := newFakeRunner()
	c, _, _ := newTestInstaller(t, multi)
	installFakeCider(t, c, "bin")
	multi.outputs[argsKey("device", "list")] = "    00008110-0123456789ABCDEF\n    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n"
	code, err = c.Execute([]string{"install", "--ipa", ipaPath})
	if code != exitDevice || err == nil || !strings.Contains(err.Error(), "多台设备") {
		t.Fatalf("multi device = %d, %v", code, err)
	}

	if code, err := a.Execute([]string{"install", "--ipa", ipaPath, "--ipa-url", "https://example.com/a.ipa"}); code != exitUsage || err == nil {
		t.Fatalf("conflicting ipa args = %d, %v", code, err)
	}
	if code, err := a.Execute([]string{"install", "--ipa", filepath.Join(t.TempDir(), "nope.ipa")}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "IPA 文件不存在") {
		t.Fatalf("missing ipa file = %d, %v", code, err)
	}
	if code, err := a.Execute([]string{"install", "--ipa", ipaPath, "--sha256", strings.Repeat("b", 64)}); code != exitDownload || err == nil || !strings.Contains(err.Error(), "SHA256 不匹配") {
		t.Fatalf("bad local sha = %d, %v", code, err)
	}

	failSign := newFakeRunner()
	d, _, _ := newTestInstaller(t, failSign)
	installFakeCider(t, d, "bin")
	fakeLoginOutputs(failSign, testUDID, "user@example.com")
	signKey := argsKey("sign", ipaPath, "--apple-id", "--install", "--refresh", "-u", testUDID)
	failSign.runErrs[signKey] = errors.New("install failed")
	code, err = d.Execute([]string{"install", "--ipa", ipaPath, "--udid", testUDID})
	if code != exitGeneral || err == nil || !strings.Contains(err.Error(), "签名或安装失败") {
		t.Fatalf("sign failure = %d, %v", code, err)
	}
	if _, stateErr := d.loadState(); !errors.Is(stateErr, os.ErrNotExist) {
		t.Fatalf("state must not be saved on sign failure: %v", stateErr)
	}

	trustFail := newFakeRunner()
	e, _, _ := newTestInstaller(t, trustFail)
	installFakeCider(t, e, "bin")
	fakeLoginOutputs(trustFail, testUDID, "user@example.com")
	e.spec.DriverHint = "driver hint"
	trustFail.runErrs[argsKey("device", "trust", "-u", testUDID)] = errors.New("not trusted")
	code, err = e.Execute([]string{"install", "--ipa", ipaPath, "--udid", testUDID})
	if code != exitDevice || err == nil || !strings.Contains(err.Error(), "driver hint") {
		t.Fatalf("trust failure = %d, %v", code, err)
	}

	teamFail := newFakeRunner()
	f, _, _ := newTestInstaller(t, teamFail)
	installFakeCider(t, f, "bin")
	fakeLoginOutputs(teamFail, testUDID, "user@example.com")
	teamFail.runErrs[argsKey("account", "team", "-t", "BAD")] = errors.New("no team")
	code, err = f.Execute([]string{"install", "--ipa", ipaPath, "--team-id", "BAD"})
	if code != exitGeneral || err == nil || !strings.Contains(err.Error(), "选择 Team BAD 失败") {
		t.Fatalf("team failure = %d, %v", code, err)
	}
}

func TestResolveIPADownloadAndEnvURL(t *testing.T) {
	var hits int32
	payload := []byte("release-ipa")
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		_, _ = w.Write(payload)
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	sum := sha256Hex(payload)
	url := server.URL + "/SodaClean-unsigned.ipa"
	path, sourceURL, gotSHA, err := a.resolveIPA("", url, sum)
	if err != nil {
		t.Fatalf("resolveIPA url failed: %v", err)
	}
	wantPath := filepath.Join(a.dataRoot, "downloads", "ipa", "SodaClean-unsigned.ipa")
	if path != wantPath || sourceURL != url || gotSHA != sum {
		t.Fatalf("resolveIPA result = %q %q %q", path, sourceURL, gotSHA)
	}
	data, _ := os.ReadFile(path)
	if !bytes.Equal(data, payload) {
		t.Fatalf("downloaded ipa = %q", data)
	}
	if _, _, _, err := a.resolveIPA("", url, sum); err != nil {
		t.Fatalf("cached resolveIPA failed: %v", err)
	}
	if hits != 1 {
		t.Fatalf("expected cached IPA reuse, hits=%d", hits)
	}

	_, _, _, err = a.resolveIPA("", server.URL+"/", "")
	if err != nil {
		t.Fatalf("root url resolve failed: %v", err)
	}
	if _, err := os.Stat(filepath.Join(a.dataRoot, "downloads", "ipa", defaultIPAFile)); err != nil {
		t.Fatalf("default IPA filename not used: %v", err)
	}

	t.Setenv(ipaURLEnv, url)
	path2, _, _, err := a.resolveIPA("", "", sum)
	if err != nil || path2 != wantPath {
		t.Fatalf("env ipa url = %q, %v", path2, err)
	}

	if _, _, _, err := a.resolveIPA("", "ftp://example.com/a.ipa", ""); err == nil || exitCode(err) != exitUsage {
		t.Fatalf("invalid ipa url error = %v", err)
	}
	local := filepath.Join(t.TempDir(), "local.ipa")
	if err := os.WriteFile(local, payload, 0o600); err != nil {
		t.Fatal(err)
	}
	abs, _, sha, err := a.resolveIPA(local, "", sum)
	if err != nil || abs != local || sha != sum {
		t.Fatalf("local resolve = %q %q %v", abs, sha, err)
	}
}

func TestRefreshAndState(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "user@example.com")

	if code, err := a.Execute([]string{"status"}); code != 0 || err != nil || !strings.Contains(out.String(), "尚未记录安装") {
		t.Fatalf("status without state = %d, %v, %s", code, err, out.String())
	}
	if code, err := a.Execute([]string{"refresh"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "没有找到安装记录") {
		t.Fatalf("refresh without state = %d, %v", code, err)
	}

	st := installState{
		Platform:     a.goos,
		SourceIPA:    "/tmp/app.ipa",
		SourceURL:    "https://example.com/app.ipa",
		SourceSHA256: strings.Repeat("c", 64),
		UDID:         testUDID,
		TeamID:       "TEAM",
		BundleID:     "com.example.alt",
		InstalledAt:  fixedNow.Add(-48 * time.Hour),
		ExpiresAt:    fixedNow.Add(5*24*time.Hour + 12*time.Hour),
		CiderVersion: "cider 0.1.6",
	}
	if err := a.saveState(st); err != nil {
		t.Fatalf("saveState failed: %v", err)
	}
	fi, err := os.Stat(a.statePath())
	if err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS != "windows" && fi.Mode().Perm() != 0o600 {
		t.Fatalf("state permissions = %o", fi.Mode().Perm())
	}
	out.Reset()
	if code, err := a.Execute([]string{"status"}); code != 0 || err != nil {
		t.Fatalf("status = %d, %v", code, err)
	}
	text := out.String()
	for _, want := range []string{
		"设备 UDID: " + testUDID, "Bundle ID: com.example.alt", "Team ID: TEAM",
		"来源地址: https://example.com/app.ipa", "IPA SHA256: " + strings.Repeat("c", 64),
		"状态: 剩余约 5 天",
	} {
		if !strings.Contains(text, want) {
			t.Fatalf("status output missing %q:\n%s", want, text)
		}
	}

	out.Reset()
	if code, err := a.Execute([]string{"refresh"}); code != 0 || err != nil {
		t.Fatalf("refresh = %d, %v\n%s", code, err, out.String())
	}
	lastRun := runner.runs()[len(runner.runs())-1]
	want := []string{"refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.alt"}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("refresh args = %v, want %v", lastRun, want)
	}
	updated, err := a.loadState()
	if err != nil {
		t.Fatal(err)
	}
	if !updated.RefreshedAt.Equal(fixedNow) || !updated.ExpiresAt.Equal(fixedNow.Add(freeProfileExpiry)) || updated.UDID != testUDID {
		t.Fatalf("refresh state mismatch: %+v", updated)
	}

	runner.runErrs[argsKey("refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.alt")] = errors.New("refresh failed")
	if code, err := a.Execute([]string{"refresh"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "续签失败") {
		t.Fatalf("refresh failure = %d, %v", code, err)
	}
	runner.runErrs[argsKey("refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.alt")] = nil

	// Custom UDID and empty bundle fall back to defaults.
	emptyBundle := st
	emptyBundle.BundleID = ""
	if err := a.saveState(emptyBundle); err != nil {
		t.Fatal(err)
	}
	if code, err := a.Execute([]string{"refresh", "--udid", "00008110-0123456789ABCDE0"}); code != 0 || err != nil {
		t.Fatalf("refresh custom udid = %d, %v", code, err)
	}
	lastRun = runner.runs()[len(runner.runs())-1]
	want = []string{"refresh", "run", "--udid", "00008110-0123456789ABCDE0", "--bundle-id", defaultBundleID}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("refresh defaults = %v, want %v", lastRun, want)
	}

	// Expired status.
	expired := updated
	expired.ExpiresAt = fixedNow.Add(-time.Hour)
	if err := a.saveState(expired); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	if _, err := a.Execute([]string{"status"}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "已超过预计到期时间") {
		t.Fatalf("expired status output: %s", out.String())
	}

	notLogged := newFakeRunner()
	b, _, _ := newTestInstaller(t, notLogged)
	installFakeCider(t, b, "bin")
	notLogged.outputs[argsKey("device", "list")] = fmt.Sprintf("    %s\n", testUDID)
	notLogged.outputs[argsKey("account", "list")] = "No accounts found"
	if err := b.saveState(st); err != nil {
		t.Fatal(err)
	}
	if code, err := b.Execute([]string{"refresh"}); code != exitNeedsLogin || err == nil {
		t.Fatalf("refresh not logged in = %d, %v", code, err)
	}
}

func TestResolveUDIDAndDeviceErrors(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	a.spec.DriverHint = "driver hint"

	runner.outputs[argsKey("device", "list")] = "  My Mac local\n    mac\n"
	if _, err := a.resolveUDID(""); err == nil || exitCode(err) != exitDevice || !strings.Contains(err.Error(), "driver hint") {
		t.Fatalf("no devices error = %v", err)
	}
	runner.outputs[argsKey("device", "list")] = fmt.Sprintf("  iPhone\n    %s\n", testUDID)
	if got, err := a.resolveUDID(""); err != nil || got != testUDID {
		t.Fatalf("single device = %q, %v", got, err)
	}
	if got, err := a.resolveUDID("explicit-id"); err != nil || got != "explicit-id" {
		t.Fatalf("explicit udid = %q, %v", got, err)
	}
	runner.outputs[argsKey("device", "list")] = "    00008110-0123456789ABCDEF\n    aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n"
	if _, err := a.resolveUDID(""); err == nil || exitCode(err) != exitDevice || !strings.Contains(err.Error(), "多台设备") {
		t.Fatalf("multi device error = %v", err)
	}
	runner.outputErrs[argsKey("device", "list")] = errors.New("usbmux failed")
	runner.outputs[argsKey("device", "list")] = "usb error detail"
	if _, _, err := a.connectedDevices(); err == nil || exitCode(err) != exitDevice || !strings.Contains(err.Error(), "driver hint") {
		t.Fatalf("device list error = %v", err)
	}

	accountError := newFakeRunner()
	b, _, _ := newTestInstaller(t, accountError)
	accountError.outputErrs[argsKey("account", "list")] = errors.New("account error")
	if err := b.ensureLoggedIn(b.ciderPath()); err == nil || exitCode(err) != exitGeneral || !strings.Contains(err.Error(), "读取 Apple ID 登录状态失败") {
		t.Fatalf("account list error = %v", err)
	}
}

func TestTeamTrustAndUsage(t *testing.T) {
	runner := newFakeRunner()
	a, out, errOut := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "user@example.com")

	if code, err := a.Execute([]string{"team"}); code != exitUsage || err == nil {
		t.Fatalf("team without id = %d, %v", code, err)
	}
	if code, err := a.Execute([]string{"team", "--team-id", "TEAM1"}); code != 0 || err != nil {
		t.Fatalf("team = %d, %v", code, err)
	}
	if got := runner.calls[len(runner.calls)-1].args; !reflect.DeepEqual(got, []string{"account", "team", "-t", "TEAM1"}) {
		t.Fatalf("team args = %v", got)
	}
	runner.runErrs[argsKey("account", "team", "-t", "BAD")] = errors.New("bad team")
	if code, err := a.Execute([]string{"team", "--team-id", "BAD"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "选择 Team 失败") {
		t.Fatalf("team failure = %d, %v", code, err)
	}

	out.Reset()
	if code, err := a.Execute([]string{"trust"}); code != 0 || err != nil {
		t.Fatalf("trust = %d, %v\n%s", code, err, out.String())
	}
	if got := runner.calls[len(runner.calls)-1].args; !reflect.DeepEqual(got, []string{"device", "trust", "-u", testUDID}) {
		t.Fatalf("trust args = %v", got)
	}
	runner.runErrs[argsKey("device", "trust", "-u", testUDID)] = errors.New("not trusted")
	if code, err := a.Execute([]string{"trust"}); code != exitDevice || err == nil || !strings.Contains(err.Error(), "设备信任失败") {
		t.Fatalf("trust failure = %d, %v", code, err)
	}

	if code, err := a.Execute(nil); code != exitUsage || err != nil || !strings.Contains(errOut.String(), "用法：") {
		t.Fatalf("empty args = %d, %v, %s", code, err, errOut.String())
	}
	if code, err := a.Execute([]string{"unknown"}); code != exitUsage || err == nil || !strings.Contains(err.Error(), "未知命令") {
		t.Fatalf("unknown command = %d, %v", code, err)
	}
	out.Reset()
	if code, err := a.Execute([]string{"version"}); code != 0 || err != nil || !strings.Contains(out.String(), "sodaclean-install") || !strings.Contains(out.String(), a.spec.SupportLevel) {
		t.Fatalf("version = %d, %v, %s", code, err, out.String())
	}
	out.Reset()
	if code, err := a.Execute([]string{"help"}); code != 0 || err != nil || !strings.Contains(out.String(), "sodaclean-install") {
		t.Fatalf("help = %d, %v", code, err)
	}
	for _, cmd := range []string{"setup", "doctor", "login", "logout", "team", "trust", "install", "refresh", "status"} {
		out.Reset()
		if code, err := a.Execute([]string{cmd, "--help"}); code != 0 || err != nil || !strings.Contains(out.String(), "用法：") {
			t.Fatalf("%s --help = %d, %v, %s", cmd, code, err, out.String())
		}
	}
	if code, err := a.Execute([]string{"status", "--bogus"}); code != exitUsage || err == nil {
		t.Fatalf("bad flag = %d, %v", code, err)
	}
	if code, err := a.Execute([]string{"version", "extra"}); code != 0 || err != nil {
		t.Fatalf("version extra args = %d, %v", code, err)
	}
}

func TestSetupAndDataRootEnv(t *testing.T) {
	archive := makeTarGz(t, "cider", "bin")
	if runtime.GOOS == "windows" {
		archive = makeZip(t, "cider.exe", "bin")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(archive)
	}))
	defer server.Close()
	runner := newFakeRunner()
	runner.outputs[argsKey("--version")] = "cider 0.1.6"
	a, out, _ := newTestInstaller(t, runner)
	a.spec.Assets[a.goarch] = ciderAsset{URL: server.URL + "/c", SHA256: sha256Hex(archive)}
	if code, err := a.Execute([]string{"setup"}); code != 0 || err != nil {
		t.Fatalf("setup = %d, %v", code, err)
	}
	if !strings.Contains(out.String(), "下一步：sodaclean-install doctor") {
		t.Fatalf("setup output: %s", out.String())
	}

	custom := filepath.Join(t.TempDir(), "home")
	t.Setenv(dataRootEnv, custom)
	got, err := defaultDataRoot()
	if err != nil || got != filepath.Clean(custom) {
		t.Fatalf("defaultDataRoot env = %q, %v", got, err)
	}
}

func TestLegacyDataRootMigrationAndEnvFallback(t *testing.T) {
	base := t.TempDir()
	legacy := filepath.Join(base, "ztappclean-install")
	root := filepath.Join(base, "sodaclean-install")
	if err := os.MkdirAll(filepath.Join(legacy, "bin"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(legacy, "bin", "cider"), []byte("patched"), 0o755); err != nil {
		t.Fatal(err)
	}
	if got := migrateLegacyDataRoot(root); got != root {
		t.Fatalf("migrateLegacyDataRoot = %q, want %q", got, root)
	}
	if _, err := os.Stat(filepath.Join(root, "bin", "cider")); err != nil {
		t.Fatalf("migrated cider missing: %v", err)
	}
	if _, err := os.Stat(legacy); !os.IsNotExist(err) {
		t.Fatalf("legacy data root should be moved, stat err = %v", err)
	}
	if got := migrateLegacyDataRoot(root); got != root {
		t.Fatalf("existing root should be kept, got %q", got)
	}

	customLegacy := filepath.Join(base, "legacy-home")
	t.Setenv(dataRootEnv, "")
	t.Setenv(legacyDataRootEnv, customLegacy)
	got, err := defaultDataRoot()
	if err != nil || got != filepath.Clean(customLegacy) {
		t.Fatalf("defaultDataRoot legacy env = %q, %v", got, err)
	}

	customCider := filepath.Join(base, "bin", "cider")
	t.Setenv(ciderPathEnv, "")
	t.Setenv(legacyCiderPathEnv, customCider)
	a, _, _ := newTestInstaller(t, newFakeRunner())
	if a.ciderPath() != filepath.Clean(customCider) {
		t.Fatalf("ciderPath legacy env = %q", a.ciderPath())
	}
}

func TestParseFlagsHelpAndExtraArgs(t *testing.T) {
	fs, err := parseFlags("demo", []string{"--help"}, func(fs *flag.FlagSet) {})
	if !errors.Is(err, flag.ErrHelp) || fs == nil {
		t.Fatalf("parseFlags help = %v, %v", fs, err)
	}
	if _, err := parseFlags("demo", []string{"extra"}, func(fs *flag.FlagSet) {}); err == nil || exitCode(err) != exitUsage {
		t.Fatalf("parseFlags extra = %v", err)
	}
	if _, err := parseFlags("demo", []string{"--bad"}, func(fs *flag.FlagSet) {}); err == nil || exitCode(err) != exitUsage {
		t.Fatalf("parseFlags bad = %v", err)
	}
}

func TestDoctorJSONUnavailableWhenCiderCannotRun(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "broken")
	runner.outputErrs[argsKey("--version")] = errors.New("boom")
	runner.outputs[argsKey("--version")] = "cannot run"
	runner.outputs[argsKey("device", "list")] = ""
	runner.outputs[argsKey("account", "list")] = "No accounts found"

	out.Reset()
	if code, err := a.Execute([]string{"doctor", "--json"}); code != 0 || err != nil {
		t.Fatalf("doctor --json = %d, %v", code, err)
	}
	var report doctorReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("doctor JSON decode: %v\n%s", err, out.String())
	}
	if report.Cider.Available || report.Cider.Error == "" {
		t.Fatalf("cider must be unavailable with error, got %+v", report.Cider)
	}
}

func TestSetupRepairsInvalidExistingCider(t *testing.T) {
	archive := makeTarGz(t, "cider", "repaired-binary")
	if runtime.GOOS == "windows" {
		archive = makeZip(t, "cider.exe", "repaired-binary")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(archive)
	}))
	defer server.Close()

	fake := newFakeRunner()
	runner := &sequenceVersionRunner{fake: fake, failFirst: true}
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "broken")
	a.spec.Assets[a.goarch] = ciderAsset{URL: server.URL + "/c", SHA256: sha256Hex(archive)}

	if code, err := a.Execute([]string{"setup"}); code != 0 || err != nil {
		t.Fatalf("setup repair = %d, %v\n%s", code, err, out.String())
	}
	if runner.versionCalls != 2 {
		t.Fatalf("expected existing binary check and post-download check, calls=%d", runner.versionCalls)
	}
	data, err := os.ReadFile(a.ciderPath())
	if err != nil || string(data) != "repaired-binary" {
		t.Fatalf("cider was not repaired: %q, %v", data, err)
	}
	if !strings.Contains(out.String(), "cider 已就绪") {
		t.Fatalf("setup repair output: %s", out.String())
	}
}

func TestRefreshCrossDeviceKeepsPerDeviceState(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "user@example.com")
	const otherUDID = "00008110-0018092122EA801E"
	stA := installState{
		Platform:     a.goos,
		SourceIPA:    "/tmp/a.ipa",
		SourceSHA256: strings.Repeat("a", 64),
		UDID:         testUDID,
		TeamID:       "TEAM_A",
		BundleID:     "com.example.a",
		InstalledAt:  fixedNow.Add(-48 * time.Hour),
		ExpiresAt:    fixedNow.Add(4 * 24 * time.Hour),
	}
	if err := a.saveState(stA); err != nil {
		t.Fatal(err)
	}
	if code, err := a.Execute([]string{"refresh", "--udid", otherUDID, "--bundle-id", "com.example.b"}); code != 0 || err != nil {
		t.Fatalf("refresh other device = %d, %v", code, err)
	}
	lastRun := runner.runs()[len(runner.runs())-1]
	want := []string{"refresh", "run", "--udid", otherUDID, "--bundle-id", "com.example.b"}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("refresh other args = %v, want %v", lastRun, want)
	}
	store, err := a.loadStateStore()
	if err != nil {
		t.Fatal(err)
	}
	b, ok := store.Devices[otherUDID]
	if !ok || b.UDID != otherUDID || b.BundleID != "com.example.b" {
		t.Fatalf("refreshed record mismatch: %+v", b)
	}
	if b.SourceIPA != "" || b.TeamID != "" || !b.InstalledAt.IsZero() {
		t.Fatalf("cross-device refresh must not reuse stale identity fields: %+v", b)
	}
	if !b.RefreshedAt.Equal(fixedNow) || !b.ExpiresAt.Equal(fixedNow.Add(freeProfileExpiry)) || store.ActiveUDID != otherUDID {
		t.Fatalf("refreshed record timestamps/active mismatch: %+v active=%q", b, store.ActiveUDID)
	}
	aRec, ok := store.Devices[testUDID]
	if !ok || aRec.BundleID != "com.example.a" || aRec.SourceIPA != "/tmp/a.ipa" || aRec.TeamID != "TEAM_A" || !aRec.ExpiresAt.Equal(stA.ExpiresAt) {
		t.Fatalf("other device record must stay unchanged: %+v", aRec)
	}

	out.Reset()
	if code, err := a.Execute([]string{"status", "--json", "--udid", testUDID}); code != 0 || err != nil {
		t.Fatalf("status --udid = %d, %v", code, err)
	}
	var report statusReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("status --udid decode: %v\n%s", err, out.String())
	}
	if !report.Recorded || report.UDID != testUDID || report.BundleID != "com.example.a" || report.SourceIPA != "/tmp/a.ipa" {
		t.Fatalf("status --udid mismatch: %+v", report)
	}

	if code, err := a.Execute([]string{"refresh", "--udid", testUDID}); code != 0 || err != nil {
		t.Fatalf("refresh original device = %d, %v", code, err)
	}
	lastRun = runner.runs()[len(runner.runs())-1]
	want = []string{"refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.a"}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("refresh original args = %v, want %v", lastRun, want)
	}
	store, err = a.loadStateStore()
	if err != nil {
		t.Fatal(err)
	}
	if store.Devices[testUDID].BundleID != "com.example.a" || store.Devices[otherUDID].BundleID != "com.example.b" || !store.Devices[otherUDID].ExpiresAt.Equal(b.ExpiresAt) {
		t.Fatalf("refreshing one device must preserve the other: %+v", store.Devices)
	}
	out.Reset()
	if code, err := a.Execute([]string{"status", "--json"}); code != 0 || err != nil {
		t.Fatalf("status active = %d, %v", code, err)
	}
	var active statusReport
	if err := json.Unmarshal(out.Bytes(), &active); err != nil {
		t.Fatalf("status active decode: %v\n%s", err, out.String())
	}
	if active.UDID != testUDID {
		t.Fatalf("status without --udid must return active device, got %+v", active)
	}
}

func TestLegacyStateFileLoadsAndMigratesOnSave(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "user@example.com")
	legacy := `{
  "platform": "darwin",
  "source_ipa": "/tmp/old.ipa",
  "udid": "` + testUDID + `",
  "bundle_id": "com.example.legacy",
  "installed_at": "2026-12-18T12:00:00Z",
  "expires_at": "2026-12-25T12:00:00Z"
}`
	if err := os.MkdirAll(a.dataRoot, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(a.statePath(), []byte(legacy), 0o600); err != nil {
		t.Fatal(err)
	}

	out.Reset()
	if code, err := a.Execute([]string{"status", "--json"}); code != 0 || err != nil {
		t.Fatalf("legacy status --json = %d, %v", code, err)
	}
	var report statusReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("legacy status decode: %v\n%s", err, out.String())
	}
	if !report.Recorded || report.UDID != testUDID || report.BundleID != "com.example.legacy" || report.SourceIPA != "/tmp/old.ipa" {
		t.Fatalf("legacy status mismatch: %+v", report)
	}

	if code, err := a.Execute([]string{"refresh"}); code != 0 || err != nil {
		t.Fatalf("legacy refresh = %d, %v", code, err)
	}
	lastRun := runner.runs()[len(runner.runs())-1]
	want := []string{"refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.legacy"}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("legacy refresh args = %v, want %v", lastRun, want)
	}
	data, err := os.ReadFile(a.statePath())
	if err != nil {
		t.Fatal(err)
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		t.Fatalf("migrated state decode: %v\n%s", err, data)
	}
	if _, ok := raw["devices"]; !ok {
		t.Fatalf("legacy state must migrate to per-device map:\n%s", data)
	}
	store, err := a.loadStateStore()
	if err != nil {
		t.Fatal(err)
	}
	st := store.Devices[testUDID]
	if st.BundleID != "com.example.legacy" || st.SourceIPA != "/tmp/old.ipa" || st.RefreshedAt.IsZero() || !st.ExpiresAt.Equal(fixedNow.Add(freeProfileExpiry)) {
		t.Fatalf("legacy state not preserved during migration: %+v", st)
	}
}

func TestDoctorJSONReportsDevicesAndLogin(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	runner.outputs[argsKey("--version")] = "cider 0.1.6\n"
	runner.outputs[argsKey("device", "list")] = fmt.Sprintf(
		"  My Mac local\n    mac\n\n  iPhone 13 zt [USB] iPhone 13 zt\n    %s\n", testUDID)
	runner.outputs[argsKey("account", "list")] = "  ● willonboy@163.com uswillonboy · TEAM\n"

	out.Reset()
	if code, err := a.Execute([]string{"doctor", "--json"}); code != 0 || err != nil {
		t.Fatalf("doctor --json = %d, %v", code, err)
	}
	var report doctorReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("doctor JSON decode: %v\n%s", err, out.String())
	}
	if report.SchemaVersion != 1 || report.CLIVersion != cliVersion || report.Platform == "" {
		t.Fatalf("doctor metadata = %+v", report)
	}
	if !report.Cider.Available || report.Cider.Version != "cider 0.1.6" {
		t.Fatalf("doctor cider = %+v", report.Cider)
	}
	if len(report.Devices) != 1 || report.Devices[0].UDID != testUDID || report.Devices[0].Name != "iPhone 13 zt" {
		t.Fatalf("doctor devices = %+v", report.Devices)
	}
	if !report.LoggedIn || len(report.AccountLines) == 0 {
		t.Fatalf("doctor login = %+v", report)
	}
	if report.AppleID != "willonboy@163.com" {
		t.Fatalf("doctor appleId = %q, want willonboy@163.com", report.AppleID)
	}
	if got := extractAppleID([]string{"Saved accounts", "No accounts found"}); got != "" {
		t.Fatalf("unexpected apple id: %q", got)
	}
	if got := extractAppleID([]string{"Saved accounts", "user@old.example", "● user@active.example"}); got != "user@active.example" {
		t.Fatalf("active apple id = %q, want user@active.example", got)
	}
}

func TestStatusJSONReportsExpiry(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	st := installState{
		Platform:    a.goos,
		SourceIPA:   "/tmp/app.ipa",
		UDID:        testUDID,
		BundleID:    "com.example.alt",
		InstalledAt: fixedNow.Add(-24 * time.Hour),
		ExpiresAt:   fixedNow.Add(6 * 24 * time.Hour),
	}
	if err := a.saveState(st); err != nil {
		t.Fatal(err)
	}

	out.Reset()
	if code, err := a.Execute([]string{"status", "--json"}); code != 0 || err != nil {
		t.Fatalf("status --json = %d, %v", code, err)
	}
	var report statusReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("status JSON decode: %v\n%s", err, out.String())
	}
	if !report.Recorded || report.UDID != testUDID || report.BundleID != "com.example.alt" {
		t.Fatalf("status identity = %+v", report)
	}
	if report.ExpiresAtUnix != st.ExpiresAt.Unix() || report.Expired {
		t.Fatalf("status expiry = %+v", report)
	}
	if report.RemainingSeconds <= 0 {
		t.Fatalf("status remaining = %+v", report)
	}
}

func TestRefreshAcceptsBundleOverride(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	fakeLoginOutputs(runner, testUDID, "user@example.com")
	st := installState{
		Platform:    a.goos,
		SourceIPA:   "/tmp/app.ipa",
		UDID:        testUDID,
		BundleID:    "com.example.alt",
		InstalledAt: fixedNow.Add(-24 * time.Hour),
		ExpiresAt:   fixedNow.Add(6 * 24 * time.Hour),
	}
	if err := a.saveState(st); err != nil {
		t.Fatal(err)
	}
	if code, err := a.Execute([]string{"refresh", "--bundle-id", "com.example.override"}); code != 0 || err != nil {
		t.Fatalf("refresh override = %d, %v", code, err)
	}
	lastRun := runner.runs()[len(runner.runs())-1]
	want := []string{"refresh", "run", "--udid", testUDID, "--bundle-id", "com.example.override"}
	if !reflect.DeepEqual(lastRun, want) {
		t.Fatalf("refresh override args = %v, want %v", lastRun, want)
	}
	updated, err := a.loadState()
	if err != nil {
		t.Fatal(err)
	}
	if updated.BundleID != "com.example.override" {
		t.Fatalf("refresh override must persist bundle id, got %+v", updated)
	}
}

type fakeDependencyManager struct {
	supported bool
	statuses  []dependencyStatus
	installed []string
	err       error
	progress  []string
}

func (f *fakeDependencyManager) Supported() bool { return f.supported }

func (f *fakeDependencyManager) Probe(*installer) []dependencyStatus {
	out := make([]dependencyStatus, len(f.statuses))
	copy(out, f.statuses)
	return out
}

func (f *fakeDependencyManager) Install(a *installer, id string, progress func(string)) error {
	f.installed = append(f.installed, id)
	if progress != nil {
		progress("installing " + id)
		f.progress = append(f.progress, "installing "+id)
	}
	if f.err != nil {
		return f.err
	}
	for i := range f.statuses {
		if f.statuses[i].ID == id {
			f.statuses[i].Ready = true
			f.statuses[i].Installed = true
			f.statuses[i].Status = depStatusOK
			f.statuses[i].Action = depActionNone
		}
	}
	return nil
}

func missingDependencyStatuses() []dependencyStatus {
	return []dependencyStatus{
		{
			ID:             depVCRuntime,
			Title:          "Microsoft Visual C++ 运行库",
			Status:         depStatusMissing,
			Action:         depActionInstall,
			CanAutoInstall: true,
			Detail:         "未检测到 VCRUNTIME140.dll",
		},
		{
			ID:             depAppleService,
			Title:          "Apple 设备驱动与服务",
			Status:         depStatusStopped,
			Installed:      true,
			Action:         depActionStart,
			CanAutoInstall: true,
			Detail:         "服务已安装但未运行",
		},
	}
}

func TestDepsJSONReportsWithoutInstalling(t *testing.T) {
	a, out, _ := newTestInstaller(t, newFakeRunner())
	deps := &fakeDependencyManager{supported: true, statuses: missingDependencyStatuses()}
	a.deps = deps
	if code, err := a.Execute([]string{"deps", "--json"}); code != 0 || err != nil {
		t.Fatalf("deps --json = %d, %v", code, err)
	}
	if len(deps.installed) != 0 {
		t.Fatalf("deps --json must not install: %v", deps.installed)
	}
	var report dependencyReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("deps JSON decode: %v\n%s", err, out.String())
	}
	if report.SchemaVersion != dependencySchema || !report.Supported || len(report.Dependencies) != 2 {
		t.Fatalf("deps report mismatch: %+v", report)
	}
	if report.Dependencies[0].ID != depVCRuntime || report.Dependencies[1].Action != depActionStart {
		t.Fatalf("deps statuses mismatch: %+v", report.Dependencies)
	}
	if code, err := a.Execute([]string{"deps", "--json", "--install", depVCRuntime, "--yes"}); code != exitUsage || err == nil {
		t.Fatalf("json+install should fail = %d, %v", code, err)
	}
}

func TestDepsInstallRequiresExplicitConfirmation(t *testing.T) {
	a, _, _ := newTestInstaller(t, newFakeRunner())
	deps := &fakeDependencyManager{supported: true, statuses: missingDependencyStatuses()}
	a.deps = deps
	a.stdinTTY = func() bool { return false }
	if code, err := a.Execute([]string{"deps", "--install", depVCRuntime}); code != exitUsage || err == nil || !strings.Contains(err.Error(), "--yes") {
		t.Fatalf("noninteractive without yes = %d, %v", code, err)
	}
	if len(deps.installed) != 0 {
		t.Fatalf("must not install without confirmation: %v", deps.installed)
	}

	a.stdinTTY = func() bool { return true }
	a.in = strings.NewReader("n\n")
	a.promptReader = nil
	if code, err := a.Execute([]string{"deps", "--install", depVCRuntime}); code != exitDependency || err == nil || !strings.Contains(err.Error(), "已取消") {
		t.Fatalf("declined install = %d, %v", code, err)
	}
	if len(deps.installed) != 0 {
		t.Fatalf("declined install must not run: %v", deps.installed)
	}

	a.in = strings.NewReader("y\n")
	a.promptReader = nil
	deps.progress = nil
	if code, err := a.Execute([]string{"deps", "--install", depVCRuntime}); code != 0 || err != nil {
		t.Fatalf("confirmed install = %d, %v", code, err)
	}
	if !reflect.DeepEqual(deps.installed, []string{depVCRuntime}) {
		t.Fatalf("installed = %v", deps.installed)
	}
	if !reflect.DeepEqual(deps.progress, []string{"installing " + depVCRuntime}) {
		t.Fatalf("progress = %v", deps.progress)
	}
}

func TestDepsInstallYesAndAlreadyReady(t *testing.T) {
	a, out, _ := newTestInstaller(t, newFakeRunner())
	deps := &fakeDependencyManager{supported: true, statuses: missingDependencyStatuses()}
	a.deps = deps
	a.stdinTTY = func() bool { return false }
	if code, err := a.Execute([]string{"deps", "--install", depAppleService, "--yes"}); code != 0 || err != nil {
		t.Fatalf("--yes install = %d, %v", code, err)
	}
	if !reflect.DeepEqual(deps.installed, []string{depAppleService}) {
		t.Fatalf("installed = %v", deps.installed)
	}
	out.Reset()
	deps.installed = nil
	if code, err := a.Execute([]string{"deps", "--install", depAppleService, "--yes"}); code != 0 || err != nil {
		t.Fatalf("already ready = %d, %v", code, err)
	}
	if len(deps.installed) != 0 || !strings.Contains(out.String(), "已就绪") {
		t.Fatalf("ready dep must not reinstall: %v, %s", deps.installed, out.String())
	}
	if code, err := a.Execute([]string{"deps", "--install", "unknown", "--yes"}); code != exitUsage || err == nil {
		t.Fatalf("unknown dep = %d, %v", code, err)
	}
	deps.err = errors.New("install failed")
	if code, err := a.Execute([]string{"deps", "--install", depVCRuntime, "--yes"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "install failed") {
		t.Fatalf("install error = %d, %v", code, err)
	}
}

func TestSetupAndDoctorDependenciesPromptOnlyWhenInteractive(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	deps := &fakeDependencyManager{supported: true, statuses: missingDependencyStatuses()}
	a.deps = deps
	a.stdinTTY = func() bool { return false }
	if code, err := a.Execute([]string{"setup"}); code != 0 || err != nil {
		t.Fatalf("noninteractive setup = %d, %v", code, err)
	}
	if len(deps.installed) != 0 || !strings.Contains(out.String(), "deps --install") {
		t.Fatalf("noninteractive setup must only hint: %v, %s", deps.installed, out.String())
	}

	a.stdinTTY = func() bool { return true }
	a.in = strings.NewReader("y\nn\n")
	a.promptReader = nil
	out.Reset()
	if code, err := a.Execute([]string{"setup"}); code != 0 || err != nil {
		t.Fatalf("interactive setup = %d, %v\n%s", code, err, out.String())
	}
	if !reflect.DeepEqual(deps.installed, []string{depVCRuntime}) {
		t.Fatalf("interactive setup installed = %v", deps.installed)
	}
	if !strings.Contains(out.String(), "已跳过") {
		t.Fatalf("declined dependency must be skipped: %s", out.String())
	}

	runner.outputs[argsKey("--version")] = "cider 0.1.6\n"
	runner.outputs[argsKey("device", "list")] = ""
	runner.outputs[argsKey("account", "list")] = "user@example.com\n"
	out.Reset()
	if code, err := a.Execute([]string{"doctor", "--json"}); code != 0 || err != nil {
		t.Fatalf("doctor --json = %d, %v", code, err)
	}
	var report doctorReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("doctor decode: %v\n%s", err, out.String())
	}
	if len(report.Dependencies) != 2 || !report.Dependencies[0].Ready || report.Dependencies[1].Status != depStatusStopped {
		t.Fatalf("doctor dependencies = %+v", report.Dependencies)
	}
	if len(deps.installed) != 1 {
		t.Fatalf("doctor --json must not prompt or install: %v", deps.installed)
	}
}

func TestSetupReportsDependencyFailure(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	installFakeCider(t, a, "bin")
	deps := &fakeDependencyManager{
		supported: true,
		statuses:  missingDependencyStatuses()[:1],
		err:       errors.New("user canceled UAC"),
	}
	a.deps = deps
	a.in = strings.NewReader("y\n")
	a.promptReader = nil
	if code, err := a.Execute([]string{"setup"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "user canceled UAC") {
		t.Fatalf("setup dependency failure = %d, %v", code, err)
	}
}

func TestSetupHandlesDependenciesBeforeEnsuringCider(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	// Point cider at a missing custom path so ensureCider would fail without
	// any network access if it ran before dependency handling.
	t.Setenv(ciderPathEnv, filepath.Join(t.TempDir(), "missing-cider"))
	deps := &fakeDependencyManager{
		supported: true,
		statuses:  missingDependencyStatuses()[:1],
		err:       errors.New("user canceled UAC"),
	}
	a.deps = deps
	a.in = strings.NewReader("y\n")
	a.promptReader = nil
	if code, err := a.Execute([]string{"setup"}); code != exitGeneral || err == nil || !strings.Contains(err.Error(), "user canceled UAC") {
		t.Fatalf("setup must surface dependency failure before cider lookup: %d, %v", code, err)
	}
	if len(runner.calls) != 0 {
		t.Fatalf("cider must not be invoked before dependency handling completes: %+v", runner.calls)
	}
}

func TestDetectWithDevicectlReportsInstalledNotInstalledAndLegacyBundle(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	a.goos = "darwin"
	devicectlKey := argsKey("devicectl", "--quiet", "device", "info", "apps",
		"--device", testUDID, "--json-output", "-")

	runner.outputs[devicectlKey] = `{"result":{"apps":[{"bundleIdentifier":"com.wiilong.minical"},{"bundleIdentifier":"com.zt.appclean.L9KQN2Q894"}]}}`
	state, method := a.detectDeviceInstall(testUDID, "com.sodaclean.app.a666f188ca346", "")
	if state != installStateInstalled || method != detectionMethodDevicectl {
		t.Fatalf("legacy bundle detection = %q, %q", state, method)
	}

	runner.outputs[devicectlKey] = `{"result":{"apps":[{"bundleIdentifier":"com.wiilong.minical"}]}}`
	state, method = a.detectDeviceInstall(testUDID, "com.sodaclean.app.a666f188ca346", "")
	if state != installStateNotInstalled || method != detectionMethodDevicectl {
		t.Fatalf("missing bundle detection = %q, %q", state, method)
	}

	delete(runner.outputs, devicectlKey)
	runner.outputErrs[devicectlKey] = errors.New("exit status 1")
	state, method = a.detectDeviceInstall(testUDID, "com.sodaclean.app.a666f188ca346", "")
	if state != installStateUnknown || method != "" {
		t.Fatalf("unknown detection = %q, %q", state, method)
	}
}

func TestDetectWithCiderProbeFallsBackAndFindsLegacyTeamBundle(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	a.goos = "windows"
	installFakeCider(t, a, "bin")
	runner.outputs[argsKey("account", "list")] = "Saved accounts\n● user@example.com uswillonboy · L9KQN2Q894\n"
	primary := "com.sodaclean.app.a666f188ca346"
	runner.outputErrs[argsKey("device", "pairing", "-u", testUDID, "--app", primary, "--path", "/")] =
		errors.New("exit status 1")
	runner.outputs[argsKey("device", "pairing", "-u", testUDID, "--app", primary, "--path", "/")] =
		"Error: Idevice error: unknown error `ApplicationLookupFailed` returned from device"
	legacy := "com.zt.appclean.L9KQN2Q894"
	runner.outputErrs[argsKey("device", "pairing", "-u", testUDID, "--app", legacy, "--path", "/")] =
		errors.New("exit status 1")
	runner.outputs[argsKey("device", "pairing", "-u", testUDID, "--app", legacy, "--path", "/")] =
		"Error: Idevice error: afc error: Object is a directory"

	state, method := a.detectDeviceInstall(testUDID, primary, "")
	if state != installStateInstalled || method != detectionMethodCider {
		t.Fatalf("cider legacy detection = %q, %q", state, method)
	}
	if got := parseAccountTeamID(runner.outputs[argsKey("account", "list")]); got != "L9KQN2Q894" {
		t.Fatalf("team id parse = %q", got)
	}

	calls := 0
	for _, call := range runner.calls {
		if len(call.args) > 1 && call.args[0] == "device" && call.args[1] == "pairing" {
			calls++
			for i := range call.args {
				if call.args[i] == "--path" && (i+1 >= len(call.args) || call.args[i+1] != "/") {
					t.Fatalf("cider probe must use read-only path /: %v", call.args)
				}
			}
		}
	}
	if calls != 2 {
		t.Fatalf("expected two cider probes, got %d: %+v", calls, runner.calls)
	}
}

func TestStatusJSONReportsDeviceInstallStateForStaleAndUnrecordedDevices(t *testing.T) {
	runner := newFakeRunner()
	a, out, _ := newTestInstaller(t, runner)
	a.goos = "darwin"
	devicectlKey := argsKey("devicectl", "--quiet", "device", "info", "apps",
		"--device", testUDID, "--json-output", "-")
	runner.outputs[devicectlKey] = `{"result":{"apps":[{"bundleIdentifier":"com.wiilong.minical"}]}}`

	st := installState{
		Platform:    "darwin",
		UDID:        testUDID,
		BundleID:    "com.sodaclean.app.a666f188ca346",
		InstalledAt: fixedNow.Add(-24 * time.Hour),
		ExpiresAt:   fixedNow.Add(6 * 24 * time.Hour),
	}
	if err := a.saveState(st); err != nil {
		t.Fatal(err)
	}
	if code, err := a.Execute([]string{"status", "--json"}); code != 0 || err != nil {
		t.Fatalf("status --json = %d, %v", code, err)
	}
	var report statusReport
	if err := json.Unmarshal(out.Bytes(), &report); err != nil {
		t.Fatalf("status decode: %v\n%s", err, out.String())
	}
	if !report.Recorded || report.InstallState != installStateNotInstalled || report.DetectionMethod != detectionMethodDevicectl {
		t.Fatalf("stale record detection mismatch: %+v", report)
	}

	const otherUDID = "00008110-0018092122EA801E"
	otherKey := argsKey("devicectl", "--quiet", "device", "info", "apps",
		"--device", otherUDID, "--json-output", "-")
	runner.outputs[otherKey] = `{"result":{"apps":[{"bundleIdentifier":"com.sodaclean.app.a666f188ca346"}]}}`
	out.Reset()
	if code, err := a.Execute([]string{"status", "--json", "--udid", otherUDID, "--bundle-id", "com.sodaclean.app.a666f188ca346"}); code != 0 || err != nil {
		t.Fatalf("unrecorded status --json = %d, %v", code, err)
	}
	var unrecorded statusReport
	if err := json.Unmarshal(out.Bytes(), &unrecorded); err != nil {
		t.Fatalf("unrecorded decode: %v\n%s", err, out.String())
	}
	if unrecorded.Recorded || unrecorded.UDID != otherUDID || unrecorded.InstallState != installStateInstalled || unrecorded.DetectionMethod != detectionMethodDevicectl {
		t.Fatalf("unrecorded detection mismatch: %+v", unrecorded)
	}
}
