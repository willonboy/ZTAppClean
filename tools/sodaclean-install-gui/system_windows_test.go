//go:build windows

// Author: by zt

package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEmbeddedCLIIsWindowsExecutable(t *testing.T) {
	if len(embeddedCLI) < 2 || string(embeddedCLI[:2]) != "MZ" {
		t.Fatalf("embedded CLI is not a Windows executable (len=%d)", len(embeddedCLI))
	}
}

func TestExtractEmbeddedCLIUsesLocalAppDataAndCaches(t *testing.T) {
	local := t.TempDir()
	t.Setenv("LOCALAPPDATA", local)
	sys := &platformSystem{}
	first, err := sys.extractEmbeddedCLI()
	if err != nil {
		t.Fatal(err)
	}
	binDir := filepath.Join(local, "sodaclean-install", "bin")
	if filepath.Dir(first) != binDir || !strings.HasPrefix(filepath.Base(first), "sodaclean-install-") {
		t.Fatalf("unexpected extraction path: %s", first)
	}
	data, err := os.ReadFile(first)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, embeddedCLI) {
		t.Fatal("extracted CLI differs from embedded bytes")
	}
	second, err := sys.extractEmbeddedCLI()
	if err != nil || second != first {
		t.Fatalf("expected cached extraction path %s, got %s (%v)", first, second, err)
	}
}

func TestLocateCLIPrefersOverrideOverEmbedded(t *testing.T) {
	override := filepath.Join(t.TempDir(), "custom-cli.exe")
	if err := os.WriteFile(override, []byte("MZ"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv(cliEnvironmentKey, override)
	got, err := newSystem().LocateCLI()
	if err != nil {
		t.Fatal(err)
	}
	if got != override {
		t.Fatalf("expected override %s, got %s", override, got)
	}

	t.Setenv(cliEnvironmentKey, filepath.Join(t.TempDir(), "missing.exe"))
	if _, err := newSystem().LocateCLI(); err == nil {
		t.Fatal("expected missing override to fail")
	}
}

func TestLocateCLIUsesEmbeddedCLIInsteadOfPath(t *testing.T) {
	local := t.TempDir()
	t.Setenv("LOCALAPPDATA", local)
	t.Setenv(cliEnvironmentKey, "")
	pathDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(pathDir, "sodaclean-install.exe"), []byte("MZ-untrusted"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", pathDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	got, err := newSystem().LocateCLI()
	if err != nil {
		t.Fatal(err)
	}
	wantDir := filepath.Join(local, "sodaclean-install", "bin")
	if filepath.Dir(got) != wantDir {
		t.Fatalf("expected embedded CLI under %s, got %s", wantDir, got)
	}
	data, err := os.ReadFile(got)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(data, embeddedCLI) {
		t.Fatal("LocateCLI must use extracted embedded CLI rather than PATH binary")
	}
}
