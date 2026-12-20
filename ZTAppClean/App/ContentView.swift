//
//  ContentView.swift
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = CleanerViewModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAppPicker = false
    @State private var showCandidates = false
    @State private var showConfirmClean = false
    @State private var pendingExport: DirectoryNode?
    @State private var pendingQuickDelete: QuickDeleteTarget?
    @State private var pendingTreeDelete: TreeDeleteSelection?

    var body: some View {
        NavigationStack {
            Form {
                connectionSection
                ServerStatusSection(server: viewModel.commandServer)
                targetSection
                deletionStatsSection

                if let scan = viewModel.scan {
                    summarySection(scan)
                    candidatesSection(scan)
                    actionsSection
                    directorySection
                } else {
                    Section {
                        Text(L10n.text("连接设备后枚举容器或输入目标路径，点击“授权并扫描”开始只读盘点。"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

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
            .navigationTitle("ZTAppClean")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    viewModel.handleAppBecameActive()
                }
            }
            .sheet(isPresented: $showAppPicker) {
                AppPickerView(containers: viewModel.containers,
                              sizesStore: viewModel.containerSizesStore,
                              deletionStats: viewModel.deletionStatsByContainer) { container in
                    viewModel.selectContainer(container)
                }
            }
            .sheet(isPresented: $showCandidates) {
                candidatesSheet
            }
            .sheet(item: $viewModel.previewItem, onDismiss: {
                viewModel.cleanupPreviewCache()
            }) { item in
                FilePreviewSheet(item: item) {
                    viewModel.cleanupPreviewCache()
                }
            }
            .sheet(item: $viewModel.shareItem) { item in
                ActivityView(items: [item.url])
            }
            .alert(pendingQuickDelete?.title ?? "", isPresented: quickDeleteBinding, presenting: pendingQuickDelete) { target in
                Button(L10n.text("取消"), role: .cancel) {}
                Button(target.isSystemApp ? L10n.text("仍要删除（高风险）") : L10n.text("快速删除"), role: .destructive) {
                    switch target.content {
                    case .directory(let node):
                        Task { await viewModel.quickDeleteDirectory(node) }
                    case .file(let entry):
                        Task { await viewModel.quickDeleteFile(entry) }
                    }
                }
            } message: { target in
                Text(target.message)
            }
            .alert(cleanConfirmTitle, isPresented: $showConfirmClean) {
                Button(L10n.text("取消"), role: .cancel) {}
                Button(viewModel.isSystemContainerSelected ? L10n.text("仍要清理（高风险）") : L10n.text("清理"), role: .destructive) {
                    Task { await viewModel.deleteSelectedTreeItems() }
                }
            } message: {
                Text(cleanConfirmMessage)
            }
            .alert(L10n.text("导出目录内容？"), isPresented: exportConfirmBinding) {
                Button(L10n.text("取消"), role: .cancel) { pendingExport = nil }
                Button(L10n.text("导出")) {
                    let node = pendingExport
                    pendingExport = nil
                    if let node {
                        Task { await viewModel.exportCandidate(node) }
                    }
                }
            } message: {
                if let node = pendingExport {
                    Text(L10n.format("仅复制 %@（%@）到本应用的 Documents/Exports，不修改原数据。", node.relativePath, CleanerViewModel.formatBytes(node.bytes)))
                }
            }
            .alert(L10n.text("提示"), isPresented: errorBinding) {
                Button(L10n.text("好"), role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
        }
    }

    private var quickDeleteBinding: Binding<Bool> {
        Binding(
            get: { pendingQuickDelete != nil },
            set: { if !$0 { pendingQuickDelete = nil } }
        )
    }

    private var treeDeleteBinding: Binding<Bool> {
        Binding(
            get: { pendingTreeDelete != nil },
            set: { if !$0 { pendingTreeDelete = nil } }
        )
    }

    private var exportConfirmBinding: Binding<Bool> {
        Binding(
            get: { pendingExport != nil },
            set: { if !$0 { pendingExport = nil } }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private var systemAppRiskWarning: String {
        L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。")
    }

    private var systemAppWarningBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(systemAppRiskWarning)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private var cleanConfirmTitle: String {
        if viewModel.isSystemContainerSelected {
            return L10n.text("高风险操作：确认清理系统应用？")
        }
        let count = viewModel.selectedTreeSelection.count
        return count > 0 ? L10n.format("确认批量删除选中的 %ld 项？", count) : L10n.text("确认清理选中项？")
    }

    private var cleanConfirmMessage: String {
        let base = viewModel.selectedTreeSelection.message
        return viewModel.isSystemContainerSelected ? systemAppRiskWarning + "\n\n" + base : base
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
                    Task {
                        if await viewModel.discoverContainers(),
                           !viewModel.targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            await viewModel.scanTarget()
                        }
                    }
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

    private var targetSection: some View {
        Section(L10n.text("目标容器")) {
            TextField("/private/var/mobile/Containers/Data/Application/...", text: $viewModel.targetPath)
                .font(.footnote.monospaced())
                .disableAutocorrection(true)
                .textInputAutocapitalization(.never)
                .onSubmit {
                    Task { await viewModel.scanTarget() }
                }

            if viewModel.isSystemContainerSelected {
                systemAppWarningBanner
            }

            HStack {
                Button {
                    showAppPicker = true
                } label: {
                    Label(L10n.text("选择应用"), systemImage: "list.bullet")
                }
                .disabled(viewModel.isBusy || viewModel.containers.isEmpty)

                Spacer()

                Button {
                    Task { await viewModel.scanTarget() }
                } label: {
                    Label(L10n.text("授权并扫描"), systemImage: "magnifyingglass")
                }
                .disabled(viewModel.isBusy)
            }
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

    private func summarySection(_ scan: ScanSummary) -> some View {
        Section(L10n.text("扫描概览")) {
            summaryRow(L10n.text("根目录"), scan.root, mono: true)
            summaryRow(L10n.text("总占用"), CleanerViewModel.formatBytes(scan.totalBytes))
            summaryRow(L10n.text("文件 / 目录"), "\(scan.fileCount) / \(scan.dirCount)")
            summaryRow(L10n.text("可删除项"), L10n.format("%ld 个，%@", scan.candidates.count, CleanerViewModel.formatBytes(scan.cleanableBytes)))
            if scan.protectedFiles > 0 {
                summaryRow(L10n.text("数据库文件"), L10n.format("%ld 个（随目录一起删除）", scan.protectedFiles))
            }
            if scan.truncated {
                Text(L10n.text("扫描已截断：超过深度或数量上限"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if scan.errorCount > 0 {
                Text(L10n.format("部分目录不可读或 stat 失败：%ld 个", scan.errorCount))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text(L10n.format("耗时 %.2f 秒", scan.elapsed))
                .font(.caption2)
                .foregroundStyle(.secondary)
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

    private var cleanupRuleText: String {
        "仅列出目录名（不区分大小写）匹配以下白名单的目录：caches、cache、tmp、temp、logs、log、.cache、.tmp。沙盒固定目录（Documents / Library / tmp / SystemData）本身不会列入；匹配目录内的子目录与文件会随该目录一起清理，不重复统计。"
    }

    private func candidatesSection(_ scan: ScanSummary) -> some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.format("共 %ld 项，%@", scan.candidates.count, CleanerViewModel.formatBytes(scan.cleanableBytes)))
                        .font(.footnote)
                    let selection = viewModel.selectedTreeSelection
                    if !selection.isEmpty {
                        Text(L10n.format("已选 %ld 个，%@", selection.count, CleanerViewModel.formatBytes(selection.totalBytes)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    showCandidates = true
                } label: {
                    Label(L10n.text("打开可删除项"), systemImage: "list.bullet.rectangle")
                }
                .font(.footnote)
                .disabled(viewModel.isBusy)
            }
        } header: {
            Text(L10n.text("可删除项"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if viewModel.isSystemContainerSelected {
                    Text(systemAppRiskWarning)
                        .foregroundStyle(.red)
                }
                Text(L10n.text(cleanupRuleText))
            }
        }
    }

    private var candidatesSheet: some View {
        let candidates = viewModel.scan?.candidates ?? []
        let candidatePaths = Set(candidates.map(\.path))
        let selection = viewModel.selectedTreeSelection
        return NavigationStack {
            Form {
                if viewModel.isSystemContainerSelected {
                    Section {
                        systemAppWarningBanner
                    }
                }

                Section(L10n.text("规则")) {
                    Text(L10n.text("仅列出目录名（不区分大小写）匹配以下白名单的目录："))
                        .font(.footnote)
                    Text(verbatim: "caches, cache, tmp, temp, logs, log, .cache, .tmp")
                        .font(.caption.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                    Text(L10n.text("沙盒固定目录（Documents / Library / tmp / SystemData）本身不会列入；匹配目录内的子目录与文件会随该目录一起清理，不重复统计。删除前请先备份，导出仅复制，不修改原文件。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if viewModel.directoryTreeRows.isEmpty {
                        Text(L10n.text("未发现目录"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 12) {
                            Button(viewModel.allTreeCandidatesSelected ? L10n.text("取消全选") : L10n.text("全选")) {
                                viewModel.toggleSelectAllTreeCandidates()
                            }
                            .font(.footnote)
                            .disabled(candidates.isEmpty || viewModel.isBusy)
                            Button(L10n.text("清除选择")) {
                                viewModel.clearTreeSelection()
                            }
                            .font(.footnote)
                            .disabled(selection.isEmpty || viewModel.isBusy)
                            Spacer()
                        }
                        if !selection.isEmpty {
                            Text(L10n.format("已选 %ld 项（目录 %ld，文件 %ld），%@",
                                             selection.count,
                                             selection.directories.count,
                                             selection.files.count,
                                             CleanerViewModel.formatBytes(selection.totalBytes)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(viewModel.directoryTreeRows) { row in
                            DirectoryTreeRowView(
                                row: row,
                                expanded: viewModel.expandedTreeDirectories.contains(row.id),
                                isLoadingPreview: viewModel.previewLoadingPath == row.id,
                                canQuickDelete: false,
                                isSelected: viewModel.isTreeRowSelected(row),
                                isSelectable: viewModel.canSelectTreeRow(row),
                                onToggleSelection: {
                                    viewModel.toggleTreeSelection(row.id)
                                },
                                onToggleDirectory: { viewModel.toggleTreeDirectory($0) },
                                onPreviewFile: { entry in
                                    Task { await viewModel.previewFile(entry) }
                                },
                                onQuickDeleteDirectory: { _ in },
                                onQuickDeleteFile: { _ in },
                                onExportDirectory: exportHandler(for: row, candidatePaths: candidatePaths)
                            )
                        }
                    }
                } header: {
                    Text(L10n.text("目录与文件"))
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if !candidates.isEmpty {
                            Text(L10n.format("共 %ld 个可删除项", candidates.count))
                        }
                        Text(L10n.text("点击目录展开或折叠，展开后可勾选子目录和文件；选中后点击底部“批量删除”即可删除选中项（沙盒固定目录本身不可删除）。点击文件可预览，删除前请确认已完成备份。"))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L10n.text("可删除项"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("关闭")) {
                        showCandidates = false
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                sheetDeleteBar(selection: selection)
            }
            .alert(batchDeleteTitle(pendingTreeDelete),
                   isPresented: treeDeleteBinding,
                   presenting: pendingTreeDelete) { selection in
                Button(L10n.text("取消"), role: .cancel) {}
                Button(viewModel.isSystemContainerSelected ? L10n.text("仍要删除（高风险）") : L10n.text("批量删除"), role: .destructive) {
                    Task { await viewModel.deleteSelectedTreeItems() }
                }
            } message: { selection in
                Text(batchDeleteMessage(selection))
            }
        }
    }

    private func exportHandler(for row: DirectoryTreeRow, candidatePaths: Set<String>) -> ((DirectoryNode) -> Void)? {
        guard candidatePaths.contains(row.id) else { return nil }
        return { node in
            pendingExport = node
        }
    }

    private func batchDeleteTitle(_ selection: TreeDeleteSelection?) -> String {
        guard let selection else { return "" }
        return viewModel.isSystemContainerSelected
            ? L10n.text("高风险操作：确认删除系统应用内容？")
            : L10n.format("确认批量删除选中的 %ld 项？", selection.count)
    }

    private func batchDeleteMessage(_ selection: TreeDeleteSelection) -> String {
        let base = selection.message
        return viewModel.isSystemContainerSelected ? systemAppRiskWarning + "\n\n" + base : base
    }

    private func sheetDeleteBar(selection: TreeDeleteSelection) -> some View {
        HStack {
            Button(role: .destructive) {
                pendingTreeDelete = viewModel.selectedTreeSelection
            } label: {
                Label(selection.isEmpty ? L10n.text("批量删除") : L10n.format("批量删除选中项（%ld）", selection.count),
                      systemImage: "trash")
                    .font(.footnote.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(selection.isEmpty || viewModel.isBusy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var actionsSection: some View {
        Section(L10n.text("清理操作")) {
            if viewModel.isSystemContainerSelected {
                systemAppWarningBanner
            }

            Button(role: .destructive) {
                showConfirmClean = true
            } label: {
                Label(viewModel.isSystemContainerSelected ? L10n.text("清理选中项（高风险）") : L10n.text("清理选中项"), systemImage: "trash")
            }
            .disabled(viewModel.isBusy || viewModel.selectedTreeSelection.isEmpty)

            Button {
                Task { await viewModel.exportReport() }
            } label: {
                Label(L10n.text("导出扫描报告 (JSON)"), systemImage: "doc.badge.arrow.up")
            }
            .disabled(viewModel.isBusy || viewModel.scan == nil)
        }
    }

    private var directorySection: some View {
        Section {
            if viewModel.directoryTreeRows.isEmpty {
                Text(L10n.text("未发现目录"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.directoryTreeRows) { row in
                    DirectoryTreeRowView(
                        row: row,
                        expanded: viewModel.expandedTreeDirectories.contains(row.id),
                        isLoadingPreview: viewModel.previewLoadingPath == row.id,
                        canQuickDelete: canQuickDelete(row),
                        isSelected: viewModel.isTreeRowSelected(row),
                        isSelectable: viewModel.canSelectTreeRow(row),
                        onToggleSelection: {
                            viewModel.toggleTreeSelection(row.id)
                        },
                        onToggleDirectory: { viewModel.toggleTreeDirectory($0) },
                        onPreviewFile: { entry in
                            Task { await viewModel.previewFile(entry) }
                        },
                        onQuickDeleteDirectory: { node in
                            pendingQuickDelete = QuickDeleteTarget(directory: node, isSystemApp: viewModel.isSystemContainerSelected)
                        },
                        onQuickDeleteFile: { entry in
                            pendingQuickDelete = QuickDeleteTarget(file: entry, isSystemApp: viewModel.isSystemContainerSelected)
                        },
                        onExportDirectory: nil
                    )
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text(L10n.text("目录明细（目录树）"))
                Spacer()
                Button {
                    Task { await viewModel.scanTarget() }
                } label: {
                    Label(L10n.text("刷新"), systemImage: "arrow.clockwise")
                        .font(.footnote)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isBusy || viewModel.targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if viewModel.isSystemContainerSelected {
                    Text(systemAppRiskWarning)
                        .foregroundStyle(.red)
                }
                Text(L10n.text("点击目录展开或折叠，展开后按需加载并显示直接子目录与文件；勾选目录或文件可多选，选中后可批量清理或删除；点击文件可快速查看常见类型内容；目录和文件右侧的垃圾桶按钮可快捷删除（沙盒固定目录本身除外，删除前需确认）。"))
            }
        }
    }

    private func canQuickDelete(_ row: DirectoryTreeRow) -> Bool {
        guard let scan = viewModel.scan else { return false }
        switch row.content {
        case .directory(let node):
            return QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root)
        case .file(let entry):
            return QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root)
        case .status:
            return false
        }
    }
}

private struct LogSection: View {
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

#Preview {
    ContentView()
}
