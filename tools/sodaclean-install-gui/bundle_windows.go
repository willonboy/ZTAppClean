//go:build windows

// Author: by zt

package main

import _ "embed"

// embeddedCLI is produced by scripts/build-windows.sh before building the GUI.
//
//go:embed bundle/sodaclean-install-windows-amd64.exe
var embeddedCLI []byte
