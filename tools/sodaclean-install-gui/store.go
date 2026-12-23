// Author: by zt

package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type guiSettings struct {
	BundleID string `json:"bundleId"`
	AppleID  string `json:"appleId"`
}

type installRecord struct {
	UDID        string     `json:"udid"`
	Name        string     `json:"name"`
	BundleID    string     `json:"bundleId"`
	Source      string     `json:"source"`
	SHA256      string     `json:"sha256,omitempty"`
	TeamID      string     `json:"teamId,omitempty"`
	InstalledAt time.Time  `json:"installedAt"`
	ExpiresAt   time.Time  `json:"expiresAt"`
	RefreshedAt *time.Time `json:"refreshedAt,omitempty"`
	LastStatus  string     `json:"lastStatus,omitempty"`
}

func (r installRecord) isExpired(now time.Time) bool {
	return !r.ExpiresAt.After(now)
}

func (r installRecord) remainingDays(now time.Time) int {
	days := int(r.ExpiresAt.Sub(now) / (24 * time.Hour))
	if days < 0 {
		return 0
	}
	return days
}

func settingsPath(root string) string {
	return filepath.Join(root, "settings.json")
}

func recordsPath(root string) string {
	return filepath.Join(root, "ios-device-installs.json")
}

func loadSettings(root string) guiSettings {
	var settings guiSettings
	data, err := os.ReadFile(settingsPath(root))
	if err != nil {
		return settings
	}
	if json.Unmarshal(data, &settings) != nil {
		return guiSettings{}
	}
	return settings
}

func saveSettings(root string, settings guiSettings) error {
	if err := os.MkdirAll(root, 0o755); err != nil {
		return err
	}
	data, err := json.MarshalIndent(settings, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(settingsPath(root), append(data, '\n'))
}

func loadRecords(root string) map[string]installRecord {
	records := map[string]installRecord{}
	data, err := os.ReadFile(recordsPath(root))
	if err != nil {
		return records
	}
	var decoded []installRecord
	if json.Unmarshal(data, &decoded) != nil {
		return records
	}
	for _, record := range decoded {
		udid := strings.TrimSpace(record.UDID)
		if udid == "" {
			continue
		}
		record.UDID = udid
		records[udid] = record
	}
	return records
}

func saveRecords(root string, records map[string]installRecord) error {
	if err := os.MkdirAll(root, 0o755); err != nil {
		return err
	}
	keys := make([]string, 0, len(records))
	for key := range records {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	sorted := make([]installRecord, 0, len(keys))
	for _, key := range keys {
		sorted = append(sorted, records[key])
	}
	data, err := json.MarshalIndent(sorted, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(recordsPath(root), append(data, '\n'))
}

func writeFileAtomic(path string, data []byte) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, path)
}

func recordFromStatus(status statusReport, name string, now time.Time) (installRecord, bool) {
	if !status.Recorded {
		return installRecord{}, false
	}
	udid := strings.TrimSpace(status.UDID)
	if udid == "" {
		return installRecord{}, false
	}
	installedAt := now
	if status.InstalledAtUnix > 0 {
		installedAt = time.Unix(status.InstalledAtUnix, 0)
	}
	expiresAt := installedAt.Add(7 * 24 * time.Hour)
	if status.ExpiresAtUnix > 0 {
		expiresAt = time.Unix(status.ExpiresAtUnix, 0)
	}
	trimmedName := strings.TrimSpace(name)
	if trimmedName == "" {
		trimmedName = udid
	}
	lastStatus := "installed"
	var refreshedAt *time.Time
	if status.RefreshedAtUnix > 0 {
		t := time.Unix(status.RefreshedAtUnix, 0)
		refreshedAt = &t
		lastStatus = "refreshed"
	}
	source := status.SourceIPA
	if source == "" {
		source = status.SourceURL
	}
	return installRecord{
		UDID:        udid,
		Name:        trimmedName,
		BundleID:    status.BundleID,
		Source:      source,
		SHA256:      status.SourceSHA256,
		TeamID:      status.TeamID,
		InstalledAt: installedAt,
		ExpiresAt:   expiresAt,
		RefreshedAt: refreshedAt,
		LastStatus:  lastStatus,
	}, true
}

func mergeStatusRecord(status statusReport, existing *installRecord, name string, now time.Time) (installRecord, bool) {
	imported, ok := recordFromStatus(status, name, now)
	if !ok {
		return installRecord{}, false
	}
	if existing == nil {
		return imported, true
	}
	trimmedName := strings.TrimSpace(name)
	if trimmedName == "" || imported.Name == imported.UDID {
		imported.Name = existing.Name
	}
	if status.InstalledAtUnix <= 0 {
		imported.InstalledAt = existing.InstalledAt
	}
	if imported.BundleID == "" {
		imported.BundleID = existing.BundleID
	}
	if imported.Source == "" {
		imported.Source = existing.Source
	}
	if imported.SHA256 == "" {
		imported.SHA256 = existing.SHA256
	}
	if imported.TeamID == "" {
		imported.TeamID = existing.TeamID
	}
	return imported, true
}

func preferredDeviceName(recordName, udid, connectedName string) string {
	trimmedRecord := strings.TrimSpace(recordName)
	if trimmedRecord != "" && trimmedRecord != udid {
		return trimmedRecord
	}
	trimmedConnected := strings.TrimSpace(connectedName)
	if trimmedConnected != "" {
		return trimmedConnected
	}
	if trimmedRecord == "" {
		return udid
	}
	return trimmedRecord
}

func deviceName(device doctorDevice) string {
	name := strings.TrimSpace(device.Name)
	if name == "" {
		return device.UDID
	}
	return name
}

type deviceRow struct {
	UDID         string
	Name         string
	Connected    bool
	InstallState string
	Record       *installRecord
}

func (a *app) deviceRows() []deviceRow {
	connected := []doctorDevice{}
	if a.doctor != nil {
		connected = a.doctor.Devices
	}
	seen := map[string]bool{}
	rows := make([]deviceRow, 0, len(connected)+len(a.records))
	for _, device := range connected {
		seen[device.UDID] = true
		var record *installRecord
		name := deviceName(device)
		if existing, ok := a.records[device.UDID]; ok {
			copied := existing
			record = &copied
			name = preferredDeviceName(existing.Name, device.UDID, name)
		}
		rows = append(rows, deviceRow{
			UDID:         device.UDID,
			Name:         name,
			Connected:    true,
			InstallState: normalizeInstallState(a.installStates[device.UDID]),
			Record:       record,
		})
	}
	keys := make([]string, 0, len(a.records))
	for key := range a.records {
		if !seen[key] {
			keys = append(keys, key)
		}
	}
	sort.Strings(keys)
	for _, key := range keys {
		record := a.records[key]
		copied := record
		rows = append(rows, deviceRow{
			UDID:      record.UDID,
			Name:      preferredDeviceName(record.Name, record.UDID, ""),
			Connected: false,
			Record:    &copied,
		})
	}
	return rows
}

func (a *app) selectedRow() *deviceRow {
	if a.selectedUDID == "" {
		return nil
	}
	for _, row := range a.deviceRows() {
		if row.UDID == a.selectedUDID {
			copied := row
			return &copied
		}
	}
	return nil
}

func (a *app) reminderText() string {
	if len(a.records) == 0 {
		return ""
	}
	var nearest installRecord
	first := true
	for _, record := range a.records {
		if first || record.ExpiresAt.Before(nearest.ExpiresAt) {
			nearest = record
			first = false
		}
	}
	now := a.now()
	if nearest.isExpired(now) {
		return "有设备签名已过期"
	}
	if nearest.remainingDays(now) <= 2 {
		return "有设备签名即将到期"
	}
	return ""
}
