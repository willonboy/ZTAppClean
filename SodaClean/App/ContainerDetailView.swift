//
//  ContainerDetailView.swift
//  SodaClean
//
//  Created by zt on 2026/12/21.
//

import SwiftUI

enum BatchDeleteCopy {
    static func title(_ selection: TreeDeleteSelection?, isSystemApp: Bool) -> String {
        if isSystemApp {
            return L10n.text("高风险操作：确认删除系统应用内容？")
        }
        guard let selection else { return L10n.text("确认清理选中项？") }
        return L10n.format("确认批量删除选中的 %ld 项？", selection.count)
    }

    static func message(_ selection: TreeDeleteSelection, isSystemApp: Bool) -> String {
        let base = selection.message
        return isSystemApp ? SystemAppPolicy.riskWarning + "\n\n" + base : base
    }
}

struct SystemAppWarningBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(SystemAppPolicy.riskWarning)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

private struct TreeBuildingOverlay: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(L10n.text("正在整理目录树..."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.text("正在整理目录树..."))
    }
}

private struct TreeBuildingOverlayModifier: ViewModifier {
    let isBuilding: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isBuilding {
                TreeBuildingOverlay()
                    .transition(.opacity.animation(.easeInOut(duration: 0.15)))
                    .zIndex(1)
            }
        }
    }
}

private extension View {
    func treeBuildingOverlay(_ isBuilding: Bool) -> some View {
        modifier(TreeBuildingOverlayModifier(isBuilding: isBuilding))
    }
}

struct ScanSummarySection: View {
    let scan: ScanSummary

    var body: some View {
        Section(L10n.text("扫描概览")) {
            summaryRow(L10n.text("根目录"), scan.root, mono: true)
            summaryRow(L10n.text("总占用"), CleanerViewModel.formatBytes(scan.totalBytes))
            if scan.groupBytes > 0 {
                summaryRow(L10n.text("App Group 数据"), CleanerViewModel.formatBytes(scan.groupBytes))
            }
            summaryRow(L10n.text("文件 / 目录"), "\(scan.fileCount) / \(scan.dirCount)")
            summaryRow(L10n.text("可删除项"), L10n.format("%ld 个，%@", scan.ruleMatches.count, CleanerViewModel.formatBytes(scan.cleanableBytes)))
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
}

struct EntryRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    var showsChevron: Bool = true
    var isDimmed: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .opacity(isDimmed ? 0.5 : 1)
    }
}

struct ContainerDetailView: View {
    @ObservedObject var viewModel: CleanerViewModel
    let container: InstalledContainer

    @State private var pendingQuickDelete: QuickDeleteTarget?
    @State private var pendingTreeDelete: TreeDeleteSelection?

    private var isActiveContainer: Bool {
        Self.normalized(viewModel.targetPath) == Self.normalized(container.path)
            && !Self.normalized(container.path).isEmpty
    }

    private var activeScan: ScanSummary? {
        isActiveContainer ? viewModel.scan : nil
    }

    private var appStats: DeletionStats {
        viewModel.deletionStats(for: container)
    }

    private var treeSelection: TreeDeleteSelection {
        viewModel.selectedTreeSelection
    }

    var body: some View {
        List {
            appHeaderSection
            appStatsSection
            entriesSection
            directorySection
        }
        .listStyle(.insetGrouped)
        .navigationTitle(container.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            viewModel.prepareContainer(container)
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
        .alert(BatchDeleteCopy.title(pendingTreeDelete, isSystemApp: container.isSystemApp),
               isPresented: treeDeleteBinding,
               presenting: pendingTreeDelete) { _ in
            Button(L10n.text("取消"), role: .cancel) {}
            Button(container.isSystemApp ? L10n.text("仍要删除（高风险）") : L10n.text("批量删除"), role: .destructive) {
                Task { await viewModel.deleteSelectedTreeItems() }
            }
        } message: { selection in
            Text(BatchDeleteCopy.message(selection, isSystemApp: container.isSystemApp))
        }
        .treeBuildingOverlay(activeScan != nil
                             && viewModel.isTreeBuilding
                             && !viewModel.directoryTreeRows.isEmpty)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if activeScan != nil, !treeSelection.isEmpty {
                deleteBar(selection: treeSelection)
            }
        }
    }

    // MARK: - Sections

    private var appHeaderSection: some View {
        Section {
            HStack(spacing: 14) {
                AppIconBadge(container: container, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(container.displayName)
                        .font(.title3.weight(.semibold))
                    if !container.identifier.isEmpty {
                        Text(container.identifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.vertical, 4)
            if container.isSystemApp {
                SystemAppWarningBanner()
            }
        }
    }

    private var appStatsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("本应用已清理"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(CleanerViewModel.formatBytes(appStats.bytes))
                    .font(.system(.title, design: .rounded).weight(.semibold))
                    .foregroundStyle(.primary)
                if appStats.isEmpty {
                    Text(L10n.text("暂无清理记录"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(L10n.format("%ld 次清理 · %ld 个文件 · %ld 个目录", appStats.operations, appStats.files, appStats.directories))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text(L10n.text("清理统计"))
        } footer: {
            Text(L10n.text("仅统计在本应用中针对该 App 发起的成功删除，并保存在本机。"))
        }
    }

    private var entriesSection: some View {
        Section {
            NavigationLink {
                ContainerOverviewView(viewModel: viewModel, container: container)
            } label: {
                EntryRow(icon: "chart.pie.fill",
                         tint: .blue,
                         title: L10n.text("概览"),
                         subtitle: overviewSubtitle,
                         showsChevron: false)
            }

            NavigationLink {
                RemovableItemsView(viewModel: viewModel)
            } label: {
                EntryRow(icon: "checklist",
                         tint: .orange,
                         title: L10n.text("可删除项"),
                         subtitle: candidatesSubtitle,
                         showsChevron: false,
                         isDimmed: isEntriesDisabled)
            }
            .disabled(isEntriesDisabled)

            Button {
                Task { await viewModel.exportReport() }
            } label: {
                EntryRow(icon: "square.and.arrow.up.fill",
                         tint: .green,
                         title: L10n.text("导出报告"),
                         subtitle: L10n.text("导出扫描报告 (JSON)"),
                         isDimmed: isEntriesDisabled)
            }
            .buttonStyle(.plain)
            .disabled(isEntriesDisabled)

            Button {
                Task { await viewModel.exportDeletionReport(for: container) }
            } label: {
                EntryRow(icon: "clock.arrow.circlepath",
                         tint: .purple,
                         title: L10n.text("导出删除记录"),
                         subtitle: deletionReportSubtitle,
                         isDimmed: deletionReportDisabled)
            }
            .buttonStyle(.plain)
            .disabled(deletionReportDisabled)
        } header: {
            Text(L10n.text("清理入口"))
        }
    }

    private var directorySection: some View {
        Section {
            if shouldShowScanningPlaceholder {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(scanningPlaceholderText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else if activeScan == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.text("尚未扫描该应用沙盒"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await viewModel.scanTarget() }
                    } label: {
                        Label(L10n.text("开始扫描"), systemImage: "magnifyingglass")
                    }
                    .disabled(viewModel.isBusy || !isActiveContainer)
                }
            } else {
                if viewModel.isBusy {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(viewModel.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if viewModel.directoryTreeRows.isEmpty {
                    if !viewModel.isTreeBuilding {
                        Text(L10n.text("未发现目录"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    if !treeSelection.isEmpty {
                        Text(L10n.format("已选 %ld 项（目录 %ld，文件 %ld），%@",
                                         treeSelection.count,
                                         treeSelection.directories.count,
                                         treeSelection.files.count,
                                         CleanerViewModel.formatBytes(treeSelection.totalBytes)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(viewModel.directoryTreeRows) { row in
                        DirectoryTreeRowView(
                            row: row,
                            expanded: viewModel.expandedTreeDirectories.contains(row.id),
                            isLoadingPreview: viewModel.previewLoadingPath == row.id,
                            canQuickDelete: canQuickDelete(row),
                            isSelected: viewModel.isTreeRowSelected(row),
                            isSelectable: viewModel.canSelectTreeRow(row),
                            onToggleSelection: {
                                switch row.content {
                                case .directory(let node):
                                    Task { await viewModel.toggleDirectorySelection(node) }
                                case .file:
                                    viewModel.toggleTreeSelection(row.id)
                                case .status:
                                    break
                                }
                            },
                            onToggleDirectory: { viewModel.toggleTreeDirectory($0) },
                            onPreviewFile: { entry in
                                Task { await viewModel.previewFile(entry) }
                            },
                            onQuickDeleteDirectory: { node in
                                pendingQuickDelete = QuickDeleteTarget(directory: node, isSystemApp: container.isSystemApp)
                            },
                            onQuickDeleteFile: { entry in
                                pendingQuickDelete = QuickDeleteTarget(file: entry, isSystemApp: container.isSystemApp)
                            },
                            onExportDirectory: nil
                        )
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                Text(L10n.text("目录明细"))
                Spacer()
                Button {
                    Task { await viewModel.scanTarget() }
                } label: {
                    HStack(spacing: 4) {
                        if viewModel.isRefreshing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(L10n.text("刷新"))
                    }
                    .font(.footnote)
                }
                .buttonStyle(.borderless)
                .disabled(viewModel.isBusy || !isActiveContainer || viewModel.targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if container.isSystemApp {
                    Text(SystemAppPolicy.riskWarning)
                        .foregroundStyle(.red)
                }
                Text(L10n.text("点击目录可展开查看子目录与文件，点击文件可预览；勾选需要删除的目录或文件后，使用底部按钮批量删除。"))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private var isEntriesDisabled: Bool {
        activeScan == nil || viewModel.isBusy
    }

    private var deletionReportRecords: [DeletionRecord] {
        viewModel.deletionRecords(for: container)
    }

    private var deletionReportDisabled: Bool {
        deletionReportRecords.isEmpty || viewModel.isBusy
    }

    private var deletionReportSubtitle: String {
        deletionReportRecords.isEmpty
            ? L10n.text("暂无可导出的删除记录")
            : L10n.text("去重后的可规则化删除路径 (JSON)")
    }

    private var shouldShowScanningPlaceholder: Bool {
        if !isActiveContainer { return true }
        return activeScan == nil && viewModel.isBusy
    }

    private var scanningPlaceholderText: String {
        viewModel.isBusy ? viewModel.statusText : L10n.text("正在扫描...")
    }

    private var overviewSubtitle: String {
        if let scan = activeScan {
            return L10n.format("总占用 %@ · 可删除 %ld 项",
                               CleanerViewModel.formatBytes(scan.totalBytes),
                               scan.ruleMatches.count)
        }
        if viewModel.isBusy {
            return L10n.text("正在扫描...")
        }
        return L10n.text("查看扫描详情")
    }

    private var candidatesSubtitle: String {
        if let scan = activeScan {
            return L10n.format("%ld 个，%@", scan.ruleMatches.count, CleanerViewModel.formatBytes(scan.cleanableBytes))
        }
        if viewModel.isBusy {
            return L10n.text("正在扫描...")
        }
        return L10n.text("扫描后可查看")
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

    private func canQuickDelete(_ row: DirectoryTreeRow) -> Bool {
        guard let scan = activeScan else { return false }
        switch row.content {
        case .directory(let node):
            return QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots)
        case .file(let entry):
            return QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots)
        case .status:
            return false
        }
    }

    private func deleteBar(selection: TreeDeleteSelection) -> some View {
        VStack(spacing: 6) {
            Text(L10n.format("已选 %ld 项（目录 %ld，文件 %ld），%@",
                             selection.count,
                             selection.directories.count,
                             selection.files.count,
                             CleanerViewModel.formatBytes(selection.totalBytes)))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(role: .destructive) {
                pendingTreeDelete = selection
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isDeleting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(L10n.format("批量删除选中项（%ld）", selection.count))
                }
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

    private static func normalized(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }
}

struct ContainerOverviewView: View {
    @ObservedObject var viewModel: CleanerViewModel
    let container: InstalledContainer

    @State private var showRuleSources = false

    private var isActiveContainer: Bool {
        Self.normalized(viewModel.targetPath) == Self.normalized(container.path)
            && !Self.normalized(container.path).isEmpty
    }

    private var activeScan: ScanSummary? {
        isActiveContainer ? viewModel.scan : nil
    }

    var body: some View {
        List {
            if viewModel.isBusy, activeScan != nil {
                Section {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(viewModel.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let scan = activeScan {
                ScanSummarySection(scan: scan)
                rulesSection(scan)
            } else if viewModel.isBusy {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(viewModel.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    Text(L10n.text("尚未扫描该应用沙盒"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await viewModel.scanTarget() }
                    } label: {
                        Label(L10n.text("重新扫描"), systemImage: "arrow.clockwise")
                    }
                    .disabled(viewModel.isBusy || !isActiveContainer)
                } footer: {
                    Text(L10n.text("点击重新扫描以获取目录概览。"))
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.text("扫描概览"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await viewModel.scanTarget() }
                } label: {
                    if viewModel.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .accessibilityLabel(L10n.text("重新扫描"))
                .disabled(viewModel.isBusy || !isActiveContainer)
            }
        }
        .sheet(isPresented: $showRuleSources) {
            NavigationStack {
                RuleSourcesView(store: viewModel.ruleSourceStore,
                                bundleId: container.identifier)
            }
        }
    }

    @ViewBuilder
    private func rulesSection(_ scan: ScanSummary) -> some View {
        Section(L10n.text("规则库")) {
            if let ruleset = scan.ruleset {
                if ruleset.source == .remote {
                    Text(L10n.format("规则源：%@", ruleset.sourceNames.joined(separator: L10n.text("、"))))
                    Text(L10n.format("规则条目：%ld 条", ruleset.ruleCount))
                    if let updatedAt = ruleset.updatedAt {
                        Text(L10n.format("更新时间：%@", updatedAt))
                    }
                    if !ruleset.errors.isEmpty {
                        Text(ruleset.errors.map(SafetyRuleErrorText.localized).joined(separator: "\n"))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text(L10n.text("未找到远程规则，使用通用规则"))
                        .font(.footnote)
                    if let error = ruleset.error {
                        Text(SafetyRuleErrorText.localized(error))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if !container.identifier.isEmpty {
                    Text(L10n.format("当前应用：%@", container.identifier))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.text("暂无规则信息"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(L10n.text("管理规则源")) { showRuleSources = true }
        }
    }

    private static func normalized(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }
}

struct RemovableItemsView: View {
    @ObservedObject var viewModel: CleanerViewModel

    @State private var candidatesTab: CandidatesTab = .matches
    @State private var pendingExport: DirectoryNode?
    @State private var pendingTreeDelete: TreeDeleteSelection?
    @State private var candidateShareItem: ShareItem?

    private enum CandidatesTab: String, CaseIterable, Identifiable {
        case matches
        case tree

        var id: String { rawValue }
    }

    var body: some View {
        let selection = viewModel.selectedTreeSelection
        return Form {
            if viewModel.isSystemContainerSelected {
                Section {
                    SystemAppWarningBanner()
                }
            }

            Section {
                Picker("", selection: $candidatesTab) {
                    Text(L10n.text("规则匹配")).tag(CandidatesTab.matches)
                    Text(L10n.text("目录树")).tag(CandidatesTab.tree)
                }
                .pickerStyle(.segmented)
            }

            Section {
                // Borderless keeps each button in a Form row independently tappable.
                HStack(spacing: 16) {
                    Button(selection.isEmpty ? L10n.text("全选") : L10n.text("清除选择")) {
                        if selection.isEmpty {
                            selectAllForCurrentTab()
                        } else {
                            viewModel.clearTreeSelection()
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(viewModel.isBusy || (selection.isEmpty && !hasSelectableItems))
                    Spacer()
                    Button {
                        Task { await viewModel.scanTarget() }
                    } label: {
                        HStack(spacing: 4) {
                            if viewModel.isRefreshing {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L10n.text("刷新"))
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(viewModel.isBusy)
                }
                .font(.footnote)
            }

            if viewModel.isBusy {
                Section {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(viewModel.statusText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if candidatesTab == .matches {
                matchesContent
                ruleInfoSection
                disclaimerSection
            } else {
                treeContent
            }
        }
        .navigationTitle(L10n.text("可删除项"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    RuleSourcesView(store: viewModel.ruleSourceStore,
                                    bundleId: viewModel.selectedContainer?.identifier ?? "",
                                    showsCloseButton: false)
                } label: {
                    Text(L10n.text("规则源"))
                }
            }
        }
        .treeBuildingOverlay(candidatesTab == .tree
                             && viewModel.isTreeBuilding
                             && !viewModel.directoryTreeRows.isEmpty)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            batchDeleteBar(selection: selection)
        }
        .alert(BatchDeleteCopy.title(pendingTreeDelete, isSystemApp: viewModel.isSystemContainerSelected),
               isPresented: treeDeleteBinding,
               presenting: pendingTreeDelete) { _ in
            Button(L10n.text("取消"), role: .cancel) {}
            Button(viewModel.isSystemContainerSelected ? L10n.text("仍要删除（高风险）") : L10n.text("批量删除"), role: .destructive) {
                Task { await viewModel.deleteSelectedTreeItems() }
            }
        } message: { selection in
            Text(BatchDeleteCopy.message(selection, isSystemApp: viewModel.isSystemContainerSelected))
        }
        .alert(L10n.text("导出目录内容？"), isPresented: exportConfirmBinding) {
            Button(L10n.text("取消"), role: .cancel) { pendingExport = nil }
            Button(L10n.text("导出")) {
                let node = pendingExport
                pendingExport = nil
                if let node {
                    Task {
                        candidateShareItem = await viewModel.exportCandidate(node)
                    }
                }
            }
        } message: {
            if let node = pendingExport {
                Text(L10n.format("仅复制 %@（%@）到本应用的 Documents/Exports，不修改原数据。", node.relativePath, CleanerViewModel.formatBytes(node.bytes)))
            }
        }
        .sheet(item: $candidateShareItem) { item in
            ActivityView(items: [item.url])
        }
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

    private var hasSelectableItems: Bool {
        switch candidatesTab {
        case .matches:
            return !viewModel.defaultSelectableRuleMatches.isEmpty
        case .tree:
            return !viewModel.defaultSelectableCandidates.isEmpty
        }
    }

    private func selectAllForCurrentTab() {
        switch candidatesTab {
        case .matches:
            viewModel.selectAllRuleMatches()
        case .tree:
            viewModel.selectAllTreeCandidates()
        }
    }

    private var cleanupRuleText: String {
        if let ruleset = viewModel.scan?.ruleset, ruleset.source == .remote {
            return L10n.format("当前使用 %@，共 %ld 条规则；规则可匹配文件和目录路径。默认列表只显示规则命中的条目，未匹配项可在目录树中手动查看。",
                               ruleset.sourceNames.joined(separator: L10n.text("、")),
                               ruleset.ruleCount)
        }
        return L10n.text("未找到远程规则，使用内置通用规则：目录名匹配 caches、cache、tmp、temp、logs、log、.cache、.tmp。沙盒固定目录本身不会列入。")
    }

    private var ruleInfoSection: some View {
        Section(L10n.text("规则库")) {
            if let ruleset = viewModel.scan?.ruleset {
                if ruleset.source == .remote {
                    Text(L10n.format("规则源：%@", ruleset.sourceNames.joined(separator: L10n.text("、"))))
                } else {
                    Text(cleanupRuleText)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L10n.text("暂无规则信息"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var disclaimerSection: some View {
        Section {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(.orange)
                Text(L10n.text("免责声明：清理规则来自社区、仓库或用户手动添加的在线地址，可能过期、错误或不适用于当前 App 版本；工具无法判断目录内容是否包含聊天记录、账号或支付数据。请自行确认并完成备份，因使用本工具造成的数据丢失或损坏由使用者自行承担。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var matchesContent: some View {
        Group {
            let matches = viewModel.scan?.ruleMatches ?? []
            let allow = matches.filter { ($0.safety?.decision ?? .allow) == .allow }
            let review = matches.filter { $0.safety?.decision == .review }
            let kept = matches.filter { $0.safety?.decision == .deny }

            Section(L10n.format("建议清理（%ld）", allow.count)) {
                if allow.isEmpty {
                    Text(L10n.text("未匹配到可清理项"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(allow) { item in
                        RuleMatchItemRow(item: item,
                                         selected: viewModel.selectedTreePaths.contains(item.path),
                                         selectable: viewModel.canSelectRuleMatch(item)) {
                            viewModel.toggleTreeSelection(item.path)
                        }
                    }
                }
            }

            if !review.isEmpty {
                Section(L10n.format("需确认（%ld）", review.count)) {
                    ForEach(review) { item in
                        RuleMatchItemRow(item: item,
                                         selected: viewModel.selectedTreePaths.contains(item.path),
                                         selectable: viewModel.canSelectRuleMatch(item)) {
                            viewModel.toggleTreeSelection(item.path)
                        }
                    }
                }
            }

            if !kept.isEmpty {
                Section(L10n.format("建议保留（%ld）", kept.count)) {
                    ForEach(kept) { item in
                        RuleMatchItemRow(item: item,
                                         selected: false,
                                         selectable: false) {}
                    }
                }
            }
        }
    }

    private var treeContent: some View {
        let candidates = viewModel.scan?.candidates ?? []
        let candidatePaths = Set(candidates.map(\.path))
        let selection = viewModel.selectedTreeSelection

        return Group {
            Section {
                if viewModel.directoryTreeRows.isEmpty {
                    if !viewModel.isTreeBuilding {
                        Text(L10n.text("未发现目录"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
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
                                switch row.content {
                                case .directory(let node):
                                    Task { await viewModel.toggleDirectorySelection(node) }
                                case .file:
                                    viewModel.toggleTreeSelection(row.id)
                                case .status:
                                    break
                                }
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
                    if let scan = viewModel.scan, !scan.ruleMatches.isEmpty {
                        Text(L10n.format("共 %ld 个可删除项", scan.ruleMatches.count))
                    }
                    Text(L10n.text("点击目录展开或折叠，展开后可勾选子目录和文件；选中后点击底部“批量删除”即可删除选中项（沙盒固定目录本身不可删除）。点击文件可预览，删除前请确认已完成备份。"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func exportHandler(for row: DirectoryTreeRow, candidatePaths: Set<String>) -> ((DirectoryNode) -> Void)? {
        guard candidatePaths.contains(row.id) else { return nil }
        return { node in
            pendingExport = node
        }
    }

    private func batchDeleteBar(selection: TreeDeleteSelection) -> some View {
        HStack {
            Button(role: .destructive) {
                pendingTreeDelete = viewModel.selectedTreeSelection
            } label: {
                HStack(spacing: 6) {
                    if viewModel.isDeleting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text(selection.isEmpty ? L10n.text("批量删除") : L10n.format("批量删除选中项（%ld）", selection.count))
                }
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
}
