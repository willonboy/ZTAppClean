//
//  ServerStatusSection.swift
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

import SwiftUI

struct ServerStatusSection: View {
    @ObservedObject var server: CommandServer

    private var addresses: [String] {
        CommandServer.localIPv4Addresses()
    }

    var body: some View {
        Section(L10n.text("Mac 管理端接入")) {
            HStack {
                Text(L10n.text("监听状态"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: server.isListening ? L10n.format("监听端口 %@", String(server.port)) : server.statusText)
                    .font(.caption.monospaced())
                    .foregroundStyle(server.isListening ? Color.accentColor : Color.secondary)
            }

            if server.isAutoRetrying {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.format("正在自动重试监听（第 %ld/%ld 次）", server.attemptCount, AutomaticRetryPolicy.maxAttempts))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if server.canRetry && !server.isListening {
                Button {
                    server.retry()
                } label: {
                    Label(L10n.text("重试监听"), systemImage: "arrow.clockwise")
                }
            }

            if server.isListening {
                HStack {
                    Text(L10n.text("Bonjour 名称"))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: server.serviceName)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                ForEach(addresses, id: \.self) { ip in
                    HStack {
                        Text(L10n.text("设备地址"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(verbatim: "\(ip):\(server.port)")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                if addresses.isEmpty {
                    Text(L10n.text("未检测到 Wi-Fi 的 IPv4 地址；请在 Mac 管理端点“刷新发现”使用 Bonjour 连接，或确认手机已连接 Wi-Fi。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(L10n.text("已连接客户端"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: "\(server.clientCount)")
                    .font(.caption.monospaced())
            }

            Text(L10n.format("连接方法：保持本页前台运行，并让 iPhone 与 Mac 连接同一 Wi-Fi。Mac 端点击顶部“刷新发现”后直接点击出现的设备连接；也可手动填写上方“设备地址”和端口。监听失败会自动重试最多 %ld 次，仍失败时可点击“重试监听”，或切回前台后自动恢复。首次启动若弹出“本地网络”权限请求，请选择允许；真机上不要使用 127.0.0.1。切后台或退出后授权会失效。", AutomaticRetryPolicy.maxAttempts))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
