//go:build windows

// Author: by zt

package main

import (
	"os/exec"
	"syscall"
)

// configureCommand hides the console window of background CLI commands so a
// GUI build does not flash a console window for every status check.
func configureCommand(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: 0x08000000,
	}
}
