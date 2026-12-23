//
//  AdvancedToolsView.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import SwiftUI

struct AdvancedToolsView: View {
    @ObservedObject var viewModel: CleanerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                deletionStatsSection
                connectionSection
                ServerStatusSection(server: viewModel.commandServer)

                if !viewModel.lastResultText.isEmpty {
                    Section(L10n.text("最近操作")) {
                        Text(viewModel.lastResultText)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }

                LogSection(store: viewModel.logStore, isBusy: viewModel.isBusy) {
                    viewModel.clearLogs()
                }
            }
            .navigationTitle(L10n.text("更多工具"))
            .navigationBarTitleDisplayMode(.inline)
            .authorizationPrompts(server: viewModel.commandServer)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.text("关闭")) { dismiss() }
                }
            }
        }
    }

    // MARK: - Sections

    private var connectionSection: some View {
        Section(L10n.text("设备与连接")) {
            if viewModel.autoSetupInProgress {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.format("正在自动连接设备并枚举容器（第 %ld/%ld 次）", viewModel.autoSetupAttempt, AutomaticRetryPolicy.maxAttempts))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.autoSetupFailed {
                Text(L10n.format("已自动尝试 %ld 次仍失败，可手动重试。", AutomaticRetryPolicy.maxAttempts))
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Button {
                    Task { await viewModel.connect() }
                } label: {
                    Label(viewModel.connected ? L10n.text("重新连接 VoiceShortcuts.xpc") : L10n.text("连接 VoiceShortcuts.xpc"),
                          systemImage: "link")
                }
                .disabled(viewModel.isBusy)

                Button {
                    Task { await viewModel.discoverContainers() }
                } label: {
                    Label(L10n.text("枚举已安装应用容器"), systemImage: "square.stack.3d.up")
                }
                .disabled(viewModel.isBusy)
            }

            if !viewModel.identityText.isEmpty {
                Text(viewModel.identityText)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            if !viewModel.discoveryNote.isEmpty {
                Text(viewModel.discoveryNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(viewModel.statusText)
                .font(.caption)
                .foregroundStyle(viewModel.isBusy ? Color.accentColor : Color.secondary)
        }
    }

    private var deletionStatsSection: some View {
        let total = viewModel.totalDeletionStats
        return Section {
            summaryRow(L10n.text("累计清理空间"), CleanerViewModel.formatBytes(total.bytes))
            Text(L10n.format("累计 %ld 次清理 · %ld 个文件 · %ld 个目录", total.operations, total.files, total.directories))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let container = viewModel.selectedContainer {
                let appStats = viewModel.selectedContainerDeletionStats
                summaryRow(L10n.format("当前 App 已清理（%@）", container.displayName),
                           CleanerViewModel.formatBytes(appStats.bytes))
                Text(L10n.format("%ld 次清理 · %ld 个文件 · %ld 个目录", appStats.operations, appStats.files, appStats.directories))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(L10n.text("清理统计"))
        } footer: {
            Text(L10n.text("清理统计仅记录本应用发起的成功删除，并保存在本机；按 App 容器分别累计。"))
        }
    }

    private func summaryRow(_ title: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? .caption.monospaced() : .footnote)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}

struct LogSection: View {
    @ObservedObject var store: LogStore
    let isBusy: Bool
    let onClear: () -> Void

    var body: some View {
        Section {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(store.text.isEmpty ? L10n.text("(暂无日志)") : store.text)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("log-bottom")
                }
                .frame(maxHeight: 180)
                .onChange(of: store.text) { _, _ in
                    proxy.scrollTo("log-bottom", anchor: .bottom)
                }
            }
            Button(L10n.text("清空日志"), action: onClear)
                .font(.footnote)
        } header: {
            HStack {
                Text(L10n.text("运行日志"))
                Spacer()
                if isBusy {
                    ProgressView().controlSize(.small)
                }
            }
        } footer: {
            Text(L10n.text("使用前请完成本机备份；仅用于自己拥有或明确授权的设备。"))
        }
    }
}
