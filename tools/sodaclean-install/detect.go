// Author: by zt

package main

import (
	"encoding/json"
	"os"
	"regexp"
	"strings"
)

const (
	installStateInstalled    = "installed"
	installStateNotInstalled = "not-installed"
	installStateUnknown      = "unknown"

	detectionMethodDevicectl = "devicectl"
	detectionMethodCider     = "cider"
)

var teamIDPattern = regexp.MustCompile(`^[A-Z0-9]{10}$`)

type devicectlAppsOutput struct {
	Result *struct {
		Apps []struct {
			BundleIdentifier string `json:"bundleIdentifier"`
		} `json:"apps"`
	} `json:"result"`
}

// detectDeviceInstall reads the app list from the device instead of trusting
// local install records. macOS uses devicectl when Xcode is available; other
// platforms fall back to a read-only HouseArrest probe through cider.
func (a *installer) detectDeviceInstall(udid, bundleID, teamID string) (string, string) {
	udid = strings.TrimSpace(udid)
	if udid == "" {
		return installStateUnknown, ""
	}
	if a.goos == "darwin" {
		if state, ok := a.detectWithDevicectl(udid, bundleID); ok {
			return state, detectionMethodDevicectl
		}
	}
	if state, ok := a.detectWithCider(udid, bundleID, teamID); ok {
		return state, detectionMethodCider
	}
	return installStateUnknown, ""
}

func (a *installer) detectWithDevicectl(udid, bundleID string) (string, bool) {
	out, err := a.runner.Output("xcrun", "devicectl", "--quiet",
		"device", "info", "apps", "--device", udid,
		"--json-output", "-")
	if err != nil {
		return "", false
	}
	payload := strings.TrimSpace(out)
	if start := strings.Index(payload, "{"); start > 0 {
		payload = payload[start:]
	}
	if payload == "" {
		return "", false
	}
	var decoded devicectlAppsOutput
	if err := json.Unmarshal([]byte(payload), &decoded); err != nil || decoded.Result == nil {
		return "", false
	}
	for _, app := range decoded.Result.Apps {
		if isSodaCleanBundle(app.BundleIdentifier, bundleID) {
			return installStateInstalled, true
		}
	}
	return installStateNotInstalled, true
}

func isSodaCleanBundle(installed, configured string) bool {
	installed = strings.TrimSpace(installed)
	if installed == "" {
		return false
	}
	configured = strings.TrimSpace(configured)
	if configured != "" && installed == configured {
		return true
	}
	for _, prefix := range []string{defaultBundleID, "com.sodaclean.app"} {
		if installed == prefix || strings.HasPrefix(installed, prefix+".") {
			return true
		}
	}
	return false
}

func (a *installer) detectWithCider(udid, bundleID, teamID string) (string, bool) {
	cider := a.ciderPath()
	if info, err := os.Stat(cider); err != nil || info.IsDir() {
		return "", false
	}
	candidates := a.sodaCleanProbeCandidates(cider, bundleID, teamID)
	sawMissing := false
	for _, candidate := range candidates {
		// Path "/" is guaranteed to be rejected as a directory for an installed
		// app and rejected with ApplicationLookupFailed when the app is absent.
		// This distinguishes install state without creating a pairing record.
		out, err := a.runner.Output(cider, "device", "pairing", "-u", udid,
			"--app", candidate, "--path", "/")
		if err == nil {
			return "", false
		}
		lower := strings.ToLower(out)
		if strings.Contains(lower, "object is a directory") {
			return installStateInstalled, true
		}
		if strings.Contains(out, "ApplicationLookupFailed") {
			sawMissing = true
			continue
		}
		return "", false
	}
	if sawMissing {
		return installStateNotInstalled, true
	}
	return "", false
}

func (a *installer) sodaCleanProbeCandidates(cider, bundleID, teamID string) []string {
	primary := strings.TrimSpace(bundleID)
	if primary == "" {
		primary = defaultBundleID
	}
	var candidates []string
	seen := map[string]bool{}
	add := func(value string) {
		value = strings.TrimSpace(value)
		if value == "" || seen[value] {
			return
		}
		seen[value] = true
		candidates = append(candidates, value)
	}
	add(primary)
	teams := []string{}
	if trimmed := strings.TrimSpace(teamID); trimmed != "" {
		teams = append(teams, trimmed)
	}
	if len(teams) == 0 {
		if output, err := a.runner.Output(cider, "account", "list"); err == nil {
			if parsed := parseAccountTeamID(output); parsed != "" {
				teams = append(teams, parsed)
			}
		}
	}
	for _, team := range teams {
		add(defaultBundleID + "." + team)
		if primary == defaultBundleID {
			add(primary + "." + team)
		}
	}
	add(defaultBundleID)
	return candidates
}

func parseAccountTeamID(output string) string {
	lines := nonEmptyLines(output)
	for _, activeOnly := range []bool{true, false} {
		for _, line := range lines {
			if activeOnly && !strings.Contains(line, "●") {
				continue
			}
			if marker := strings.LastIndex(line, "·"); marker >= 0 {
				fields := strings.Fields(line[marker+len("·"):])
				if len(fields) > 0 && teamIDPattern.MatchString(fields[len(fields)-1]) {
					return fields[len(fields)-1]
				}
			}
		}
	}
	return ""
}

func installStateLabel(state string) string {
	switch state {
	case installStateInstalled:
		return "已安装"
	case installStateNotInstalled:
		return "未安装"
	default:
		return "无法检测"
	}
}
