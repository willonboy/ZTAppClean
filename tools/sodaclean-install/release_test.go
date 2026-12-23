// Author: by zt

package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func TestResolveIPADefaultsToLatestReleaseDigest(t *testing.T) {
	payload := []byte("latest-release-ipa")
	sum := sha256Hex(payload)
	var ipaHits int32
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			if r.Header.Get("Accept") != "application/vnd.github+json" {
				t.Errorf("unexpected accept header: %q", r.Header.Get("Accept"))
			}
			assetURL := server.URL + "/download/SodaClean-unsigned.ipa"
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.3",
				Assets: []githubReleaseAsset{
					{Name: "SodaClean-unsigned.ipa", BrowserDownloadURL: assetURL, Digest: "sha256:" + sum},
				},
			})
		case "/download/SodaClean-unsigned.ipa":
			atomic.AddInt32(&ipaHits, 1)
			_, _ = w.Write(payload)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	a, out, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	path, sourceURL, gotSHA, err := a.resolveIPA("", "", "")
	if err != nil {
		t.Fatalf("resolveIPA latest failed: %v", err)
	}
	wantPath := filepath.Join(a.dataRoot, "downloads", "ipa", "SodaClean-unsigned.ipa")
	if path != wantPath || sourceURL != server.URL+"/download/SodaClean-unsigned.ipa" || gotSHA != sum {
		t.Fatalf("unexpected result: path=%q source=%q sha=%q", path, sourceURL, gotSHA)
	}
	data, err := os.ReadFile(path)
	if err != nil || string(data) != string(payload) {
		t.Fatalf("unexpected downloaded ipa: %q, %v", data, err)
	}
	if !strings.Contains(out.String(), "最新 Release v1.2.3") || !strings.Contains(out.String(), "SodaClean-unsigned.ipa") {
		t.Fatalf("missing release log: %s", out.String())
	}
	if _, _, _, err := a.resolveIPA("", "", ""); err != nil {
		t.Fatalf("cached latest resolve failed: %v", err)
	}
	if hits := atomic.LoadInt32(&ipaHits); hits != 1 {
		t.Fatalf("expected cached IPA reuse, hits=%d", hits)
	}
}

func TestResolveIPALatestSupportsChecksumAssetAndRejectsLegacyName(t *testing.T) {
	payload := []byte("checksum-release-ipa")
	sum := sha256Hex(payload)
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.5",
				Assets: []githubReleaseAsset{
					{Name: "SodaClean-unsigned.ipa", BrowserDownloadURL: server.URL + "/download/SodaClean-unsigned.ipa"},
					{Name: "SodaClean-unsigned.ipa.sha256", BrowserDownloadURL: server.URL + "/download/SodaClean-unsigned.ipa.sha256"},
				},
			})
		case "/download/SodaClean-unsigned.ipa.sha256":
			_, _ = w.Write([]byte(sum + "  SodaClean-unsigned.ipa\n"))
		case "/download/SodaClean-unsigned.ipa":
			_, _ = w.Write(payload)
		case "/releases/legacy":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.0.0",
				Assets: []githubReleaseAsset{
					{Name: "ZTAppClean-unsigned.ipa", BrowserDownloadURL: server.URL + "/download/ZTAppClean-unsigned.ipa"},
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	path, _, gotSHA, err := a.resolveIPA("", "", "")
	if err != nil {
		t.Fatalf("resolveIPA checksum asset failed: %v", err)
	}
	if filepath.Base(path) != "SodaClean-unsigned.ipa" || gotSHA != sum {
		t.Fatalf("unexpected checksum result: path=%q sha=%q", path, gotSHA)
	}

	a.releaseAPIURL = server.URL + "/releases/legacy"
	if _, _, _, err := a.resolveIPA("", "", ""); err == nil || !strings.Contains(err.Error(), "没有找到未签名 IPA") {
		t.Fatalf("legacy IPA name must not be accepted: %v", err)
	}
}

func TestResolveIPALatestSupportsSHA256SUMS(t *testing.T) {
	payload := []byte("sums-release-ipa")
	sum := sha256Hex(payload)
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.4",
				Assets: []githubReleaseAsset{
					{Name: "SodaClean-unsigned.ipa", BrowserDownloadURL: server.URL + "/download/SodaClean-unsigned.ipa"},
					{Name: "SHA256SUMS", BrowserDownloadURL: server.URL + "/download/SHA256SUMS"},
				},
			})
		case "/download/SHA256SUMS":
			_, _ = w.Write([]byte(strings.Repeat("a", 64) + "  other-file\n" + sum + "  SodaClean-unsigned.ipa\n"))
		case "/download/SodaClean-unsigned.ipa":
			_, _ = w.Write(payload)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	if _, _, gotSHA, err := a.resolveIPA("", "", ""); err != nil || gotSHA != sum {
		t.Fatalf("resolveIPA sums failed: sha=%q err=%v", gotSHA, err)
	}
}

func TestResolveIPALatestRejectsMissingChecksumAndBadAPI(t *testing.T) {
	var ipaHits int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.3",
				Assets: []githubReleaseAsset{
					{Name: "SodaClean-unsigned.ipa", BrowserDownloadURL: "https://example.com/SodaClean-unsigned.ipa"},
				},
			})
		case "/releases/no-ipa":
			_ = json.NewEncoder(w).Encode(githubRelease{TagName: "v1.2.3", Assets: []githubReleaseAsset{{Name: "SHA256SUMS"}}})
		case "/releases/error":
			http.Error(w, "rate limited", http.StatusForbidden)
		case "/download/SodaClean-unsigned.ipa":
			atomic.AddInt32(&ipaHits, 1)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	if _, _, _, err := a.resolveIPA("", "", ""); err == nil || exitCode(err) != exitDownload || !strings.Contains(err.Error(), "缺少") {
		t.Fatalf("missing checksum error = %v", err)
	}
	if atomic.LoadInt32(&ipaHits) != 0 {
		t.Fatal("must not download IPA without checksum")
	}

	a.releaseAPIURL = server.URL + "/releases/no-ipa"
	if _, _, _, err := a.resolveIPA("", "", ""); err == nil || exitCode(err) != exitDownload || !strings.Contains(err.Error(), "没有找到未签名 IPA") {
		t.Fatalf("missing ipa asset error = %v", err)
	}

	a.releaseAPIURL = server.URL + "/releases/error"
	if _, _, _, err := a.resolveIPA("", "", ""); err == nil || exitCode(err) != exitDownload || !strings.Contains(err.Error(), "HTTP 403") {
		t.Fatalf("api error = %v", err)
	}
}

func TestResolveIPALatestRejectsDigestMismatch(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.3",
				Assets: []githubReleaseAsset{
					{
						Name:               "SodaClean-unsigned.ipa",
						BrowserDownloadURL: "http://" + r.Host + "/download/SodaClean-unsigned.ipa",
						Digest:             "sha256:" + strings.Repeat("0", 64),
					},
				},
			})
		default:
			_, _ = w.Write([]byte("tampered"))
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	if _, _, _, err := a.resolveIPA("", "", ""); err == nil || exitCode(err) != exitDownload || !strings.Contains(err.Error(), "SHA256 校验失败") {
		t.Fatalf("digest mismatch error = %v", err)
	}
	if _, err := os.Stat(filepath.Join(a.dataRoot, "downloads", "ipa", "SodaClean-unsigned.ipa")); !os.IsNotExist(err) {
		t.Fatalf("tampered IPA must not be kept: %v", err)
	}
}

func TestResolveIPALatestHonorsExplicitSHA256(t *testing.T) {
	payload := []byte("explicit-sha-ipa")
	sum := sha256Hex(payload)
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.3",
				Assets: []githubReleaseAsset{
					{
						Name:               "SodaClean-unsigned.ipa",
						BrowserDownloadURL: "http://" + r.Host + "/download/SodaClean-unsigned.ipa",
						Digest:             sum,
					},
				},
			})
		case "/download/SodaClean-unsigned.ipa":
			_, _ = w.Write(payload)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	a, _, _ := newTestInstaller(t, newFakeRunner())
	a.releaseAPIURL = server.URL + "/releases/latest"
	if _, _, gotSHA, err := a.resolveIPA("", "", sum); err != nil || gotSHA != sum {
		t.Fatalf("matching explicit sha failed: sha=%q err=%v", gotSHA, err)
	}
	if _, _, _, err := a.resolveIPA("", "", strings.Repeat("b", 64)); err == nil || exitCode(err) != exitDownload || !strings.Contains(err.Error(), "--sha256 不匹配") {
		t.Fatalf("mismatched explicit sha error = %v", err)
	}
}

func TestInstallWithoutIPAArgumentsUsesLatestRelease(t *testing.T) {
	payload := []byte("install-latest-release-ipa")
	sum := sha256Hex(payload)
	var server *httptest.Server
	server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/releases/latest":
			_ = json.NewEncoder(w).Encode(githubRelease{
				TagName: "v1.2.3",
				Assets: []githubReleaseAsset{
					{
						Name:               "SodaClean-unsigned.ipa",
						BrowserDownloadURL: "http://" + r.Host + "/download/SodaClean-unsigned.ipa",
						Digest:             sum,
					},
				},
			})
		case "/download/SodaClean-unsigned.ipa":
			_, _ = w.Write(payload)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	runner := newFakeRunner()
	runner.outputs[argsKey("account", "list")] = "  * user@example.com\n"
	a, out, _ := newTestInstaller(t, runner)
	a.releaseAPIURL = server.URL + "/releases/latest"
	installFakeCider(t, a, "bin")
	if code, err := a.Execute([]string{"install", "--udid", testUDID}); code != 0 || err != nil {
		t.Fatalf("install latest = %d, %v\n%s", code, err, out.String())
	}
	ipaPath := filepath.Join(a.dataRoot, "downloads", "ipa", "SodaClean-unsigned.ipa")
	lastSign := runner.runs()[len(runner.runs())-1]
	wantSign := []string{"sign", ipaPath, "--apple-id", "--install", "--refresh", "-u", testUDID}
	if strings.Join(lastSign, " ") != strings.Join(wantSign, " ") {
		t.Fatalf("sign args = %v, want %v", lastSign, wantSign)
	}
	st, err := a.loadState()
	if err != nil {
		t.Fatal(err)
	}
	if st.SourceIPA != ipaPath || st.SourceURL != server.URL+"/download/SodaClean-unsigned.ipa" || st.SourceSHA256 != sum {
		t.Fatalf("unexpected state source: %+v", st)
	}
}
