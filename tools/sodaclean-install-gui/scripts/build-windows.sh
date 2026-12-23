#!/usr/bin/env bash
# Author: by zt
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
CLI_DIR="$ROOT/tools/sodaclean-install"
GUI_DIR="$ROOT/tools/sodaclean-install-gui"
DIST="${1:-$ROOT/dist}"
BUNDLE="$GUI_DIR/bundle"

if ! command -v go >/dev/null 2>&1; then
  echo "error: Go toolchain is required (GUI module uses Go 1.27.3)" >&2
  exit 1
fi

mkdir -p "$DIST" "$BUNDLE"

echo "Building Windows CLI..."
(
  cd "$CLI_DIR"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-s -w" \
    -o "$BUNDLE/sodaclean-install-windows-amd64.exe" .
)
cp "$BUNDLE/sodaclean-install-windows-amd64.exe" "$DIST/sodaclean-install-windows-amd64.exe"

echo "Generating Windows icon resources..."
ICON="$ROOT/SodaCleanMac/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png"
(
  cd "$GUI_DIR/scripts/winres"
  go run . -icon "$ICON" -out "$GUI_DIR/rsrc_windows_amd64.syso" -arch amd64
)

echo "Building Windows GUI with embedded CLI..."
(
  cd "$GUI_DIR"
  CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath \
    -tags "mygo_nowebview,mygo_noinspector" \
    -ldflags "-s -w -H=windowsgui -X github.com/egoist/mygo.production=1" \
    -o "$DIST/SodaClean-Windows-amd64.exe" .
)

if command -v sha256sum >/dev/null 2>&1; then
  (
    cd "$DIST"
    sha256sum SodaClean-Windows-amd64.exe sodaclean-install-windows-amd64.exe > SHA256SUMS-windows.txt
  )
else
  (
    cd "$DIST"
    shasum -a 256 SodaClean-Windows-amd64.exe sodaclean-install-windows-amd64.exe > SHA256SUMS-windows.txt
  )
fi

ls -lh "$DIST/SodaClean-Windows-amd64.exe" "$DIST/sodaclean-install-windows-amd64.exe"
cat "$DIST/SHA256SUMS-windows.txt"
