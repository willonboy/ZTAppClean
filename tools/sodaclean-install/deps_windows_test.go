//go:build windows

// Author: by zt

package main

import (
	"errors"
	"fmt"
	"strings"
	"testing"
)

func TestWindowsDependencyProbeReportsAppleDevicesWhenServiceMissing(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	key := argsKey("query", appleServiceName)
	runner.outputs[key] = "FAILED 1060: 指定的服务未安装。"
	runner.outputErrs[key] = errors.New("exit status 1060")

	statuses := windowsDependencyManager{}.Probe(a)
	var apple *dependencyStatus
	for i := range statuses {
		if statuses[i].Title == "Apple 设备驱动与服务" {
			apple = &statuses[i]
			break
		}
	}
	if apple == nil {
		t.Fatalf("missing apple dependency status: %+v", statuses)
	}
	if apple.ID != depAppleDevices || apple.Status != depStatusMissing || apple.Action != depActionInstall || !apple.CanAutoInstall || apple.Ready {
		t.Fatalf("unexpected missing apple dependency: %+v", apple)
	}
	if !strings.Contains(apple.Hint, "winget") && !strings.Contains(apple.Hint, "Microsoft Store") {
		t.Fatalf("missing install hint: %q", apple.Hint)
	}
}

func TestWindowsDependencyProbeReportsStoppedAndRunningService(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	key := argsKey("query", appleServiceName)
	runner.outputs[key] = "STATE : 1 STOPPED"

	statuses := windowsDependencyManager{}.Probe(a)
	var apple dependencyStatus
	for _, status := range statuses {
		if status.ID == depAppleService || status.ID == depAppleDevices {
			apple = status
		}
	}
	if apple.ID != depAppleService || apple.Status != depStatusStopped || apple.Action != depActionStart || !apple.Installed || apple.Ready {
		t.Fatalf("unexpected stopped service status: %+v", apple)
	}

	runner.outputs[key] = "STATE : 4 RUNNING"
	statuses = windowsDependencyManager{}.Probe(a)
	for _, status := range statuses {
		if status.ID == depAppleService {
			if !status.Ready || status.Status != depStatusOK || status.Action != depActionNone {
				t.Fatalf("unexpected running service status: %+v", status)
			}
			return
		}
	}
	t.Fatalf("running service not reported: %+v", statuses)
}

func TestWindowsStartServiceRejectsMissingDriverAndUACFailure(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	key := argsKey("query", appleServiceName)
	runner.outputs[key] = "FAILED 1060: 指定的服务未安装。"
	runner.outputErrs[key] = errors.New("exit status 1060")
	if err := startAppleService(a, func(string) {}); exitCode(err) != exitDependency || err == nil || !strings.Contains(err.Error(), "Apple Devices") {
		t.Fatalf("expected missing driver error, got code=%d err=%v", exitCode(err), err)
	}

	failing := &powerShellFailRunner{outputs: map[string]string{
		argsKey("query", appleServiceName): "STATE : 1 STOPPED",
	}}
	a.runner = failing
	if err := startAppleService(a, func(string) {}); exitCode(err) != exitDependency || err == nil || !strings.Contains(err.Error(), "管理员授权") {
		t.Fatalf("expected UAC cancellation failure, got code=%d err=%v", exitCode(err), err)
	}
	psCalls := failing.powerShellCalls
	if len(psCalls) == 0 || !strings.Contains(psCalls[0], "-Verb RunAs") || !strings.Contains(psCalls[0], "sc.exe") {
		t.Fatalf("service start must use elevated PowerShell: %v", psCalls)
	}
}

func TestWindowsVCRuntimeSignatureFailureAndElevatedScript(t *testing.T) {
	runner := newFakeRunner()
	a, _, _ := newTestInstaller(t, runner)
	dest := a.dataRoot + `\downloads\vc_redist.x64.exe`
	script := fmt.Sprintf(
		`$s = Get-AuthenticodeSignature -LiteralPath %s; if ($s.Status -ne 'Valid') { Write-Output ('STATUS=' + $s.Status); exit 3 }; $subject = $s.SignerCertificate.Subject; Write-Output ('SUBJECT=' + $subject); if ($subject -notmatch 'O=Microsoft Corporation') { exit 4 }`,
		psQuote(dest),
	)
	key := argsKey("-NoProfile", "-NonInteractive", "-Command", script)
	runner.outputs[key] = "STATUS=HashMismatch"
	runner.outputErrs[key] = errors.New("exit status 3")
	if err := verifyVCRedistSignature(a, dest); exitCode(err) != exitDependency || err == nil || !strings.Contains(err.Error(), "数字签名校验失败") {
		t.Fatalf("expected signature verification failure, got code=%d err=%v", exitCode(err), err)
	}
	elevated := elevatedInstallScript(`C:\Temp\vc_redist.x64.exe`, "/install", "/quiet", "/norestart")
	if !strings.Contains(elevated, "-Verb RunAs") || !strings.Contains(elevated, "/quiet") || !strings.Contains(elevated, "3010") {
		t.Fatalf("unexpected elevated install script: %s", elevated)
	}
}

type powerShellFailRunner struct {
	outputs         map[string]string
	powerShellCalls []string
}

func (r *powerShellFailRunner) Output(name string, args ...string) (string, error) {
	if name == powerShellExecutable {
		r.powerShellCalls = append(r.powerShellCalls, strings.Join(args, " "))
		return "ERROR=The operation was canceled by the user.", errors.New("exit status 1")
	}
	key := argsKey(args...)
	if out, ok := r.outputs[key]; ok {
		return out, nil
	}
	return "", nil
}

func (r *powerShellFailRunner) Run(name string, args ...string) error { return nil }
