// Author: by zt

package main

import (
	"strings"
	"time"
)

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

const (
	installStateInstalled    = "installed"
	installStateNotInstalled = "not-installed"
	installStateUnknown      = "unknown"
)

// installArguments builds non-interactive install arguments. Credentials are
// never accepted here because they are entered only by the user in a separate
// console window.
func installArguments(udid, bundleID, source, sha256 string) []string {
	args := []string{"install", "--udid", strings.TrimSpace(udid)}
	if value := strings.TrimSpace(bundleID); value != "" {
		args = append(args, "--bundle-id", value)
	}
	value := strings.TrimSpace(source)
	if value != "" {
		lower := strings.ToLower(value)
		if strings.HasPrefix(lower, "https://") || strings.HasPrefix(lower, "http://") {
			args = append(args, "--ipa-url", value)
		} else {
			args = append(args, "--ipa", value)
		}
	}
	if value := strings.TrimSpace(sha256); value != "" {
		args = append(args, "--sha256", value)
	}
	return args
}

func refreshArguments(udid, bundleID string) []string {
	args := []string{"refresh", "--udid", strings.TrimSpace(udid)}
	if value := strings.TrimSpace(bundleID); value != "" {
		args = append(args, "--bundle-id", value)
	}
	return args
}

func loginArguments(email string) []string {
	args := []string{"login"}
	if value := strings.TrimSpace(email); value != "" {
		args = append(args, "--apple-id", value)
	}
	return args
}

func logoutArguments() []string {
	return []string{"logout"}
}

func statusArguments(udid, bundleID string) []string {
	args := []string{"status", "--json"}
	if value := strings.TrimSpace(udid); value != "" {
		args = append(args, "--udid", value)
	}
	if value := strings.TrimSpace(bundleID); value != "" {
		args = append(args, "--bundle-id", value)
	}
	return args
}

func dependencyInstallArguments(id string) []string {
	return []string{"deps", "--install", strings.TrimSpace(id), "--yes"}
}

func normalizeInstallState(state string) string {
	switch strings.TrimSpace(state) {
	case installStateInstalled:
		return installStateInstalled
	case installStateNotInstalled:
		return installStateNotInstalled
	default:
		return installStateUnknown
	}
}

func installStateLabel(state string) string {
	switch normalizeInstallState(state) {
	case installStateInstalled:
		return "已安装"
	case installStateNotInstalled:
		return "未安装"
	default:
		return "无法检测安装状态"
	}
}

func expiryText(record installRecord, now time.Time) string {
	stamp := record.ExpiresAt.Local().Format("2006-01-02 15:04")
	if record.isExpired(now) {
		return "已过期 · " + stamp
	}
	return "已安装 · 到期 " + stamp + " · 剩余 " + itoa(record.remainingDays(now)) + " 天"
}

func itoa(value int) string {
	if value == 0 {
		return "0"
	}
	negative := value < 0
	if negative {
		value = -value
	}
	var digits [20]byte
	pos := len(digits)
	for value > 0 {
		pos--
		digits[pos] = byte('0' + value%10)
		value /= 10
	}
	if negative {
		pos--
		digits[pos] = '-'
	}
	return string(digits[pos:])
}
