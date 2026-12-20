// ztappclean-install is a cross-platform helper that signs and installs the
// unsigned ZTAppClean IPA with a free Apple ID via the pinned cider binary.
//
// Author: by zt

// macOS is the supported path. Windows support is experimental and isolated
// in platform_windows.go so Windows changes cannot affect the macOS build.
package main

import (
	"archive/tar"
	"archive/zip"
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
	cliVersion        = "1.0.0"
	defaultBundleID   = "com.zt.appclean"
	defaultIPAFile    = "ZTAppClean-unsigned.ipa"
	ipaURLEnv         = "ZTAPPCLEAN_INSTALL_IPA_URL"
	ciderPathEnv      = "ZTAPPCLEAN_CIDER_PATH"
	dataRootEnv       = "ZTAPPCLEAN_INSTALL_HOME"
	freeProfileExpiry = 7 * 24 * time.Hour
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
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func (execRunner) Run(name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

type installer struct {
	out      io.Writer
	errOut   io.Writer
	runner   commandRunner
	dataRoot string
	goos     string
	goarch   string
	spec     platformSpec
	now      func() time.Time
	stdinTTY func() bool
}

func newInstaller() *installer {
	home, err := defaultDataRoot()
	if err != nil {
		home = filepath.Join(os.TempDir(), "ztappclean-install")
	}
	return &installer{
		out:      os.Stdout,
		errOut:   os.Stderr,
		runner:   execRunner{},
		dataRoot: home,
		goos:     runtime.GOOS,
		goarch:   runtime.GOARCH,
		spec:     defaultSpec(),
		now:      time.Now,
		stdinTTY: stdinIsTerminal,
	}
}

func defaultDataRoot() (string, error) {
	if custom := strings.TrimSpace(os.Getenv(dataRootEnv)); custom != "" {
		return filepath.Clean(custom), nil
	}
	return platformDataRoot()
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
		a.logf("ztappclean-install %s (%s/%s, %s)", cliVersion, a.goos, a.goarch, a.spec.SupportLevel)
		return exitOK, nil
	case "doctor":
		err = a.cmdDoctor(rest)
	case "setup":
		err = a.cmdSetup(rest)
	case "login":
		err = a.cmdLogin(rest)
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
		return exitUsage, fail(exitUsage, "未知命令 %q，请运行 `ztappclean-install help` 查看用法", cmd)
	}
	if errors.Is(err, flag.ErrHelp) {
		a.printUsage(a.out)
		return exitOK, nil
	}
	return exitCode(err), err
}

func (a *installer) printUsage(w io.Writer) {
	fmt.Fprintf(w, `ztappclean-install %s

用途：使用用户自己的免费 Apple ID 为 ZTAppClean 未签名 IPA 签名并安装到 iPhone/iPad，
无需安装完整 Xcode。签名和安装由固定版本、经 SHA256 校验的 cider 完成。

用法：
  ztappclean-install doctor
  ztappclean-install setup [--force]
  ztappclean-install login [--apple-id <邮箱>]
  ztappclean-install team --team-id <Team ID>
  ztappclean-install trust [--udid <UDID>]
  ztappclean-install install (--ipa <路径> | --ipa-url <地址>) [--sha256 <哈希>]
                             [--udid <UDID>] [--team-id <Team ID>]
                             [--bundle-id <Bundle ID>]
  ztappclean-install refresh [--udid <UDID>]
  ztappclean-install status
  ztappclean-install version

关键说明：
  - login 必须在可交互终端中由用户本人输入 Apple ID 密码与双重认证验证码；
    本工具不接收密码参数，也不会把密码发给 AI 或写入日志。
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
	if custom := strings.TrimSpace(os.Getenv(ciderPathEnv)); custom != "" {
		return filepath.Clean(custom)
	}
	return filepath.Join(a.dataRoot, "bin", a.spec.CiderBinaryName)
}

func (a *installer) requireCider() (string, error) {
	path := a.ciderPath()
	fi, err := os.Stat(path)
	if err != nil || fi.IsDir() {
		if strings.TrimSpace(os.Getenv(ciderPathEnv)) != "" {
			return "", fail(exitDependency, "%s 指向的 cider 不可用: %s", ciderPathEnv, path)
		}
		return "", fail(exitDependency, "cider 尚未安装，请先运行 `ztappclean-install setup`")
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
	if custom := strings.TrimSpace(os.Getenv(ciderPathEnv)); custom != "" {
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
	req.Header.Set("User-Agent", "ztappclean-install/"+cliVersion)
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
		return fail(exitNeedsLogin, "尚未登录 Apple ID。请让用户在可交互终端运行：ztappclean-install login --apple-id <邮箱>")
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
	if _, err := a.ensureCider(force); err != nil {
		return err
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
	a.logf("下一步：ztappclean-install doctor")
	return nil
}

func (a *installer) cmdDoctor(args []string) error {
	if _, err := parseFlags("doctor", args, func(fs *flag.FlagSet) {}); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			a.printUsage(a.out)
			return nil
		}
		return err
	}
	a.logf("ztappclean-install doctor %s", cliVersion)
	a.logf("平台: %s/%s，支持级别: %s", a.goos, a.goarch, a.spec.SupportLevel)
	for _, note := range a.spec.Notes {
		a.logf("[说明] %s", note)
	}
	cider, err := a.requireCider()
	if err != nil {
		a.logf("[缺失] cider: 未安装。请运行 `ztappclean-install setup` 自动下载固定版本并校验 SHA256。")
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
		a.logf("[提示] Apple ID: 未登录。请由用户在可交互终端运行 `ztappclean-install login --apple-id <邮箱>`。")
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
		return fail(exitNeedsLogin, "login 必须在可交互终端中由用户本人执行（密码和 2FA 验证码只能由用户直接输入）：\n  ztappclean-install login --apple-id <邮箱>")
	}
	cider, err := a.ensureCider(false)
	if err != nil {
		return err
	}
	a.logf("将调用 cider account login；输入 Apple ID 密码与 2FA 时不会显示密码，本工具不会保存密码。")
	if err := a.runner.Run(cider, loginArgs(email)...); err != nil {
		return fail(exitNeedsLogin, "Apple ID 登录失败: %v", err)
	}
	a.logf("[OK] 登录流程完成。下一步：ztappclean-install doctor")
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
		ipaURL = strings.TrimSpace(os.Getenv(ipaURLEnv))
	}
	if ipaPath == "" && ipaURL == "" {
		return "", "", "", fail(exitUsage, "需要 --ipa <本地路径> 或 --ipa-url <下载地址>（也可设置 %s）", ipaURLEnv)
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
	if err := a.saveState(st); err != nil {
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
	a.logf("到期前请连接设备并运行：ztappclean-install refresh")
	a.logf("首次打开如提示未受信任：在 iPhone 进入 设置 > 通用 > VPN 与设备管理，信任你的 Apple ID 开发者证书。")
	a.logf("如无法打开：在 iPhone 进入 设置 > 隐私与安全性 > 开发者模式，开启并按提示重启。")
}

func (a *installer) cmdRefresh(args []string) error {
	fs, err := parseFlags("refresh", args, func(fs *flag.FlagSet) {
		fs.String("udid", "", "target device UDID")
	})
	if err != nil {
		return err
	}
	st, err := a.loadState()
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fail(exitGeneral, "没有找到安装记录，请先运行 `ztappclean-install install ...`")
		}
		return fail(exitGeneral, "读取安装记录失败: %v", err)
	}
	udid := strings.TrimSpace(fs.Lookup("udid").Value.String())
	if udid == "" {
		udid = st.UDID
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
	bundleID := st.BundleID
	if bundleID == "" {
		bundleID = defaultBundleID
	}
	a.logf("正在续签并覆盖安装设备 %s（保留 App 数据）...", udid)
	if err := a.runner.Run(cider, refreshArgs(udid, bundleID)...); err != nil {
		return fail(exitGeneral, "续签失败: %v。请确认设备已连接、在“信任”状态，Apple ID 登录仍有效；必要时重新运行 login 或 install。", err)
	}
	now := a.now()
	st.RefreshedAt = now.UTC()
	st.ExpiresAt = now.Add(freeProfileExpiry).UTC()
	st.UDID = udid
	if err := a.saveState(st); err != nil {
		return fail(exitGeneral, "续签命令完成，但更新本机记录失败: %v", err)
	}
	a.logf("[OK] 续签完成，预计到期时间: %s", st.ExpiresAt.Local().Format("2006-01-02 15:04"))
	return nil
}

func (a *installer) cmdStatus(args []string) error {
	if _, err := parseFlags("status", args, func(fs *flag.FlagSet) {}); err != nil {
		return err
	}
	st, err := a.loadState()
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			a.logf("尚未记录安装。运行 ztappclean-install install ... 后会自动保存。")
			return nil
		}
		return fail(exitGeneral, "读取安装记录失败: %v", err)
	}
	remaining := st.ExpiresAt.Sub(a.now())
	a.logf("设备 UDID: %s", st.UDID)
	a.logf("Bundle ID: %s", st.BundleID)
	if st.TeamID != "" {
		a.logf("Team ID: %s", st.TeamID)
	}
	a.logf("来源 IPA: %s", st.SourceIPA)
	if st.SourceURL != "" {
		a.logf("来源地址: %s", st.SourceURL)
	}
	if st.SourceSHA256 != "" {
		a.logf("IPA SHA256: %s", st.SourceSHA256)
	}
	a.logf("安装时间: %s", st.InstalledAt.Local().Format("2006-01-02 15:04:05"))
	a.logf("预计到期: %s", st.ExpiresAt.Local().Format("2006-01-02 15:04:05"))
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

func (a *installer) statePath() string {
	return filepath.Join(a.dataRoot, "state.json")
}

func (a *installer) loadState() (installState, error) {
	var st installState
	data, err := os.ReadFile(a.statePath())
	if err != nil {
		return st, err
	}
	if err := json.Unmarshal(data, &st); err != nil {
		return st, err
	}
	return st, nil
}

func (a *installer) saveState(st installState) error {
	if err := os.MkdirAll(a.dataRoot, 0o700); err != nil {
		return err
	}
	data, err := json.MarshalIndent(st, "", "  ")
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
