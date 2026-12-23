// Author: by zt

package main

import (
	"strings"
	"time"

	"github.com/egoist/mygo/ui"
)

func (a *app) view(c *ui.Context) {
	t := c.Theme()
	if a.loginPending {
		c.After(2 * time.Second)
	}
	a.pollLogin(c.Now())
	ui.Column(c).Fill().Children(func() {
		a.header(c, t)
		ui.Divider(c)
		ui.Scroll(c).Grow(1).Children(func() {
			ui.Column(c).Padding(20).Gap(16).Children(func() {
				a.steps(c, t)
				a.componentSection(c, t)
				a.dependencySection(c, t)
				a.deviceSection(c, t)
				a.accountSection(c, t)
				a.actionSection(c, t)
			})
		})
		ui.Divider(c)
		a.footer(c, t)
	})
	a.errorDialog(c)
	a.dependencyDialog(c)
}

func (a *app) header(c *ui.Context, t *ui.Theme) {
	ui.Row(c).Padding(20).Gap(14).AlignItems(ui.Center).Children(func() {
		ui.Box(c).Size(44, 44).Radius(12).Center().Background(t.Accent).Children(func() {
			ui.Text(c, "iOS").Bold().FontSize(15).TextColor(t.AccentText)
		})
		ui.Column(c).Gap(4).Grow(1).Children(func() {
			ui.Text(c, "iOS 设备管理").Bold().FontSize(22)
			ui.Text(c, "首次使用或新增设备时运行。已保存的登录状态会自动复用。").
				FontSize(13).TextColor(t.TextMuted).Wrap()
			if reminder := a.reminderText(); reminder != "" {
				ui.Text(c, reminder).FontSize(12).TextColor(t.Warning)
			}
		})
		if a.isBusy() {
			ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
				ui.Spinner(c).Label("正在处理")
				ui.Text(c, "正在处理").FontSize(12).TextColor(t.TextMuted)
			})
		}
	})
}

func (a *app) steps(c *ui.Context, t *ui.Theme) {
	rows := a.deviceRows()
	hasConnected := false
	for _, row := range rows {
		if row.Connected {
			hasConnected = true
			break
		}
	}
	selectedInstalled := false
	if selected := a.selectedRow(); selected != nil && selected.Connected && selected.InstallState == installStateInstalled {
		selectedInstalled = true
	}
	ui.Row(c).Gap(18).AlignItems(ui.Center).Children(func() {
		stepBadge(c, t, "1", "连接设备", hasConnected)
		stepBadge(c, t, "2", "登录 Apple ID", a.isLoggedIn())
		stepBadge(c, t, "3", "安装", selectedInstalled)
	})
}

func stepBadge(c *ui.Context, t *ui.Theme, index, title string, done bool) {
	ui.Row(c).Gap(6).AlignItems(ui.Center).Children(func() {
		background := t.Border
		textColor := t.TextMuted
		label := index
		if done {
			background = t.Accent
			textColor = t.AccentText
			label = "✓"
		}
		ui.Box(c).Size(22, 22).Radius(11).Center().Background(background).Children(func() {
			ui.Text(c, label).Bold().FontSize(11).TextColor(textColor)
		})
		color := t.TextMuted
		if done {
			color = t.Text
		}
		ui.Text(c, title).FontSize(12).TextColor(color)
	})
}

func sectionCard(c *ui.Context, t *ui.Theme, title string, headerRight func(), body func()) {
	ui.Column(c).Gap(10).Padding(14).Radius(10).Background(t.Surface).Border(1, t.Border).Children(func() {
		ui.Row(c).AlignItems(ui.Center).Gap(8).Children(func() {
			ui.Text(c, title).Bold().FontSize(15)
			ui.Spacer(c)
			if headerRight != nil {
				headerRight()
			}
		})
		body()
	})
}

func (a *app) componentSection(c *ui.Context, t *ui.Theme) {
	sectionCard(c, t, "组件状态", func() {
		ui.Button(c, "重新检查").Disabled(a.isBusy()).OnClick(a.refreshAsync)
	}, func() {
		ui.Row(c).AlignItems(ui.Center).Children(func() {
			ui.Text(c, "签名组件").FontSize(13).TextColor(t.TextMuted)
			ui.Spacer(c)
			if a.ciderAvailable() {
				ui.Text(c, "已就绪").FontSize(13).TextColor(t.Success)
			} else {
				ui.Text(c, "未就绪").FontSize(13).TextColor(t.Warning)
			}
		})
		var setupErr string
		if a.doctor != nil {
			setupErr = a.sanitizeVisible(a.doctor.Cider.Error)
		}
		if setupErr != "" {
			ui.Text(c, setupErr).FontSize(12).TextColor(t.TextMuted).Selectable().Wrap()
		}
		if !a.ciderAvailable() {
			ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
				button := ui.Button(c, "下载并校验签名组件").Disabled(a.isBusy())
				button.OnClick(a.prepareComponentAsync)
				if a.isPreparing {
					ui.Spinner(c).Label("正在下载签名组件")
				}
			})
		}
	})
}

func dependencyButtonLabel(dep dependencyStatus) string {
	if dep.Action == "start-service" {
		return "启动服务"
	}
	switch dep.ID {
	case "vc-runtime":
		return "安装运行库"
	case "apple-devices":
		return "安装设备驱动"
	default:
		return "安装"
	}
}

func (a *app) dependencySection(c *ui.Context, t *ui.Theme) {
	if a.doctor == nil || len(a.doctor.Dependencies) == 0 {
		return
	}
	sectionCard(c, t, "环境依赖", nil, func() {
		for _, dep := range a.doctor.Dependencies {
			dep := dep
			ui.Column(c).Gap(4).Padding(10).Radius(8).Background(t.Background).Border(1, t.Border).Children(func() {
				ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
					ui.Text(c, a.sanitizeVisible(dep.Title)).Bold().FontSize(13)
					ui.Text(c, dependencyStatusText(dep)).FontSize(12).TextColor(dependencyStatusColor(dep, t))
					ui.Spacer(c)
					if a.isInstallingDep && a.installingDepID == dep.ID {
						ui.Spinner(c).Label("正在处理依赖")
						ui.Text(c, "正在处理").FontSize(12).TextColor(t.TextMuted)
					} else if !dep.Ready && dep.CanAutoInstall && dep.Action != "" && dep.Action != "none" {
						ui.Button(c, dependencyButtonLabel(dep)).Disabled(a.isBusy()).OnClick(func() {
							a.confirmDependencyAction(dep)
						})
					}
				})
				if dep.Detail != "" {
					ui.Text(c, a.sanitizeVisible(dep.Detail)).FontSize(12).TextColor(t.TextMuted).Wrap()
				}
				if dep.Hint != "" {
					ui.Text(c, a.sanitizeVisible(dep.Hint)).FontSize(11).TextColor(t.TextMuted).Wrap()
				}
			})
		}
	})
}

func dependencyStatusText(dep dependencyStatus) string {
	if dep.Ready {
		return "已就绪"
	}
	switch dep.Status {
	case "stopped":
		return "未运行"
	case "missing":
		return "缺失"
	default:
		return "未知"
	}
}

func dependencyStatusColor(dep dependencyStatus, t *ui.Theme) ui.Color {
	if dep.Ready {
		return t.Success
	}
	return t.Warning
}

func (a *app) deviceSection(c *ui.Context, t *ui.Theme) {
	sectionCard(c, t, "设备", func() {
		ui.Button(c, "刷新设备").Disabled(a.isBusy()).OnClick(a.refreshAsync)
	}, func() {
		if a.doctor != nil && a.doctor.DeviceError != "" {
			ui.Text(c, "设备枚举失败："+a.sanitizeVisible(a.doctor.DeviceError)).
				FontSize(12).TextColor(t.Warning).Selectable().Wrap()
		}
		rows := a.deviceRows()
		if len(rows) == 0 {
			ui.Text(c, "未发现设备。请用数据线连接 iPhone，解锁并点“信任此电脑”。").
				FontSize(13).TextColor(t.TextMuted).Wrap()
			if a.doctor != nil && a.doctor.DriverHint != "" {
				ui.Text(c, a.sanitizeVisible(a.doctor.DriverHint)).FontSize(12).TextColor(t.TextMuted).Wrap()
			}
			return
		}
		for _, row := range rows {
			row := row
			selected := a.selectedUDID == row.UDID
			borderColor := t.Border
			background := t.Surface
			if selected {
				borderColor = t.Accent
				background = t.SurfacePressed
			}
			ui.Row(c).Gap(10).Padding(10).Radius(8).Background(background).Border(1, borderColor).
				AlignItems(ui.Start).OnClick(func() {
				a.selectDevice(row.UDID)
			}).Children(func() {
				radio := ui.Box(c).Size(18, 18).Radius(9).Center().Background(t.Surface).Border(2, t.Border)
				if selected {
					radio = radio.BorderColor(t.Accent)
				}
				radio.Children(func() {
					if selected {
						ui.Box(c).Size(8, 8).Radius(4).Background(t.Accent)
					}
				})
				ui.Column(c).Gap(3).Grow(1).Children(func() {
					ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
						ui.Text(c, row.Name).Bold().FontSize(14)
						if row.Connected {
							ui.Text(c, "已连接").FontSize(12).TextColor(t.Success)
						} else {
							ui.Text(c, "离线").FontSize(12).TextColor(t.TextMuted)
						}
					})
					ui.Text(c, row.UDID).FontSize(11).TextColor(t.TextMuted).Selectable()
					statusText := "本机无安装记录"
					statusColor := t.TextMuted
					if row.Connected {
						switch row.InstallState {
						case installStateInstalled:
							if row.Record != nil {
								record := *row.Record
								statusText = expiryText(record, a.now())
								if record.isExpired(a.now()) {
									statusColor = t.Danger
								}
							} else {
								statusText = installStateLabel(row.InstallState)
							}
						default:
							statusText = installStateLabel(row.InstallState)
							if row.InstallState == installStateNotInstalled {
								statusColor = t.Warning
							}
						}
					} else if row.Record != nil {
						record := *row.Record
						statusText = expiryText(record, a.now())
						if record.isExpired(a.now()) {
							statusColor = t.Danger
						}
					}
					ui.Text(c, statusText).FontSize(12).TextColor(statusColor)
				})
				if row.Record != nil {
					udid := row.UDID
					disabled := !row.Connected || a.isBusy()
					ui.Button(c, "续签").Disabled(disabled).Label("续签 " + row.UDID).OnClick(func() {
						a.refreshSignatureAsync(udid)
					})
				}
			})
		}
	})
}

func (a *app) accountSection(c *ui.Context, t *ui.Theme) {
	sectionCard(c, t, "Apple ID", func() {
		if a.isLoggedIn() {
			ui.Text(c, "已登录").FontSize(12).TextColor(t.Success)
		} else if a.doctor != nil && a.doctor.AccountError != "" {
			ui.Text(c, "读取失败").FontSize(12).TextColor(t.Warning)
		} else {
			ui.Text(c, "未登录").FontSize(12).TextColor(t.Warning)
		}
	}, func() {
		if a.isLoggedIn() {
			if appleID := a.loggedInAppleID(); appleID != "" {
				ui.Row(c).Gap(6).AlignItems(ui.Center).Children(func() {
					ui.Text(c, "当前 Apple ID：").FontSize(13).TextColor(t.TextMuted)
					ui.Text(c, appleID).Bold().FontSize(14).TextColor(t.Text).Selectable()
				})
			} else {
				ui.Text(c, "已登录 Apple ID").FontSize(13).TextColor(t.Text)
			}
			ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
				ui.Button(c, "检查登录状态").Disabled(a.isBusy()).OnClick(a.checkLoginAsync)
				ui.Button(c, "退出登录").Disabled(a.isBusy()).OnClick(a.logoutAsync)
				if a.isLoggingOut {
					ui.Spinner(c).Label("正在退出登录")
					ui.Text(c, "正在退出登录").FontSize(12).TextColor(t.TextMuted)
				}
			})
		} else {
			if a.doctor != nil && a.doctor.AccountError != "" {
				ui.Text(c, "读取失败："+a.sanitizeVisible(a.doctor.AccountError)).
					FontSize(12).TextColor(t.Warning).Selectable().Wrap()
			}
			input := ui.TextInput(c, &a.settings.AppleID).
				Placeholder("Apple ID 邮箱（可选）").
				Label("Apple ID 邮箱（可选）")
			if input.Changed() {
				a.persistSettings()
			}
			ui.Row(c).Gap(8).AlignItems(ui.Center).Children(func() {
				ui.Button(c, "打开登录窗口").Disabled(a.isBusy()).OnClick(a.openLoginAsync)
				ui.Button(c, "检查登录状态").Disabled(a.isBusy()).OnClick(a.checkLoginAsync)
				if a.loginPending {
					ui.Spinner(c).Label("等待登录")
					ui.Text(c, "等待完成登录").FontSize(12).TextColor(t.TextMuted)
				}
			})
		}
		ui.Text(c, "仅支持一个 Apple ID 账号；密码和验证码只在打开的登录窗口中输入，不会保存在本应用。").
			FontSize(11).TextColor(t.TextMuted).Wrap()
	})
}

func (a *app) actionSection(c *ui.Context, t *ui.Theme) {
	ui.Row(c).Gap(12).AlignItems(ui.Center).Children(func() {
		if selected := a.selectedRow(); selected != nil && selected.Record != nil {
			udid := selected.UDID
			disabled := !selected.Connected || a.isBusy()
			ui.Button(c, "续签选中设备").Disabled(disabled).OnClick(func() {
				a.refreshSignatureAsync(udid)
			})
		}
		ui.Button(c, "刷新状态").Disabled(a.isBusy()).OnClick(a.refreshAsync)
		ui.Spacer(c)
		ui.Text(c, a.sanitizeVisible(a.statusText)).FontSize(12).TextColor(t.TextMuted)
	})
}

func (a *app) footer(c *ui.Context, t *ui.Theme) {
	ui.Row(c).Padding(14).Gap(12).AlignItems(ui.Center).Background(t.Surface).Children(func() {
		ui.PrimaryButton(c, "安装到选中设备").Disabled(!a.canInstall()).OnClick(a.installSelectedAsync)
		if a.isInstalling {
			ui.Spinner(c).Label("正在安装")
		}
		ui.Text(c, "签名约 7 天有效，到期前可在此续签。").FontSize(12).TextColor(t.TextMuted).SingleLine()
		ui.Spacer(c)
		ui.Button(c, "稍后").OnClick(a.closeWindow)
		ui.PrimaryButton(c, "完成").OnClick(a.closeWindow)
	})
}

func (a *app) errorDialog(c *ui.Context) {
	if !a.errorOpen {
		return
	}
	ui.AlertDialog(c, &a.errorOpen, "提示", a.sanitizeVisible(a.errorMessage), "好")
	if !a.errorOpen {
		a.errorMessage = ""
	}
}

func (a *app) dependencyDialog(c *ui.Context) {
	if !a.confirmDepOpen || a.confirmDep == nil {
		return
	}
	dep := *a.confirmDep
	title := "确认安装 " + a.sanitizeVisible(dep.Title)
	confirmLabel := "确认安装"
	consequence := "将从 Microsoft 官方地址下载并运行安装程序，需要 Windows 管理员授权（UAC）。"
	switch dep.Action {
	case "start-service":
		title = "确认启动 " + a.sanitizeVisible(dep.Title)
		confirmLabel = "确认启动"
		consequence = "将请求 Windows 管理员授权（UAC）并启动 Apple Mobile Device Service。"
	default:
		if dep.ID == "apple-devices" {
			consequence = "将尝试通过 winget 安装 Microsoft Store 的 Apple Devices；winget 不可用时打开 Microsoft Store 页面，由你确认安装。"
		}
	}
	parts := []string{}
	if dep.Detail != "" {
		parts = append(parts, a.sanitizeVisible(dep.Detail))
	}
	if dep.Hint != "" {
		parts = append(parts, a.sanitizeVisible(dep.Hint))
	}
	parts = append(parts, consequence, "仅在点击“"+confirmLabel+"”后执行。")
	message := strings.Join(parts, "\n")
	choice := ui.AlertDialogWith(c, &a.confirmDepOpen, title, message,
		ui.AlertButton{Label: "取消"},
		ui.AlertButton{Label: confirmLabel, Destructive: true},
	)
	if choice == 1 {
		a.confirmDep = nil
		a.startDependencyAsync(dep)
		a.requestFrame()
	} else if !a.confirmDepOpen || choice == 0 || choice == ui.AlertDismissed {
		a.confirmDep = nil
	}
}
