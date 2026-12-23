// Author: by zt

package main

import (
	"fmt"
	"strings"
)

// windowsLoginScript builds a batch script that runs the CLI login command in
// an interactive console. The script contains only the CLI path and the
// optional Apple ID email; passwords and verification codes are never passed
// to this builder and are typed by the user in the opened console.
func windowsLoginScript(cliPath, email string) (string, error) {
	quotedCLI, err := batchQuoted(cliPath)
	if err != nil {
		return "", err
	}
	args := loginArguments(email)
	var command strings.Builder
	command.WriteString(quotedCLI)
	for _, arg := range args {
		command.WriteByte(' ')
		quoted, quoteErr := batchQuoted(arg)
		if quoteErr != nil {
			return "", quoteErr
		}
		command.WriteString(quoted)
	}
	return fmt.Sprintf(`@echo off
chcp 65001 >nul
title SodaClean Apple ID Login
%s
echo.
echo 登录流程结束后，回到苏打清理点击“检查登录状态”。
echo 按任意键关闭此窗口...
pause >nul
`, command.String()), nil
}

func batchQuoted(value string) (string, error) {
	if strings.ContainsAny(value, "\"\r\n") {
		return "", fmt.Errorf("登录参数包含不支持的字符")
	}
	escaped := strings.ReplaceAll(value, "%", "%%")
	return `"` + escaped + `"`, nil
}

func shellQuote(value string) string {
	return "'" + strings.ReplaceAll(value, "'", "'\\''") + "'"
}

func unixLoginScript(cliPath, email string) string {
	args := loginArguments(email)
	quoted := make([]string, 0, len(args)+1)
	quoted = append(quoted, shellQuote(cliPath))
	for _, arg := range args {
		quoted = append(quoted, shellQuote(arg))
	}
	return fmt.Sprintf(`#!/bin/zsh
%s
echo
echo %s
echo %s
read -k 1
echo
`, strings.Join(quoted, " "),
		shellQuote("登录流程结束后，回到苏打清理点击“检查登录状态”。"),
		shellQuote("按任意键关闭此窗口..."))
}
