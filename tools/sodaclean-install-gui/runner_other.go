//go:build !windows

// Author: by zt

package main

import "os/exec"

func configureCommand(cmd *exec.Cmd) {}
