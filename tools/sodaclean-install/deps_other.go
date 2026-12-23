//go:build !windows

// Author: by zt

package main

// platformDependencyManager returns a no-op manager on non-Windows platforms.
// macOS has no VC++ runtime or Apple Mobile Device Service dependency.
func platformDependencyManager() dependencyManager { return silentDependencyManager{} }
