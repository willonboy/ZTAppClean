// sodaclean-install is a cross-platform helper that signs and installs the
// unsigned SodaClean IPA with a free Apple ID via the pinned cider binary.
//
// Author: by zt

// macOS is the supported path. Windows support is experimental and isolated
// in platform_windows.go so Windows changes cannot affect the macOS build.
package main

import (
	"archive/tar"
	"archive/zip"
	"bufio"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	pathpkg "path"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"time"
)

const (
	cliVersion         = "1.0.0"
	defaultBundleID    = "com.zt.appclean"
	defaultIPAFile     = "SodaClean-unsigned.ipa"
	ipaURLEnv          = "SODACLEAN_INSTALL_IPA_URL"
	ciderPathEnv       = "SODACLEAN_CIDER_PATH"
	dataRootEnv        = "SODACLEAN_INSTALL_HOME"
	legacyIPAURLEnv    = "ZTAPPCLEAN_INSTALL_IPA_URL"
	legacyCiderPathEnv = "ZTAPPCLEAN_CIDER_PATH"
	legacyDataRootEnv  = "ZTAPPCLEAN_INSTALL_HOME"
	freeProfileExpiry  = 7 * 24 * time.Hour
)

const (
	exitOK         = 0
	exitGeneral    = 1
	exitUsage      = 2
	exitNeedsLogin = 10
	exitDevice     = 11
	exitDependency = 12
	exitDownload   = 13
)

type cliError struct {
	code int
	msg  string
}

func (e *cliError) Error() string { return e.msg }

func fail(code int, format string, args ...any) error {
	return &cliError{code: code, msg: fmt.Sprintf(format, args...)}
}

func exitCode(err error) int {
	if err == nil {
		return exitOK
	}
	var ce *cliError
	if errors.As(err, &ce) {
		return ce.code
	}
	return exitGeneral
}

type ciderAsset struct {
	URL    string
	SHA256 string
}

type platformSpec struct {
	GOOS            string
	DisplayName     string
	SupportLevel    string
	CiderBinaryName string
	ArchiveKind     string
	Assets          map[string]ciderAsset
	Notes           []string
	DriverHint      string
}

type commandRunner interface {
	Output(name string, args ...string) (string, error)
	Run(name string, args ...string) error
}

type execRunner struct{}

func (execRunner) Output(name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	out, err := cmd.Output()
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) && len(exitErr.Stderr) > 0 {
			return string(out) + string(exitErr.Stderr), err
		}
		return string(out), err
	}
	return string(out), nil
}

func (execRunner) Run(name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

type installer struct {
	out           io.Writer
	errOut        io.Writer
	in            io.Reader
	promptReader  *bufio.Reader
	runner        commandRunner
	deps          dependencyManager
	dataRoot      string
	goos          string
	goarch        string
	spec          platformSpec
	now           func() time.Time
	stdinTTY      func() bool
	releaseAPIURL string
}

func newInstaller() *installer {
	home, err := defaultDataRoot()
	if err != nil {
		home = filepath.Join(os.TempDir(), "sodaclean-install")
	}
	return &installer{
		out:      os.Stdout,
		errOut:   os.Stderr,
		in:       os.Stdin,
		runner:   execRunner{},
		deps:     platformDependencyManager(),
		dataRoot: home,
		goos:     runtime.GOOS,
		goarch:   runtime.GOARCH,
		spec:     defaultSpec(),
		now:      time.Now,
		stdinTTY: stdinIsTerminal,
	}
}

func envValue(primary, legacy string) string {
	if value := strings.TrimSpace(os.Getenv(primary)); value != "" {
		return value
	}
	return strings.TrimSpace(os.Getenv(legacy))
}

func defaultDataRoot() (string, error) {
	if custom := envValue(dataRootEnv, legacyDataRootEnv); custom != "" {
		return filepath.Clean(custom), nil
	}
	root, err := platformDataRoot()
	if err != nil {
		return "", err
	}
	return migrateLegacyDataRoot(root), nil
}

// migrateLegacyDataRoot moves an existing ztappclean-install data directory to
// the SodaClean path so downloaded cider binaries, install records and the
// user's existing local setup remain available after the rename.
func migrateLegacyDataRoot(root string) string {
	if _, err := os.Stat(root); err == nil {
		return root
	}
	legacy := filepath.Join(filepath.Dir(root), "ztappclean-install")
	if legacy == root {
		return root
	}
	info, err := os.Stat(legacy)
	if err != nil || !info.IsDir() {
		return root
	}
	if err := os.Rename(legacy, root); err == nil {
		return root
	}
	return legacy
}

func stdinIsTerminal() bool {
	fi, err := os.Stdin.Stat()
	if err != nil {
		return false
	}
	return fi.Mode()&os.ModeCharDevice != 0
}

func main() {
	app := newInstaller()
	code, err := app.Execute(os.Args[1:])
	if err != nil {
		fmt.Fprintln(os.Stderr, "错误: "+err.Error())
		if code == exitOK {
			code = exitCode(err)
		}
	}
	os.Exit(code)
}

func (a *installer) logf(format string, args ...any) {
	fmt.Fprintf(a.out, format+"\n", args...)
}

func (a *installer) warnf(format string, args ...any) {
	fmt.Fprintf(a.out, "[提示] "+format+"\n", args...)
}

func (a *installer) Execute(args []string) (int, error) {
	if len(args) == 0 {
		a.printUsage(a.errOut)
		return exitUsage, nil
	}
	cmd := args[0]
	rest := args[1:]
	var err error
	switch cmd {
	case "help", "-h", "--help":
		a.printUsage(a.out)
		return exitOK, nil
	case "version", "-V", "--version":
		a.logf("sodaclean-install %s (%s/%s, %s)", cliVersion, a.goos, a.goarch, a.spec.SupportLevel)
		return exitOK, nil
	case "doctor":
		err = a.cmdDoctor(rest)
	case "deps":
		err = a.cmdDeps(rest)
	case "setup":
		err = a.cmdSetup(rest)
	case "login":
		err = a.cmdLogin(rest)
	case "logout":
		err = a.cmdLogout(rest)
	case "team":
		err = a.cmdTeam(rest)
	case "trust":
		err = a.cmdTrust(rest)
	case "install":
		err = a.cmdInstall(rest)
	case "refresh":
		err = a.cmdRefresh(rest)
	case "status":
		err = a.cmdStatus(rest)
	default:
		return exitUsage, fail(exitUsage, "未知命令 %q，请运行 `sodaclean-install help` 查看用法", cmd)
	}
	if errors.Is(err, flag.ErrHelp) {
		a.printUsage(a.out)
		return exitOK, nil
	}
	return exitCode(err), err
}

func (a *installer) printUsage(w io.Writer) {
	fmt.Fprintf(w, `sodaclean-install %s

用途：使用用户自己的免费 Apple ID 为 SodaClean 未签名 IPA 签名并安装到 iPhone/iPad，
无需安装完整 Xcode。签名和安装由固定版本、经 SHA256 校验的 cider 完成。

用法：
  sodaclean-install doctor [--json]
  sodaclean-install deps [--json]
  sodaclean-install deps --install <vc-runtime|apple-devices|apple-service> [--yes]
  sodaclean-install setup [--force]
  sodaclean-install login [--apple-id <邮箱>]
  sodaclean-install logout
  sodaclean-install team --team-id <Team ID>
  sodaclean-install trust [--udid <UDID>]
  sodaclean-install install [--ipa <路径> | --ipa-url <地址>] [--sha256 <哈希>]
                             [--udid <UDID>] [--team-id <Team ID>]
                             [--bundle-id <Bundle ID>]
  sodaclean-install refresh [--udid <UDID>] [--bundle-id <Bundle ID>]
  sodaclean-install status [--json] [--udid <UDID>] [--bundle-id <Bundle ID>]
  sodaclean-install version

关键说明：
  - login 必须在可交互终端中由用户本人输入 Apple ID 密码与登录验证码；
    本工具不接收密码参数，也不会把密码发给 AI 或写入日志。
  - install 未指定 --ipa 或 --ipa-url 时，自动选择当前 GitHub 仓库最新正式
    Release 中的未签名 IPA，并校验 SHA256；也可用 --ipa/--ipa-url 手动覆盖。
  - 免费 Apple ID 的签名有效期为 7 天，请到期前运行 refresh 续签。
  - 首次使用需要在 iPhone 上信任电脑、开启开发者模式，并在
    “设置 > 通用 > VPN 与设备管理”中信任开发者证书。
  - 平台说明：%s（%s）
`, cliVersion, a.spec.DisplayName, a.spec.SupportLevel)
	for _, note := range a.spec.Notes {
		fmt.Fprintf(w, "  - %s\n", note)
	}
	fmt.Fprintf(w, `
退出码：
  0 成功；2 参数错误；10 需要用户在终端登录 Apple ID；11 设备问题；
  12 依赖缺失；13 下载或校验失败；1 其他错误。
`)
}

func parseFlags(name string, args []string, setup func(*flag.FlagSet)) (*flag.FlagSet, error) {
	fs := flag.NewFlagSet(name, flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	setup(fs)
	if err := fs.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return fs, err
		}
		return fs, fail(exitUsage, "%s 参数错误: %v", name, err)
	}
	if fs.NArg() > 0 {
		return fs, fail(exitUsage, "%s 不接受多余参数: %s", name, strings.Join(fs.Args(), " "))
	}
	return fs, nil
}

func (a *installer) ciderPath() string {
	if custom := envValue(ciderPathEnv, legacyCiderPathEnv); custom != "" {
		return filepath.Clean(custom)
	}
	return filepath.Join(a.dataRoot, "bin", a.spec.CiderBinaryName)
}

func (a *installer) requireCider() (string, error) {
	path := a.ciderPath()
	fi, err := os.Stat(path)
	if err != nil || fi.IsDir() {
		if envValue(ciderPathEnv, legacyCiderPathEnv) != "" {
			return "", fail(exitDependency, "%s 指向的 cider 不可用: %s", ciderPathEnv, path)
		}
		return "", fail(exitDependency, "cider 尚未安装，请先运行 `sodaclean-install setup`")
	}
	return path, nil
}

func (a *installer) assetForArch() (ciderAsset, error) {
	asset, ok := a.spec.Assets[a.goarch]
	if !ok || strings.TrimSpace(asset.URL) == "" {
		return ciderAsset{}, fail(exitDependency, "%s/%s 当前没有可用的 cider 预编译包", a.goos, a.goarch)
	}
	return asset, nil
}

func (a *installer) ensureCider(force bool) (string, error) {
	path := a.ciderPath()
	if custom := envValue(ciderPathEnv, legacyCiderPathEnv); custom != "" {
		if fi, err := os.Stat(path); err == nil && !fi.IsDir() {
			return path, nil
		}
		return "", fail(exitDependency, "%s 指向的 cider 不存在: %s", ciderPathEnv, path)
	}
	if !force {
		if fi, err := os.Stat(path); err == nil && !fi.IsDir() {
			return path, nil
		}
	}
	asset, err := a.assetForArch()
	if err != nil {
		return "", err
	}
	if !isValidSHA256(asset.SHA256) {
		return "", fail(exitDependency, "cider 资源缺少有效的 SHA256 校验值，已拒绝下载")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return "", fail(exitGeneral, "创建目录失败: %v", err)
	}
	tmpDir, err := os.MkdirTemp(a.dataRoot, "cider-dl-")
	if err != nil {
		return "", fail(exitGeneral, "创建临时目录失败: %v", err)
	}
	defer os.RemoveAll(tmpDir)

	archiveName := "cider-" + a.goos + "-" + a.goarch + archiveExt(a.spec.ArchiveKind)
	archivePath := filepath.Join(tmpDir, archiveName)
	a.logf("正在下载 cider（%s/%s）...", a.goos, a.goarch)
	if err := a.download(asset.URL, asset.SHA256, archivePath, false); err != nil {
		return "", err
	}
	extracted := filepath.Join(tmpDir, a.spec.CiderBinaryName+".new")
	switch a.spec.ArchiveKind {
	case "tar.gz":
		err = extractFileFromTarGz(archivePath, a.spec.CiderBinaryName, extracted)
	case "zip":
		err = extractFileFromZip(archivePath, a.spec.CiderBinaryName, extracted)
	default:
		err = fmt.Errorf("不支持的压缩格式: %s", a.spec.ArchiveKind)
	}
	if err != nil {
		return "", fail(exitDownload, "解压 cider 失败: %v", err)
	}
	if err := os.Chmod(extracted, 0o755); err != nil {
		return "", fail(exitGeneral, "设置 cider 可执行权限失败: %v", err)
	}
	if err := replaceFile(extracted, path); err != nil {
		return "", fail(exitGeneral, "写入 cider 失败: %v", err)
	}
	version, err := a.runner.Output(path, "--version")
	if err != nil {
		return "", fail(exitDependency, "cider 无法运行: %v\n%s", err, strings.TrimSpace(version))
	}
	a.logf("[OK] cider 已就绪: %s (%s)", path, strings.TrimSpace(version))
	return path, nil
}

func archiveExt(kind string) string {
	if kind == "zip" {
		return ".zip"
	}
	return ".tar.gz"
}

func (a *installer) download(rawURL, expectedSHA, dest string, allowReuse bool) error {
	expected := normalizeSHA(expectedSHA)
	if allowReuse && expected != "" {
		if sum, err := fileSHA256(dest); err == nil && sum == expected {
			return nil
		}
	}
	parsed, err := url.Parse(rawURL)
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return fail(exitDownload, "无效的下载地址: %s", rawURL)
	}
	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return fail(exitDownload, "创建下载请求失败: %v", err)
	}
	req.Header.Set("User-Agent", "sodaclean-install/"+cliVersion)
	client := &http.Client{Timeout: 15 * time.Minute}
	resp, err := client.Do(req)
	if err != nil {
		return fail(exitDownload, "下载失败: %v（地址: %s）", err, rawURL)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fail(exitDownload, "下载失败: HTTP %d（地址: %s）", resp.StatusCode, rawURL)
	}
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return fail(exitGeneral, "创建下载目录失败: %v", err)
	}
	tmp := dest + ".part"
	_ = os.Remove(tmp)
	f, err := os.Create(tmp)
	if err != nil {
		return fail(exitGeneral, "创建下载文件失败: %v", err)
	}
	h := sha256.New()
	_, copyErr := io.Copy(io.MultiWriter(f, h), resp.Body)
	closeErr := f.Close()
	if copyErr != nil || closeErr != nil {
		_ = os.Remove(tmp)
		if copyErr != nil {
			return fail(exitDownload, "下载中断: %v", copyErr)
		}
		return fail(exitGeneral, "写入下载文件失败: %v", closeErr)
	}
	sum := hex.EncodeToString(h.Sum(nil))
	if expected != "" && sum != expected {
		_ = os.Remove(tmp)
		return fail(exitDownload, "SHA256 校验失败：期望 %s，实际 %s", expected, sum)
	}
	if err := replaceFile(tmp, dest); err != nil {
		_ = os.Remove(tmp)
		return fail(exitGeneral, "保存下载文件失败: %v", err)
	}
	return nil
}

func replaceFile(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	_ = os.Remove(dst)
	return os.Rename(src, dst)
}

func normalizeSHA(s string) string {
	s = strings.TrimSpace(strings.ToLower(s))
	s = strings.TrimPrefix(s, "sha256:")
	return strings.TrimSpace(s)
}

func isValidSHA256(s string) bool {
	s = normalizeSHA(s)
	if len(s) != 64 {
		return false
	}
	_, err := hex.DecodeString(s)
	return err == nil
}

func fileSHA256(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func extractFileFromTarGz(archivePath, targetName, destPath string) error {
	f, err := os.Open(archivePath)
	if err != nil {
		return err
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		return err
	}
	defer gz.Close()
	tr := tar.NewReader(gz)
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return err
		}
		if hdr.Typeflag != tar.TypeReg || filepath.Base(hdr.Name) != targetName {
			continue
		}
		out, err := os.OpenFile(destPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
		if err != nil {
			return err
		}
		_, copyErr := io.Copy(out, tr)
		closeErr := out.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeErr != nil {
			return closeErr
		}
		return nil
	}
	return fmt.Errorf("压缩包内未找到 %s", targetName)
}

func extractFileFromZip(archivePath, targetName, destPath string) error {
	zr, err := zip.OpenReader(archivePath)
	if err != nil {
		return err
	}
	defer zr.Close()
	for _, zf := range zr.File {
		if zf.FileInfo().IsDir() || filepath.Base(zf.Name) != targetName {
			continue
		}
		rc, err := zf.Open()
		if err != nil {
			return err
		}
		out, err := os.OpenFile(destPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o755)
		if err != nil {
			rc.Close()
			return err
		}
		_, copyErr := io.Copy(out, rc)
		closeOutErr := out.Close()
		closeRCErr := rc.Close()
		if copyErr != nil {
			return copyErr
		}
		if closeOutErr != nil {
			return closeOutErr
		}
		if closeRCErr != nil {
			return closeRCErr
		}
		return nil
	}
	return fmt.Errorf("压缩包内未找到 %s", targetName)
}

var udidPattern = regexp.MustCompile(`^(?:[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f]{40})$`)
var appleIDPattern = regexp.MustCompile(`[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}`)

func parseDeviceUDIDs(output string) []string {
	seen := make(map[string]bool)
	var udids []string
	for _, line := range strings.Split(output, "\n") {
		line = strings.TrimSpace(line)
		if !udidPattern.MatchString(line) {
			continue
		}
		key := strings.ToLower(line)
		if seen[key] {
			continue
		}
		seen[key] = true
		udids = append(udids, line)
	}
	return udids
}

type doctorCider struct {
	Available bool   `json:"available"`
	Path      string `json:"path,omitempty"`
	Version   string `json:"version,omitempty"`
	Error     string `json:"error,omitempty"`
}

type doctorDevice struct {
	UDID string `json:"udid"`
	Name string `json:"name,omitempty"`
}

type doctorReport struct {
	SchemaVersion int                `json:"schemaVersion"`
	CLIVersion    string             `json:"cliVersion"`
	Platform      string             `json:"platform"`
	SupportLevel  string             `json:"supportLevel"`
	DataRoot      string             `json:"dataRoot"`
	Interactive   bool               `json:"interactive"`
	Cider         doctorCider        `json:"cider"`
	Devices       []doctorDevice     `json:"devices"`
	DeviceError   string             `json:"deviceError,omitempty"`
	LoggedIn      bool               `json:"loggedIn"`
	AppleID       string             `json:"appleId,omitempty"`
	AccountLines  []string           `json:"accountLines,omitempty"`
	AccountError  string             `json:"accountError,omitempty"`
	DriverHint    string             `json:"driverHint,omitempty"`
	Notes         []string           `json:"notes,omitempty"`
	Dependencies  []dependencyStatus `json:"dependencies,omitempty"`
}

const (
	depStatusOK      = "ok"
	depStatusMissing = "missing"
	depStatusStopped = "stopped"
	depStatusUnknown = "unknown"
	depActionInstall = "install"
	depActionStart   = "start-service"
	depActionNone    = "none"
	depVCRuntime     = "vc-runtime"
	depAppleDevices  = "apple-devices"
	depAppleService  = "apple-service"
	dependencySchema = 1
)

type dependencyStatus struct {
	ID             string `json:"id"`
	Title          string `json:"title"`
	Installed      bool   `json:"installed"`
	Ready          bool   `json:"ready"`
	Status         string `json:"status"`
	Detail         string `json:"detail,omitempty"`
	Action         string `json:"action,omitempty"`
	CanAutoInstall bool   `json:"canAutoInstall"`
	Hint           string `json:"hint,omitempty"`
}

type dependencyReport struct {
	SchemaVersion int                `json:"schemaVersion"`
	Supported     bool               `json:"supported"`
	Dependencies  []dependencyStatus `json:"dependencies"`
}

type dependencyManager interface {
	Supported() bool
	Probe(a *installer) []dependencyStatus
	Install(a *installer, id string, progress func(string)) error
}

// silentDependencyManager is used by tests and non-Windows builds where no
// system dependency management is required.
type silentDependencyManager struct{}

func (silentDependencyManager) Supported() bool { return false }
func (silentDependencyManager) Probe(*installer) []dependencyStatus {
	return nil
}
func (silentDependencyManager) Install(*installer, string, func(string)) error {
	return fail(exitDependency, "当前平台不需要自动安装系统依赖")
}

func parseDeviceInfos(output string) []doctorDevice {
	devices := make([]doctorDevice, 0)
	indexByUDID := make(map[string]int)
	pendingName := ""
	for _, line := range strings.Split(output, "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if marker := strings.Index(line, "[USB]"); marker >= 0 {
			pendingName = strings.TrimSpace(line[:marker])
			continue
		}
		if marker := strings.Index(line, "[Wi-Fi]"); marker >= 0 {
			pendingName = strings.TrimSpace(line[:marker])
			continue
		}
		if !udidPattern.MatchString(line) {
			continue
		}
		key := strings.ToLower(line)
		if index, ok := indexByUDID[key]; ok {
			if devices[index].Name == "" && pendingName != "" {
				devices[index].Name = pendingName
			}
			pendingName = ""
			continue
		}
		indexByUDID[key] = len(devices)
		devices = append(devices, doctorDevice{UDID: line, Name: pendingName})
		pendingName = ""
	}
	return devices
}

type statusReport struct {
	SchemaVersion    int    `json:"schemaVersion"`
	Recorded         bool   `json:"recorded"`
	UDID             string `json:"udid,omitempty"`
	BundleID         string `json:"bundleId,omitempty"`
	TeamID           string `json:"teamId,omitempty"`
	SourceIPA        string `json:"sourceIpa,omitempty"`
	SourceURL        string `json:"sourceUrl,omitempty"`
	SourceSHA256     string `json:"sourceSha256,omitempty"`
	InstalledAtUnix  int64  `json:"installedAtUnix,omitempty"`
	ExpiresAtUnix    int64  `json:"expiresAtUnix,omitempty"`
	RefreshedAtUnix  int64  `json:"refreshedAtUnix,omitempty"`
	RemainingSeconds int64  `json:"remainingSeconds"`
	Expired          bool   `json:"expired"`
	CiderVersion     string `json:"ciderVersion,omitempty"`
	InstallState     string `json:"installState,omitempty"`
	DetectionMethod  string `json:"detectionMethod,omitempty"`
}

func loginArgs(email string) []string {
	args := []string{"account", "login"}
	if strings.TrimSpace(email) != "" {
		args = append(args, "-u", strings.TrimSpace(email))
	}
	return args
}

func trustArgs(udid string) []string {
	return []string{"device", "trust", "-u", udid}
}

func signArgs(ipaPath, udid, bundleID string) []string {
	args := []string{"sign", ipaPath, "--apple-id", "--install", "--refresh", "-u", udid}
	if bundleID != "" && bundleID != defaultBundleID {
		args = append(args, "--custom-identifier", bundleID)
	}
	return args
}

func refreshArgs(udid, bundleID string) []string {
	args := []string{"refresh", "run", "--udid", udid}
	if bundleID != "" {
		args = append(args, "--bundle-id", bundleID)
	}
	return args
}

func (a *installer) connectedDevices() ([]string, string, error) {
	cider, err := a.requireCider()
	if err != nil {
		return nil, "", err
	}
	out, runErr := a.runner.Output(cider, "device", "list")
	if runErr != nil {
		hint := "无法枚举已连接设备，请确认数据线、解锁和“信任”提示"
		if a.spec.DriverHint != "" {
			hint += "；" + a.spec.DriverHint
		}
		return nil, out, fail(exitDevice, "%s: %v\n%s", hint, runErr, strings.TrimSpace(out))
	}
	return parseDeviceUDIDs(out), out, nil
}

func (a *installer) resolveUDID(requested string) (string, error) {
	requested = strings.TrimSpace(requested)
	if requested != "" {
		return requested, nil
	}
	devices, out, err := a.connectedDevices()
	if err != nil {
		return "", err
	}
	switch len(devices) {
	case 0:
		msg := "未发现通过 USB 连接的 iPhone/iPad。请用数据线连接设备、解锁并点“信任”后重试。"
		if a.spec.DriverHint != "" {
			msg += "\n" + a.spec.DriverHint
		}
		if strings.TrimSpace(out) != "" {
			msg += "\n" + strings.TrimSpace(out)
		}
		return "", fail(exitDevice, "%s", msg)
	case 1:
		return devices[0], nil
	default:
		return "", fail(exitDevice, "发现多台设备，请用 --udid 指定：%s", strings.Join(devices, ", "))
	}
}

func (a *installer) ensureLoggedIn(cider string) error {
	out, err := a.runner.Output(cider, "account", "list")
	if err != nil {
		return fail(exitGeneral, "读取 Apple ID 登录状态失败: %v\n%s", err, strings.TrimSpace(out))
	}
	if strings.Contains(out, "No accounts found") || strings.Contains(out, "Use 'cider account login'") {
		return fail(exitNeedsLogin, "尚未登录 Apple ID。请让用户在可交互终端运行：sodaclean-install login --apple-id <邮箱>")
	}
	return nil
}

func (a *installer) cmdSetup(args []string) error {
	fs, err := parseFlags("setup", args, func(fs *flag.FlagSet) {
		fs.Bool("force", false, "force re-download of cider")
	})
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			a.printUsage(a.out)
			return nil
		}
		return err
	}
	force := fs.Lookup("force").Value.String() == "true"
	if !force && envValue(ciderPathEnv, legacyCiderPathEnv) == "" {
		path := a.ciderPath()
		if fi, err := os.Stat(path); err == nil && !fi.IsDir() {
			if _, verr := a.runner.Output(path, "--version"); verr != nil {
				force = true
			}
		}
	}
	if a.spec.SupportLevel == "experimental" {
		a.warnf("当前平台支持为实验性，详见使用说明。")
	}
	for _, note := range a.spec.Notes {
		a.logf("说明: %s", note)
	}
	if a.spec.DriverHint != "" {
		a.logf("设备驱动: %s", a.spec.DriverHint)
	}
	// Handle dependencies before running cider so a fresh Windows machine
	// missing the VC++ runtime can install it and then validate cider on the
	// same setup run instead of failing during the download step.
	if err := a.handleDependencies(true); err != nil {
		return err
	}
	if _, err := a.ensureCider(force); err != nil {
		return err
	}
	a.logf("下一步：sodaclean-install doctor")
	return nil
}

func (a *installer) dependencySnapshot() []dependencyStatus {
	if a.deps == nil || !a.deps.Supported() {
		return nil
	}
	statuses := a.deps.Probe(a)
	if statuses == nil {
		return []dependencyStatus{}
	}
	return statuses
}

func (a *installer) dependencyReport() dependencyReport {
	statuses := a.dependencySnapshot()
	return dependencyReport{
		SchemaVersion: dependencySchema,
		Supported:     a.deps != nil && a.deps.Supported(),
		Dependencies:  statuses,
	}
}

// handleDependencies reports missing system dependencies and, only in an
// interactive terminal, asks for explicit confirmation before each install.
func (a *installer) handleDependencies(prompt bool) error {
	if a.deps == nil || !a.deps.Supported() {
		return nil
	}
	statuses := a.dependencySnapshot()
	for _, status := range statuses {
		if status.Ready || status.Action == "" || status.Action == depActionNone {
			continue
		}
		a.logf("[提示] %s: %s", status.Title, status.Detail)
		if status.Status == depStatusUnknown {
			continue
		}
		if !prompt || !a.stdinTTY() {
			a.logf("  如需自动处理，请运行：sodaclean-install deps --install %s --yes", status.ID)
			continue
		}
		message := fmt.Sprintf("检测到 %s。%s\n是否允许%s？[y/N] ", status.Title, status.Detail, dependencyActionDescription(status))
		if !a.confirm(message) {
			a.logf("  已跳过 %s。", status.Title)
			continue
		}
		progress := func(line string) {
			if strings.TrimSpace(line) != "" {
				a.logf("%s", line)
			}
		}
		if err := a.deps.Install(a, status.ID, progress); err != nil {
			return err
		}
		a.logf("[OK] %s 处理完成。", status.Title)
	}
	return nil
}

func dependencyActionDescription(status dependencyStatus) string {
	switch status.Action {
	case depActionStart:
		return "请求管理员授权并启动该服务"
	case depActionInstall:
		if status.ID == depVCRuntime {
			return "从 Microsoft 官方地址下载并安装（需要管理员授权）"
		}
		return "安装该组件（可能打开 Microsoft Store 或请求管理员授权）"
	default:
		return "执行该操作"
	}
}

func (a *installer) confirm(prompt string) bool {
	if a.in == nil {
		return false
	}
	fmt.Fprint(a.out, prompt)
	if a.promptReader == nil {
		a.promptReader = bufio.NewReader(a.in)
	}
	line, err := a.promptReader.ReadString('\n')
	if err != nil && strings.TrimSpace(line) == "" {
		return false
	}
	answer := strings.ToLower(strings.TrimSpace(line))
	return answer == "y" || answer == "yes"
}

func (a *installer) cmdDeps(args []string) error {
	fs, err := parseFlags("deps", args, func(fs *flag.FlagSet) {
		fs.Bool("json", false, "output JSON")
		fs.String("install", "", "dependency id to install or start")
		fs.Bool("yes", false, "confirm installation without an interactive prompt")
	})
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			a.printUsage(a.out)
			return nil
		}
		return err
	}
	jsonOutput := fs.Lookup("json").Value.String() == "true"
	installID := strings.TrimSpace(fs.Lookup("install").Value.String())
	yes := fs.Lookup("yes").Value.String() == "true"
	if jsonOutput && installID != "" {
		return fail(exitUsage, "deps --json 不能与 --install 同时使用")
	}
	if jsonOutput {
		report := a.dependencyReport()
		data, marshalErr := json.MarshalIndent(report, "", "  ")
		if marshalErr != nil {
			return fail(exitGeneral, "生成 JSON 失败: %v", marshalErr)
		}
		fmt.Fprintln(a.out, string(data))
		return nil
	}
	if installID == "" {
		report := a.dependencyReport()
		if !report.Supported {
			a.logf("当前平台不需要自动安装系统依赖。")
			return nil
		}
		for _, status := range report.Dependencies {
			if status.Ready {
				a.logf("[OK] %s", status.Title)
			} else {
				a.logf("[缺失] %s: %s", status.Title, status.Detail)
				if status.Hint != "" {
					a.logf("  %s", status.Hint)
				}
			}
		}
		return nil
	}
	if a.deps == nil || !a.deps.Supported() {
		return fail(exitDependency, "当前平台不支持自动安装系统依赖")
	}
	var target *dependencyStatus
	for _, status := range a.dependencySnapshot() {
		if status.ID == installID {
			s := status
			target = &s
			break
		}
	}
	if target == nil {
		return fail(exitUsage, "未知的依赖项 %q，可用：%s、%s、%s", installID, depVCRuntime, depAppleDevices, depAppleService)
	}
	if target.Ready {
		a.logf("[OK] %s 已就绪。", target.Title)
		return nil
	}
	if !yes {
		if !a.stdinTTY() {
			return fail(exitUsage, "非交互环境下安装依赖必须显式使用 --yes")
		}
		if !a.confirm(fmt.Sprintf("检测到 %s。%s\n是否允许%s？[y/N] ", target.Title, target.Detail, dependencyActionDescription(*target))) {
			return fail(exitDependency, "已取消安装 %s", target.Title)
		}
	}
	progress := func(line string) {
		if strings.TrimSpace(line) != "" {
			a.logf("%s", line)
		}
	}
	if err := a.deps.Install(a, installID, progress); err != nil {
		return err
	}
	a.logf("[OK] %s 处理完成。", target.Title)
	return nil
}

func (a *installer) buildDoctorReport() doctorReport {
	report := doctorReport{
		SchemaVersion: 1,
		CLIVersion:    cliVersion,
		Platform:      a.goos + "/" + a.goarch,
		SupportLevel:  a.spec.SupportLevel,
		DataRoot:      a.dataRoot,
		Interactive:   a.stdinTTY(),
		Cider:         doctorCider{Path: a.ciderPath()},
		Devices:       []doctorDevice{},
		DriverHint:    a.spec.DriverHint,
		Notes:         a.spec.Notes,
		Dependencies:  a.dependencySnapshot(),
	}
	fi, err := os.Stat(report.Cider.Path)
	if err != nil || fi.IsDir() {
		report.Cider.Error = "cider 尚未安装，请先运行 sodaclean-install setup"
		return report
	}
	version, verr := a.runner.Output(report.Cider.Path, "--version")
	if verr != nil {
		report.Cider.Error = verr.Error()
	} else {
		report.Cider.Available = true
		report.Cider.Version = strings.TrimSpace(version)
	}
	deviceOut, derr := a.runner.Output(report.Cider.Path, "device", "list")
	if derr != nil {
		message := strings.TrimSpace(deviceOut)
		if message == "" {
			message = derr.Error()
		}
		report.DeviceError = message
	} else {
		report.Devices = parseDeviceInfos(deviceOut)
	}
	accountOut, aerr := a.runner.Output(report.Cider.Path, "account", "list")
	if aerr != nil {
		report.AccountError = aerr.Error()
	} else {
		report.AccountLines = nonEmptyLines(accountOut)
		report.LoggedIn = !strings.Contains(accountOut, "No accounts found") &&
			!strings.Contains(accountOut, "Use 'cider account login'")
	}
	if report.LoggedIn {
		report.AppleID = extractAppleID(report.AccountLines)
		if len(report.AccountLines) == 0 {
			report.AccountLines = []string{"Apple ID 已登录"}
		}
	}
	return report
}

func extractAppleID(lines []string) string {
	for _, line := range lines {
		if !strings.Contains(line, "●") {
			continue
		}
		if match := appleIDPattern.FindString(line); match != "" {
			return match
		}
	}
	for _, line := range lines {
		if match := appleIDPattern.FindString(line); match != "" {
			return match
		}
	}
	return ""
}

func nonEmptyLines(output string) []string {
	var lines []string
	for _, line := range strings.Split(output, "\n") {
		line = strings.TrimSpace(line)
		if line != "" {
			lines = append(lines, line)
		}
	}
	return lines
}

func (a *installer) cmdDoctor(args []string) error {
	fs, err := parseFlags("doctor", args, func(fs *flag.FlagSet) {
		fs.Bool("json", false, "output JSON")
	})
	if err != nil {
		if errors.Is(err, flag.ErrHelp) {
			a.printUsage(a.out)
			return nil
		}
		return err
	}
	if fs.Lookup("json").Value.String() == "true" {
		data, marshalErr := json.MarshalIndent(a.buildDoctorReport(), "", "  ")
		if marshalErr != nil {
			return fail(exitGeneral, "生成 JSON 失败: %v", marshalErr)
		}
		fmt.Fprintln(a.out, string(data))
		return nil
	}
	a.logf("sodaclean-install doctor %s", cliVersion)
	a.logf("平台: %s/%s，支持级别: %s", a.goos, a.goarch, a.spec.SupportLevel)
	for _, note := range a.spec.Notes {
		a.logf("[说明] %s", note)
	}
	cider, err := a.requireCider()
	if err != nil {
		a.logf("[缺失] cider: 未安装。请运行 `sodaclean-install setup` 自动下载固定版本并校验 SHA256。")
		_ = a.handleDependencies(true)
		return nil
	}
	version, verr := a.runner.Output(cider, "--version")
	if verr != nil {
		a.logf("[异常] cider 无法运行: %s (%v)", cider, verr)
	} else {
		a.logf("[OK] cider: %s (%s)", cider, strings.TrimSpace(version))
	}

	out, derr := a.runner.Output(cider, "device", "list")
	if derr != nil {
		a.logf("[异常] 设备枚举失败: %v", derr)
		if a.spec.DriverHint != "" {
			a.logf("[驱动] %s", a.spec.DriverHint)
		}
		if strings.TrimSpace(out) != "" {
			a.logf("%s", strings.TrimSpace(out))
		}
	} else {
		devices := parseDeviceUDIDs(out)
		if len(devices) == 0 {
			a.logf("[提示] 未发现通过 USB 连接的 iPhone/iPad。")
			if a.spec.DriverHint != "" {
				a.logf("[驱动] %s", a.spec.DriverHint)
			}
		} else {
			a.logf("[OK] 发现设备: %s", strings.Join(devices, ", "))
		}
	}

	acctOut, aerr := a.runner.Output(cider, "account", "list")
	if aerr != nil {
		a.logf("[异常] 读取 Apple ID 状态失败: %v", aerr)
	} else if strings.Contains(acctOut, "No accounts found") || strings.Contains(acctOut, "Use 'cider account login'") {
		a.logf("[提示] Apple ID: 未登录。请由用户在可交互终端运行 `sodaclean-install login --apple-id <邮箱>`。")
	} else {
		lines := strings.TrimSpace(acctOut)
		if lines != "" {
			for _, line := range strings.Split(lines, "\n") {
				a.logf("[账号] %s", strings.TrimSpace(line))
			}
		} else {
			a.logf("[OK] Apple ID: 已登录")
		}
	}
	for _, status := range a.dependencySnapshot() {
		if status.Ready {
			a.logf("[OK] %s", status.Title)
		} else {
			a.logf("[提示] %s: %s", status.Title, status.Detail)
			if status.Hint != "" {
				a.logf("  %s", status.Hint)
			}
		}
	}
	if err := a.handleDependencies(true); err != nil {
		a.logf("[提示] 依赖处理失败: %v", err)
	}
	if !a.stdinTTY() {
		a.logf("[提示] 当前不是交互终端；login 需要用户在本地终端完成。")
	}
	return nil
}

func (a *installer) cmdLogin(args []string) error {
	fs, err := parseFlags("login", args, func(fs *flag.FlagSet) {
		fs.String("apple-id", "", "Apple ID email")
	})
	if err != nil {
		return err
	}
	email := fs.Lookup("apple-id").Value.String()
	if !a.stdinTTY() {
		return fail(exitNeedsLogin, "login 必须在可交互终端中由用户本人执行（密码和登录验证码只能由用户直接输入）：\n  sodaclean-install login --apple-id <邮箱>")
	}
	if err := a.handleDependencies(true); err != nil {
		return err
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	a.logf("将调用 cider account login；输入 Apple ID 密码与登录验证码时不会显示密码，本工具不会保存密码。")
	if err := a.runner.Run(cider, loginArgs(email)...); err != nil {
		return fail(exitNeedsLogin, "Apple ID 登录失败: %v", err)
	}
	a.logf("[OK] 登录流程完成。下一步：sodaclean-install doctor")
	return nil
}

func (a *installer) cmdLogout(args []string) error {
	_, err := parseFlags("logout", args, func(fs *flag.FlagSet) {})
	if err != nil {
		return err
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	a.logf("正在退出当前 Apple ID 登录...")
	if err := a.runner.Run(cider, "account", "logout"); err != nil {
		return fail(exitGeneral, "退出 Apple ID 登录失败: %v", err)
	}
	a.logf("[OK] 已退出 Apple ID 登录。")
	return nil
}

func (a *installer) cmdTeam(args []string) error {
	fs, err := parseFlags("team", args, func(fs *flag.FlagSet) {
		fs.String("team-id", "", "Apple Developer Team ID")
	})
	if err != nil {
		return err
	}
	teamID := strings.TrimSpace(fs.Lookup("team-id").Value.String())
	if teamID == "" {
		return fail(exitUsage, "team 需要 --team-id <Team ID>")
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	if err := a.runner.Run(cider, "account", "team", "-t", teamID); err != nil {
		return fail(exitGeneral, "选择 Team 失败: %v", err)
	}
	a.logf("[OK] 已选择 Team: %s", teamID)
	return nil
}

func (a *installer) cmdTrust(args []string) error {
	fs, err := parseFlags("trust", args, func(fs *flag.FlagSet) {
		fs.String("udid", "", "device UDID")
	})
	if err != nil {
		return err
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	udid, err := a.resolveUDID(fs.Lookup("udid").Value.String())
	if err != nil {
		return err
	}
	a.logf("正在配对设备 %s；如手机弹出“信任此电脑”，请点“信任”并输入锁屏密码。", udid)
	if err := a.runner.Run(cider, trustArgs(udid)...); err != nil {
		return fail(exitDevice, "设备信任失败: %v。%s", err, a.deviceFailureHint())
	}
	a.logf("[OK] 设备已信任: %s", udid)
	return nil
}

func (a *installer) deviceFailureHint() string {
	hint := "请确认设备已解锁、数据线支持数据传输，且手机已点“信任”。"
	if a.spec.DriverHint != "" {
		hint += a.spec.DriverHint
	}
	return hint
}

func (a *installer) resolveIPA(ipaPath, ipaURL, sha string) (path string, sourceURL string, sha256Hex string, err error) {
	ipaPath = strings.TrimSpace(ipaPath)
	ipaURL = strings.TrimSpace(ipaURL)
	if ipaPath != "" && ipaURL != "" {
		return "", "", "", fail(exitUsage, "不能同时指定 --ipa 和 --ipa-url")
	}
	if ipaPath == "" && ipaURL == "" {
		ipaURL = envValue(ipaURLEnv, legacyIPAURLEnv)
	}
	if ipaPath == "" && ipaURL == "" {
		path, sourceURL, sha256Hex, err := a.resolveLatestReleaseIPA()
		if err != nil {
			return "", "", "", err
		}
		if expected := normalizeSHA(sha); expected != "" && expected != sha256Hex {
			return "", "", "", fail(exitDownload, "最新 Release 安装包 SHA256 与 --sha256 不匹配：期望 %s，实际 %s", expected, sha256Hex)
		}
		return path, sourceURL, sha256Hex, nil
	}
	if ipaPath != "" {
		abs, err := filepath.Abs(ipaPath)
		if err != nil {
			return "", "", "", fail(exitGeneral, "解析 IPA 路径失败: %v", err)
		}
		fi, err := os.Stat(abs)
		if err != nil || fi.IsDir() {
			return "", "", "", fail(exitGeneral, "IPA 文件不存在: %s", abs)
		}
		sum, err := fileSHA256(abs)
		if err != nil {
			return "", "", "", fail(exitGeneral, "读取 IPA 失败: %v", err)
		}
		if expected := normalizeSHA(sha); expected != "" && expected != sum {
			return "", "", "", fail(exitDownload, "本地 IPA 的 SHA256 不匹配：期望 %s，实际 %s", expected, sum)
		}
		return abs, "", sum, nil
	}
	u, err := url.Parse(ipaURL)
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
		return "", "", "", fail(exitUsage, "无效的 --ipa-url 地址: %s", ipaURL)
	}
	name := pathpkg.Base(u.Path)
	if name == "" || name == "." || name == "/" || name == ".." {
		name = defaultIPAFile
	}
	dest := filepath.Join(a.dataRoot, "downloads", "ipa", name)
	a.logf("正在下载未签名 IPA: %s", ipaURL)
	if err := a.download(ipaURL, normalizeSHA(sha), dest, true); err != nil {
		return "", "", "", err
	}
	sum, err := fileSHA256(dest)
	if err != nil {
		return "", "", "", fail(exitGeneral, "读取已下载 IPA 失败: %v", err)
	}
	return dest, ipaURL, sum, nil
}

func (a *installer) cmdInstall(args []string) error {
	fs, err := parseFlags("install", args, func(fs *flag.FlagSet) {
		fs.String("ipa", "", "local unsigned IPA path")
		fs.String("ipa-url", "", "unsigned IPA download URL")
		fs.String("sha256", "", "expected SHA256 of the IPA")
		fs.String("udid", "", "target device UDID")
		fs.String("team-id", "", "Apple Developer Team ID")
		fs.String("bundle-id", defaultBundleID, "bundle identifier override")
	})
	if err != nil {
		return err
	}
	ipaPath := fs.Lookup("ipa").Value.String()
	ipaURL := fs.Lookup("ipa-url").Value.String()
	sha := fs.Lookup("sha256").Value.String()
	udidFlag := fs.Lookup("udid").Value.String()
	teamID := strings.TrimSpace(fs.Lookup("team-id").Value.String())
	bundleID := strings.TrimSpace(fs.Lookup("bundle-id").Value.String())
	if bundleID == "" {
		bundleID = defaultBundleID
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	sourcePath, sourceURL, sourceSHA, err := a.resolveIPA(ipaPath, ipaURL, sha)
	if err != nil {
		return err
	}
	udid, err := a.resolveUDID(udidFlag)
	if err != nil {
		return err
	}
	if err := a.ensureLoggedIn(cider); err != nil {
		return err
	}
	if teamID != "" {
		if err := a.runner.Run(cider, "account", "team", "-t", teamID); err != nil {
			return fail(exitGeneral, "选择 Team %s 失败: %v", teamID, err)
		}
	}
	a.logf("设备: %s", udid)
	a.logf("正在配对设备（首次连接请在手机上点“信任”并输入锁屏密码）...")
	if err := a.runner.Run(cider, trustArgs(udid)...); err != nil {
		return fail(exitDevice, "设备信任失败: %v。%s", err, a.deviceFailureHint())
	}
	a.logf("正在使用免费 Apple ID 签名并安装（首次会创建证书、App ID 与描述文件，可能需要几十秒）...")
	if err := a.runner.Run(cider, signArgs(sourcePath, udid, bundleID)...); err != nil {
		return fail(exitGeneral, "签名或安装失败: %v。请检查设备解锁、开发者模式、Apple ID 登录状态；若登录失效请让用户重新运行 login。", err)
	}
	store, err := a.loadStateStore()
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return fail(exitGeneral, "读取现有安装记录失败: %v", err)
	}
	now := a.now()
	st := installState{
		Platform:     a.goos,
		SourceIPA:    sourcePath,
		SourceURL:    sourceURL,
		SourceSHA256: sourceSHA,
		UDID:         udid,
		TeamID:       teamID,
		BundleID:     bundleID,
		InstalledAt:  now.UTC(),
		ExpiresAt:    now.Add(freeProfileExpiry).UTC(),
		CiderVersion: strings.TrimSpace(mustOutput(a, cider, "--version")),
	}
	if store.Devices == nil {
		store.Devices = map[string]installState{}
	}
	store.Devices[st.UDID] = st
	store.ActiveUDID = st.UDID
	if err := a.saveStateStore(store); err != nil {
		return fail(exitGeneral, "安装命令已成功，但保存本机记录失败: %v", err)
	}
	a.printInstallSummary(st)
	return nil
}

func mustOutput(a *installer, cider string, args ...string) string {
	out, err := a.runner.Output(cider, args...)
	if err != nil {
		return ""
	}
	return out
}

func (a *installer) printInstallSummary(st installState) {
	a.logf("[OK] 已签名并安装到设备 %s，Bundle ID: %s", st.UDID, st.BundleID)
	a.logf("免费 Apple ID 签名预计到期时间: %s（约 7 天）", st.ExpiresAt.Local().Format("2006-01-02 15:04"))
	a.logf("到期前请连接设备并运行：sodaclean-install refresh")
	a.logf("首次打开如提示未受信任：在 iPhone 进入 设置 > 通用 > VPN 与设备管理，信任你的 Apple ID 开发者证书。")
	a.logf("如无法打开：在 iPhone 进入 设置 > 隐私与安全性 > 开发者模式，开启并按提示重启。")
}

func (a *installer) cmdRefresh(args []string) error {
	fs, err := parseFlags("refresh", args, func(fs *flag.FlagSet) {
		fs.String("udid", "", "target device UDID")
		fs.String("bundle-id", "", "bundle identifier override")
	})
	if err != nil {
		return err
	}
	store, err := a.loadStateStore()
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fail(exitGeneral, "没有找到安装记录，请先运行 `sodaclean-install install ...`")
		}
		return fail(exitGeneral, "读取安装记录失败: %v", err)
	}
	active, hasActive := store.activeState()
	udid := strings.TrimSpace(fs.Lookup("udid").Value.String())
	if udid == "" {
		if !hasActive || strings.TrimSpace(active.UDID) == "" {
			return fail(exitGeneral, "没有找到安装记录，请先运行 `sodaclean-install install ...`")
		}
		udid = active.UDID
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	if _, err := a.resolveUDID(udid); err != nil {
		return err
	}
	if err := a.ensureLoggedIn(cider); err != nil {
		return err
	}
	bundleID := strings.TrimSpace(fs.Lookup("bundle-id").Value.String())
	if bundleID == "" {
		if existing, ok := store.Devices[udid]; ok {
			bundleID = strings.TrimSpace(existing.BundleID)
		}
	}
	if bundleID == "" {
		bundleID = defaultBundleID
	}
	a.logf("正在续签并覆盖安装设备 %s（保留 App 数据）...", udid)
	if err := a.runner.Run(cider, refreshArgs(udid, bundleID)...); err != nil {
		return fail(exitGeneral, "续签失败: %v。请确认设备已连接、在“信任”状态，Apple ID 登录仍有效；必要时重新运行 login 或 install。", err)
	}
	now := a.now()
	st, ok := store.Devices[udid]
	if !ok {
		st = installState{Platform: a.goos}
	}
	st.UDID = udid
	st.BundleID = bundleID
	st.RefreshedAt = now.UTC()
	st.ExpiresAt = now.Add(freeProfileExpiry).UTC()
	if store.Devices == nil {
		store.Devices = map[string]installState{}
	}
	store.Devices[udid] = st
	store.ActiveUDID = udid
	if err := a.saveStateStore(store); err != nil {
		return fail(exitGeneral, "续签命令完成，但更新本机记录失败: %v", err)
	}
	a.logf("[OK] 续签完成，预计到期时间: %s", st.ExpiresAt.Local().Format("2006-01-02 15:04"))
	return nil
}

func (a *installer) cmdStatus(args []string) error {
	fs, err := parseFlags("status", args, func(fs *flag.FlagSet) {
		fs.Bool("json", false, "output JSON")
		fs.String("udid", "", "device UDID")
		fs.String("bundle-id", "", "bundle identifier override for device detection")
	})
	if err != nil {
		return err
	}
	jsonOutput := fs.Lookup("json").Value.String() == "true"
	requestedUDID := strings.TrimSpace(fs.Lookup("udid").Value.String())
	bundleIDOverride := strings.TrimSpace(fs.Lookup("bundle-id").Value.String())
	var st installState
	recorded := false
	store, err := a.loadStateStore()
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			return fail(exitGeneral, "读取安装记录失败: %v", err)
		}
	} else if requestedUDID != "" {
		if found, ok := store.Devices[requestedUDID]; ok {
			st = found
			recorded = true
		}
	} else if found, ok := store.activeState(); ok && strings.TrimSpace(found.UDID) != "" {
		st = found
		recorded = true
	}
	detectUDID := ""
	detectBundle := bundleIDOverride
	detectTeam := ""
	if recorded {
		detectUDID = strings.TrimSpace(st.UDID)
		if strings.TrimSpace(st.BundleID) != "" {
			detectBundle = st.BundleID
		}
		detectTeam = st.TeamID
	} else if requestedUDID != "" {
		detectUDID = requestedUDID
	}
	detectedState, detectionMethod := installStateUnknown, ""
	if detectUDID != "" {
		detectedState, detectionMethod = a.detectDeviceInstall(detectUDID, detectBundle, detectTeam)
	}
	if !recorded {
		if jsonOutput {
			report := statusReport{
				SchemaVersion:   1,
				UDID:            requestedUDID,
				InstallState:    detectedState,
				DetectionMethod: detectionMethod,
			}
			if detectUDID == "" {
				report.InstallState = ""
			}
			data, _ := json.MarshalIndent(report, "", "  ")
			fmt.Fprintln(a.out, string(data))
		} else {
			if detectUDID != "" {
				a.logf("设备安装状态: %s", installStateLabel(detectedState))
			}
			if requestedUDID != "" {
				a.logf("未找到该设备的安装记录。")
			} else {
				a.logf("尚未记录安装。运行 sodaclean-install install ... 后会自动保存。")
			}
		}
		return nil
	}
	remaining := st.ExpiresAt.Sub(a.now())
	if jsonOutput {
		report := statusReport{
			SchemaVersion:    1,
			Recorded:         true,
			UDID:             st.UDID,
			BundleID:         st.BundleID,
			TeamID:           st.TeamID,
			SourceIPA:        st.SourceIPA,
			SourceURL:        st.SourceURL,
			SourceSHA256:     st.SourceSHA256,
			ExpiresAtUnix:    st.ExpiresAt.Unix(),
			RemainingSeconds: int64(remaining.Seconds()),
			Expired:          remaining <= 0,
			CiderVersion:     st.CiderVersion,
			InstallState:     detectedState,
			DetectionMethod:  detectionMethod,
		}
		if !st.InstalledAt.IsZero() {
			report.InstalledAtUnix = st.InstalledAt.Unix()
		}
		if !st.RefreshedAt.IsZero() {
			report.RefreshedAtUnix = st.RefreshedAt.Unix()
		}
		data, marshalErr := json.MarshalIndent(report, "", "  ")
		if marshalErr != nil {
			return fail(exitGeneral, "生成 JSON 失败: %v", marshalErr)
		}
		fmt.Fprintln(a.out, string(data))
		return nil
	}
	a.logf("设备 UDID: %s", st.UDID)
	a.logf("Bundle ID: %s", st.BundleID)
	if st.TeamID != "" {
		a.logf("Team ID: %s", st.TeamID)
	}
	if st.SourceIPA != "" {
		a.logf("来源 IPA: %s", st.SourceIPA)
	}
	if st.SourceURL != "" {
		a.logf("来源地址: %s", st.SourceURL)
	}
	if st.SourceSHA256 != "" {
		a.logf("IPA SHA256: %s", st.SourceSHA256)
	}
	if !st.InstalledAt.IsZero() {
		a.logf("安装时间: %s", st.InstalledAt.Local().Format("2006-01-02 15:04:05"))
	}
	a.logf("预计到期: %s", st.ExpiresAt.Local().Format("2006-01-02 15:04:05"))
	a.logf("设备安装状态: %s", installStateLabel(detectedState))
	if remaining <= 0 {
		a.logf("状态: 已超过预计到期时间，请运行 refresh 续签")
	} else {
		a.logf("状态: 剩余约 %d 天，请运行 refresh 续签", int(remaining.Hours()/24))
	}
	return nil
}

type installState struct {
	Platform     string    `json:"platform"`
	SourceIPA    string    `json:"source_ipa"`
	SourceURL    string    `json:"source_url,omitempty"`
	SourceSHA256 string    `json:"source_sha256,omitempty"`
	UDID         string    `json:"udid"`
	TeamID       string    `json:"team_id,omitempty"`
	BundleID     string    `json:"bundle_id"`
	InstalledAt  time.Time `json:"installed_at"`
	ExpiresAt    time.Time `json:"expires_at"`
	RefreshedAt  time.Time `json:"refreshed_at,omitempty"`
	CiderVersion string    `json:"cider_version,omitempty"`
}

type stateStore struct {
	ActiveUDID string                  `json:"active_udid,omitempty"`
	Devices    map[string]installState `json:"devices"`
}

func (s stateStore) activeState() (installState, bool) {
	if st, ok := s.Devices[s.ActiveUDID]; ok {
		return st, true
	}
	if len(s.Devices) == 1 {
		for _, st := range s.Devices {
			return st, true
		}
	}
	var best installState
	found := false
	var bestStamp time.Time
	for _, st := range s.Devices {
		stamp := st.RefreshedAt
		if stamp.IsZero() || (!st.InstalledAt.IsZero() && st.InstalledAt.After(stamp)) {
			stamp = st.InstalledAt
		}
		if !found || stamp.After(bestStamp) || (stamp.Equal(bestStamp) && st.UDID < best.UDID) {
			best = st
			bestStamp = stamp
			found = true
		}
	}
	return best, found
}

func (a *installer) statePath() string {
	return filepath.Join(a.dataRoot, "state.json")
}

func (a *installer) loadStateStore() (stateStore, error) {
	store := stateStore{Devices: map[string]installState{}}
	data, err := os.ReadFile(a.statePath())
	if err != nil {
		return store, err
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return store, err
	}
	if _, ok := raw["devices"]; ok {
		if err := json.Unmarshal(data, &store); err != nil {
			return store, err
		}
		if store.Devices == nil {
			store.Devices = map[string]installState{}
		}
		return store, nil
	}
	var st installState
	if err := json.Unmarshal(data, &st); err != nil {
		return store, err
	}
	if st.UDID != "" {
		store.Devices[st.UDID] = st
		store.ActiveUDID = st.UDID
	}
	return store, nil
}

func (a *installer) loadState() (installState, error) {
	store, err := a.loadStateStore()
	if err != nil {
		return installState{}, err
	}
	if st, ok := store.activeState(); ok {
		return st, nil
	}
	return installState{}, nil
}

func (a *installer) saveStateStore(store stateStore) error {
	if store.Devices == nil {
		store.Devices = map[string]installState{}
	}
	if err := os.MkdirAll(a.dataRoot, 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(store, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	tmp := a.statePath() + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := replaceFile(tmp, a.statePath()); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// saveState updates one device record and makes it active. It is used by
// tests and keeps the legacy single-state call shape.
func (a *installer) saveState(st installState) error {
	store, err := a.loadStateStore()
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if store.Devices == nil {
		store.Devices = map[string]installState{}
	}
	store.Devices[st.UDID] = st
	store.ActiveUDID = st.UDID
	return a.saveStateStore(store)
}
