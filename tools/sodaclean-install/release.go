// Author: by zt

package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"path/filepath"
	"strings"
	"time"
)

const (
	releaseRepository          = "willonboy/SodaClean"
	defaultReleaseAPIURL       = "https://api.github.com/repos/" + releaseRepository + "/releases/latest"
	legacyReleaseIPAFile       = "ZTAppClean-unsigned.ipa"
	maxReleaseResponseBytes    = 2 << 20
	maxReleaseChecksumBytes    = 64 << 10
	releaseRequestTimeout      = 60 * time.Second
	releaseChecksumAssetSuffix = ".sha256"
)

type githubReleaseAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Digest             string `json:"digest,omitempty"`
	Size               int64  `json:"size,omitempty"`
}

type githubRelease struct {
	TagName    string               `json:"tag_name"`
	Draft      bool                 `json:"draft"`
	Prerelease bool                 `json:"prerelease"`
	Assets     []githubReleaseAsset `json:"assets"`
}

func (a *installer) httpGetLimited(rawURL string, limit int64, accept string) ([]byte, error) {
	parsed, err := url.Parse(rawURL)
	if err != nil || (parsed.Scheme != "https" && parsed.Scheme != "http") || parsed.Host == "" {
		return nil, fmt.Errorf("无效的下载地址: %s", rawURL)
	}
	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, fmt.Errorf("创建下载请求失败: %v", err)
	}
	req.Header.Set("User-Agent", "sodaclean-install/"+cliVersion)
	if accept != "" {
		req.Header.Set("Accept", accept)
	}
	client := &http.Client{Timeout: releaseRequestTimeout}
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("下载失败: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		if resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests {
			return nil, fmt.Errorf("HTTP %d（可能触发了 GitHub API 访问频率限制，请稍后重试）", resp.StatusCode)
		}
		return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return nil, fmt.Errorf("读取响应失败: %v", err)
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("响应内容过大")
	}
	return data, nil
}

func safeReleaseAssetName(name string) (string, bool) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" || trimmed == "." || trimmed == ".." ||
		strings.ContainsAny(trimmed, `/\`) || path.Base(trimmed) != trimmed {
		return "", false
	}
	return trimmed, true
}

func validReleaseAssetURL(rawURL string) bool {
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || parsed.Host == "" {
		return false
	}
	return parsed.Scheme == "https" || parsed.Scheme == "http"
}

func selectReleaseIPAAsset(assets []githubReleaseAsset) (githubReleaseAsset, bool) {
	for _, preferred := range []string{defaultIPAFile, legacyReleaseIPAFile} {
		for _, asset := range assets {
			name, ok := safeReleaseAssetName(asset.Name)
			if !ok || !strings.EqualFold(name, preferred) || !validReleaseAssetURL(asset.BrowserDownloadURL) {
				continue
			}
			asset.Name = name
			return asset, true
		}
	}
	for _, asset := range assets {
		name, ok := safeReleaseAssetName(asset.Name)
		if !ok || !strings.HasSuffix(strings.ToLower(name), ".ipa") || !validReleaseAssetURL(asset.BrowserDownloadURL) {
			continue
		}
		asset.Name = name
		return asset, true
	}
	return githubReleaseAsset{}, false
}

func findReleaseAsset(assets []githubReleaseAsset, name string) (githubReleaseAsset, bool) {
	for _, asset := range assets {
		assetName, ok := safeReleaseAssetName(asset.Name)
		if !ok || !strings.EqualFold(assetName, name) || !validReleaseAssetURL(asset.BrowserDownloadURL) {
			continue
		}
		asset.Name = assetName
		return asset, true
	}
	return githubReleaseAsset{}, false
}

func parseReleaseChecksum(data, assetName string) (string, bool) {
	for _, line := range strings.Split(strings.ReplaceAll(data, "\r\n", "\n"), "\n") {
		fields := strings.Fields(strings.TrimSpace(line))
		if len(fields) == 0 {
			continue
		}
		if len(fields) > 1 {
			name := path.Base(strings.ReplaceAll(strings.TrimPrefix(fields[1], "*"), `\`, "/"))
			if !strings.EqualFold(name, assetName) {
				continue
			}
		}
		if isValidSHA256(fields[0]) {
			return normalizeSHA(fields[0]), true
		}
	}
	return "", false
}

func (a *installer) releaseAssetSHA256(release githubRelease, asset githubReleaseAsset) (string, error) {
	if isValidSHA256(asset.Digest) {
		return normalizeSHA(asset.Digest), nil
	}
	checksumName := asset.Name + releaseChecksumAssetSuffix
	if checksumAsset, ok := findReleaseAsset(release.Assets, checksumName); ok {
		data, err := a.httpGetLimited(checksumAsset.BrowserDownloadURL, maxReleaseChecksumBytes, "")
		if err != nil {
			return "", fail(exitDownload, "下载安装包校验文件失败: %v", err)
		}
		if sha, ok := parseReleaseChecksum(string(data), asset.Name); ok {
			return sha, nil
		}
		return "", fail(exitDownload, "最新 Release %s 的安装包校验文件无效，已拒绝下载", release.TagName)
	}
	if sumsAsset, ok := findReleaseAsset(release.Assets, "SHA256SUMS"); ok {
		data, err := a.httpGetLimited(sumsAsset.BrowserDownloadURL, maxReleaseChecksumBytes, "")
		if err != nil {
			return "", fail(exitDownload, "下载安装包校验文件失败: %v", err)
		}
		if sha, ok := parseReleaseChecksum(string(data), asset.Name); ok {
			return sha, nil
		}
	}
	return "", fail(exitDownload, "最新 Release %s 缺少 %s 的 SHA256 校验值，已拒绝下载", release.TagName, asset.Name)
}

func (a *installer) resolveLatestReleaseIPA() (path string, sourceURL string, sha256Hex string, err error) {
	endpoint := strings.TrimSpace(a.releaseAPIURL)
	if endpoint == "" {
		endpoint = defaultReleaseAPIURL
	}
	body, err := a.httpGetLimited(endpoint, maxReleaseResponseBytes, "application/vnd.github+json")
	if err != nil {
		return "", "", "", fail(exitDownload, "获取最新 Release 版本失败: %v", err)
	}
	var release githubRelease
	if err := json.Unmarshal(body, &release); err != nil {
		return "", "", "", fail(exitDownload, "解析最新 Release 版本信息失败: %v", err)
	}
	release.TagName = strings.TrimSpace(release.TagName)
	if release.TagName == "" || release.Draft || release.Prerelease {
		return "", "", "", fail(exitDownload, "最新 Release 版本信息无效")
	}
	asset, ok := selectReleaseIPAAsset(release.Assets)
	if !ok {
		return "", "", "", fail(exitDownload, "最新 Release %s 中没有找到未签名 IPA 安装包", release.TagName)
	}
	expectedSHA, err := a.releaseAssetSHA256(release, asset)
	if err != nil {
		return "", "", "", err
	}
	dest := filepath.Join(a.dataRoot, "downloads", "ipa", asset.Name)
	a.logf("正在使用最新 Release %s 的安装包: %s", release.TagName, asset.Name)
	if err := a.download(asset.BrowserDownloadURL, expectedSHA, dest, true); err != nil {
		return "", "", "", err
	}
	sum, err := fileSHA256(dest)
	if err != nil {
		return "", "", "", fail(exitGeneral, "读取已下载 IPA 失败: %v", err)
	}
	if normalizeSHA(sum) != expectedSHA {
		return "", "", "", fail(exitDownload, "安装包 SHA256 校验失败：期望 %s，实际 %s", expectedSHA, sum)
	}
	return dest, asset.BrowserDownloadURL, sum, nil
}
