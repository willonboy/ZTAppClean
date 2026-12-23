//
//  MacContentView.swift
//  SodaCleanMac
//
//  Created by zt on 2026/12/17.
//

import AppKit
import AVKit
import QuickLook
import SwiftUI
import WebKit

private enum MacSheet: String, Identifiable {
    case logs
    case backups
    case candidates

    var id: String { rawValue }
}

private enum TreeRowContent {
    case directory(DirectoryNode)
    case file(RemoteEntry)
    case status(String)
}

private struct DirectoryTreeRow: Identifiable {
    let id: String
    let depth: Int
    let content: TreeRowContent
}

private struct TreeSelectionSnapshot {
    let selectedPaths: Set<String>
    let selectedDirectories: Set<String>

    func contains(_ path: String) -> Bool {
        if selectedPaths.contains(path) { return true }
        return selectedDirectories.contains { path.hasPrefix($0 + "/") }
    }
}

private struct TreeDeleteSelection {
    let directories: [DirectoryNode]
    let files: [RemoteEntry]

    var count: Int { directories.count + files.count }
    var isEmpty: Bool { count == 0 }
    var hasFixedDirectory: Bool {
        directories.contains { QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath) }
    }
    var totalBytes: UInt64 {
        directories.reduce(UInt64(0)) { $0 + $1.bytes } + files.reduce(UInt64(0)) { $0 + $1.bytes }
    }
    var names: [String] {
        directories.map(\.relativePath) + files.map(\.path)
    }
}

private enum TreeConfirmation: Identifiable {
    case delete(DirectoryNode)
    case deleteFile(RemoteEntry)
    case deleteSelection(TreeDeleteSelection)
    case restore(DirectoryBackup)

    var id: String {
        switch self {
        case .delete(let node): return "delete|\(node.path)"
        case .deleteFile(let entry): return "deleteFile|\(entry.path)"
        case .deleteSelection(let selection):
            return "deleteSelection|" + (selection.directories.map(\.path) + selection.files.map(\.path)).joined(separator: ",")
        case .restore(let backup): return "restore|\(backup.id)"
        }
    }

    var isDeletion: Bool {
        switch self {
        case .delete, .deleteFile, .deleteSelection: return true
        case .restore: return false
        }
    }

    var title: String {
        switch self {
        case .delete: return L10n.text("确认快速删除该目录？")
        case .deleteFile: return L10n.text("确认快速删除该文件？")
        case .deleteSelection(let selection):
            return L10n.format("确认批量删除选中的 %ld 项？", selection.count)
        case .restore: return L10n.text("确认恢复备份？")
        }
    }

    var highRiskTitle: String {
        L10n.text("高风险操作：确认删除系统应用内容？")
    }
}

struct MacContentView: View {
    @StateObject private var model = MacCleanerModel()
    @StateObject private var deviceSetup = IOSDeviceSetupModel()
    @State private var activeSheet: MacSheet?
    @State private var showDeviceSetup = false
    @AppStorage("SodaCleanMac.didShowIOSDeviceSetup") private var didShowIOSDeviceSetup = false
    @State private var showCleanConfirm = false
    @State private var containerFilter: String = ""
    @State private var expandedDirectories: Set<String> = []
    @State private var selectedTreePaths: Set<String> = []
    @State private var lastSelectedTreePath: String?
    @State private var treeRows: [DirectoryTreeRow] = []
    @State private var pendingTreeConfirmation: TreeConfirmation?
    @State private var pendingSheetRestore: DirectoryBackup?
    @State private var showRuleSourceEditor = false
    @State private var ruleSourceName = ""
    @State private var ruleSourceURL = RuleSourceDefaults.builtInTemplate
    @State private var ruleSourceError: String?
    @State private var ruleSourceNotice: String?
    @State private var isAddingRuleSource = false

    var body: some View {
        VStack(spacing: 0) {
            connectionBar
            deviceDiscoveryBar
            Divider()
            HSplitView {
                sidebar
                    .frame(minWidth: 280, idealWidth: 320, maxWidth: 380)
                detailArea
                    .frame(minWidth: 640, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert(treeConfirmationTitle(pendingTreeConfirmation), isPresented: treeConfirmationBinding, presenting: pendingTreeConfirmation) { confirmation in
            treeConfirmationActions(confirmation)
        } message: { confirmation in
            Text(treeConfirmationMessage(confirmation))
        }
        .alert(L10n.text("提示"), isPresented: errorBinding) {
            Button(L10n.text("好"), role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .logs:
                logsSheet
            case .backups:
                backupsSheet
            case .candidates:
                candidatesSheet
            }
        }
        .sheet(isPresented: previewSheetBinding) {
            InAppPreviewSheet(model: model)
        }
        .sheet(isPresented: $showDeviceSetup, onDismiss: {
            didShowIOSDeviceSetup = true
        }) {
            IOSDeviceSetupView(model: deviceSetup)
        }
        .quickLookPreview(quickLookBinding)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.cleanupPreviewCache()
        }
        .onAppear {
            rebuildTreeRows()
            model.startBrowsing()
        }
        .onChange(of: model.selectedContainerID) { _, newValue in
            selectedTreePaths = []
            lastSelectedTreePath = nil
            treeRows = []
            guard newValue != nil else { return }
            Task { await model.autoScanSelectedContainer() }
        }
        .onChange(of: model.directoryTree) { _, newValue in
            let topLevel = Set(newValue.map(\.id))
            expandedDirectories = topLevel
            lastSelectedTreePath = nil
            rebuildTreeRows(expanded: topLevel)
            loadTreeEntries(for: topLevel)
        }
        .onChange(of: expandedDirectories) { _, _ in
            rebuildTreeRows()
        }
        .onChange(of: model.treeEntriesByDirectory) { _, _ in
            rebuildTreeRows()
        }
        .onChange(of: model.treeLoadingPaths) { _, _ in
            rebuildTreeRows()
        }
        .onChange(of: model.treeListErrors) { _, _ in
            rebuildTreeRows()
        }
        .task {
            guard !didShowIOSDeviceSetup, deviceSetup.records.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            showDeviceSetup = true
        }
    }

    private var previewSheetBinding: Binding<Bool> {
        Binding(
            get: { model.previewItem != nil && activeSheet == nil },
            set: { if !$0 { model.clearPreview() } }
        )
    }

    private var quickLookBinding: Binding<URL?> {
        Binding(
            get: { model.previewURL },
            set: { model.setQuickLookPreviewURL($0) }
        )
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private var treeConfirmationBinding: Binding<Bool> {
        Binding(
            get: { pendingTreeConfirmation != nil },
            set: { if !$0 { pendingTreeConfirmation = nil } }
        )
    }

    private var selectedContainerIsSystemApp: Bool {
        model.selectedContainer?.isSystemApp == true
    }

    private var systemAppRiskWarning: String {
        L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。")
    }

    private var systemAppWarningBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(systemAppRiskWarning)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08))
    }

    private func treeConfirmationTitle(_ confirmation: TreeConfirmation?) -> String {
        guard let confirmation else { return "" }
        if selectedContainerIsSystemApp && confirmation.isDeletion {
            return confirmation.highRiskTitle
        }
        return confirmation.title
    }

    private func treeDeleteActionTitle(_ defaultTitle: String) -> String {
        selectedContainerIsSystemApp ? L10n.text("仍要删除（高风险）") : defaultTitle
    }

    @ViewBuilder
    private func treeConfirmationActions(_ confirmation: TreeConfirmation) -> some View {
        switch confirmation {
        case .delete(let node):
            Button(L10n.text("取消"), role: .cancel) {}
            Button(treeDeleteActionTitle(L10n.text("快速删除")), role: .destructive) {
                Task { await model.quickDeleteDirectory(node) }
            }
        case .deleteFile(let entry):
            Button(L10n.text("取消"), role: .cancel) {}
            Button(treeDeleteActionTitle(L10n.text("快速删除")), role: .destructive) {
                Task { await model.quickDeleteFile(entry) }
            }
        case .deleteSelection(let selection):
            Button(L10n.text("取消"), role: .cancel) {}
            Button(treeDeleteActionTitle(L10n.text("批量删除")), role: .destructive) {
                Task { await model.deleteTreeSelection(directories: selection.directories, files: selection.files) }
            }
        case .restore(let backup):
            Button(L10n.text("取消"), role: .cancel) {}
            Button(L10n.text("恢复"), role: .destructive) {
                Task { await model.restoreBackup(backup) }
            }
        }
    }

    private func treeConfirmationMessage(_ confirmation: TreeConfirmation) -> String {
        let message: String
        switch confirmation {
        case .delete(let node):
            message = L10n.format("将删除 %@（%@）及其中的全部文件（包括数据库文件）。仅沙盒固定目录本身受保护；删除不可逆，请确认已有备份。", node.relativePath, BridgeProtocol.formatBytes(node.bytes))
        case .deleteFile(let entry):
            message = L10n.format("将删除文件 %@（%@）。删除不可逆，请确认已有备份。", entry.path, BridgeProtocol.formatBytes(entry.bytes))
        case .deleteSelection(let selection):
            let total = selection.totalBytes
            let names = selection.names.prefix(8).joined(separator: L10n.text("、"))
            let suffix = selection.names.count > 8 ? L10n.text(" 等") : ""
            let counts: String
            if selection.files.isEmpty {
                counts = L10n.format("%ld 个目录", selection.directories.count)
            } else if selection.directories.isEmpty {
                counts = L10n.format("%ld 个文件", selection.files.count)
            } else {
                counts = L10n.format("%ld 个目录和 %ld 个文件", selection.directories.count, selection.files.count)
            }
            message = L10n.format("将删除选中的 %@（%@）：%@%@。目录将连同其中全部文件（包括数据库文件）一起删除，符号链接仅解除链接本身。删除不可逆，请确认已有备份。", counts, BridgeProtocol.formatBytes(total), names, suffix)
        case .restore(let backup):
            message = restoreConfirmationMessage(backup)
        }
        guard selectedContainerIsSystemApp && confirmation.isDeletion else { return message }
        return systemAppRiskWarning + "\n\n" + message
    }

    private var cleanConfirmIsHighRisk: Bool {
        selectedContainerIsSystemApp
    }

    private var cleanConfirmTitle: String {
        cleanConfirmIsHighRisk
            ? L10n.text("高风险操作：确认清理系统应用？")
            : L10n.text("确认清理选中项？")
    }

    private var cleanConfirmMessage: String {
        let base = L10n.format("将通过 iOS 采集端删除 %ld 个匹配白名单的目录，预计释放 %@。沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除，其余匹配目录及其中文件会被删除，清理前请确认已备份。", model.selectedCandidates.count, BridgeProtocol.formatBytes(model.selectedCandidateBytes))
        return cleanConfirmIsHighRisk ? systemAppRiskWarning + "\n\n" + base : base
    }

    private func restoreConfirmationMessage(_ backup: DirectoryBackup) -> String {
        let manifest = backup.manifest
        let created = manifest.createdAt.formatted(date: .abbreviated, time: .shortened)
        var text = L10n.format("将把 %@ 的备份恢复到 %@（%ld 个文件，%@）。会写回备份中的全部文件（包括数据库文件），恢复空目录与符号链接，不会删除目标目录中多余文件。", created, manifest.sourcePath, manifest.fileCount, BridgeProtocol.formatBytes(manifest.totalBytes))
        if let symlinks = manifest.symlinks, !symlinks.isEmpty {
            text += L10n.format(" 将恢复符号链接 %ld 个。", symlinks.count)
        }
        return text
    }

    // MARK: - Top connection bar

    private var connectionBar: some View {
        HStack(spacing: 12) {
            Text(L10n.text("主机"))
                .foregroundStyle(.secondary)
            TextField(L10n.text("iOS 设备 IP"), text: $model.host)
                .textFieldStyle(.roundedBorder)
                .frame(width: 150)
                .disabled(model.isBusy || model.transportConnected)

            Text(L10n.text("端口"))
                .foregroundStyle(.secondary)
            TextField("18787", text: $model.portText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 64)
                .disabled(model.isBusy || model.transportConnected)

            Button {
                Task { await model.connectAll() }
            } label: {
                Label(L10n.text("连接"), systemImage: "link")
            }
            .disabled(model.isBusy || model.transportConnected)

            Button(L10n.text("断开")) {
                model.disconnect()
            }
            .disabled(!model.transportConnected)

            Spacer()

            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(model.statusText)
                    .font(.caption)
                    .foregroundStyle(model.transportConnected ? Color.accentColor : Color.secondary)
                if !model.deviceIdentity.isEmpty {
                    Text(model.deviceIdentity)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !model.authorizationLabel.isEmpty {
                    Text(model.authorizationLabel)
                        .font(.caption2)
                        .foregroundStyle(model.modifyAuthorized ? Color.accentColor : Color.secondary)
                }
            }

            if let reminder = deviceSetup.reminderText {
                Text(reminder)
                    .font(.caption2)
                    .foregroundStyle(deviceSetup.hasExpiredRecord ? Color.red : Color.orange)
                    .lineLimit(1)
            }

            Button {
                showDeviceSetup = true
            } label: {
                Label(L10n.text("iOS 设备管理"), systemImage: "iphone")
            }
            .controlSize(.small)

            Button {
                activeSheet = .logs
            } label: {
                Label(L10n.text("运行日志"), systemImage: "doc.text")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - LAN discovery bar

    private var deviceDiscoveryBar: some View {
        HStack(spacing: 8) {
            Label(L10n.text("局域网设备"), systemImage: "wifi")
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.discoveredDevices.isEmpty {
                Text(model.browseStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(L10n.format("发现 %ld 台", model.discoveredDevices.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.discoveredDevices) { device in
                            if model.connectedDeviceID == device.id {
                                Label(L10n.format("%@（已连接）", device.displayName), systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .help(device.interfaceName.isEmpty
                                          ? L10n.format("已通过 Bonjour 连接 %@", device.displayName)
                                          : L10n.format("已通过 Bonjour 连接 %@（%@）", device.displayName, device.interfaceName))
                            } else {
                                Button {
                                    Task { await model.connect(to: device) }
                                } label: {
                                    Label(device.displayName, systemImage: "iphone")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(model.isBusy || model.transportConnected)
                                .help(device.interfaceName.isEmpty
                                      ? L10n.format("通过 Bonjour 连接 %@", device.displayName)
                                      : L10n.format("通过 Bonjour 连接 %@（%@）", device.displayName, device.interfaceName))
                            }
                        }
                    }
                }
                .frame(minHeight: 24)
            }

            Spacer(minLength: 8)

            if model.isBrowsing {
                ProgressView()
                    .controlSize(.mini)
            }
            Button {
                model.restartBrowsing()
            } label: {
                Label(L10n.text("刷新发现"), systemImage: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(model.isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.text("应用沙盒"))
                    .font(.headline)
                Spacer()
                Button {
                    Task { await model.discoverContainers(forceRefreshAppNames: true) }
                } label: {
                    HStack(spacing: 4) {
                        if model.isBusy {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text(L10n.text("刷新"))
                    }
                }
                .controlSize(.small)
                .disabled(model.isBusy || !model.transportConnected)
                .help(L10n.text("重新加载真机应用沙盒列表"))
            }

            TextField(L10n.text("搜索名称"), text: $containerFilter)
                .textFieldStyle(.roundedBorder)

            if model.containers.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    if model.transportConnected && model.isBusy {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.text("正在加载应用列表..."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "square.stack.3d.up")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(model.transportConnected ? L10n.text("未发现 App 容器") : L10n.text("请先连接 iOS 采集端"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if model.transportConnected {
                            Button(L10n.text("重新加载")) {
                                Task { await model.discoverContainers(forceRefreshAppNames: true) }
                            }
                            .controlSize(.small)
                            .disabled(model.isBusy)
                        }
                        if !model.discoveryNote.isEmpty {
                            Text(model.discoveryNote)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List(selection: $model.selectedContainerID) {
                    ForEach(filteredContainers) { container in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(container.displayName)
                                    .lineLimit(1)
                                Spacer()
                                if let size = model.containerSizes[container.id] {
                                    Text(BridgeProtocol.formatBytes(size))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.primary)
                                } else {
                                    Text(L10n.text("计算大小..."))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            if container.isSystemApp {
                                Text(L10n.text("系统应用 · 高风险"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.red)
                            }
                            Text(container.path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                            let deleted = model.deletionStats(for: container)
                            if deleted.bytes > 0 {
                                Text(L10n.format("本机已删 %@", BridgeProtocol.formatBytes(deleted.bytes)))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.orange)
                            }
                        }
                        .tag(container.id)
                    }
                }
                .listStyle(.sidebar)
            }

            HStack(spacing: 6) {
                if model.isBusy && model.transportConnected {
                    ProgressView()
                        .controlSize(.mini)
                }
                Text(model.statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if !model.discoveryNote.isEmpty {
                    Text(model.discoveryNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(12)
    }

    private var filteredContainers: [InstalledContainer] {
        let query = containerFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.containers.sortedByDiskSize(model.containerSizes) }
        let matched = model.containers.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
        }
        return matched.sortedByDiskSize(model.containerSizes)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailArea: some View {
        if let container = model.selectedContainer {
            ZStack {
                VStack(spacing: 0) {
                    containerHeader(container)
                    if container.isSystemApp {
                        systemAppWarningBanner
                    }
                    deletionStatsBar(container)
                    Divider()
                    containerDetail(container)
                }
                if model.isBusy, model.transportConnected {
                    busyOverlay
                }
            }
        } else {
            emptyDetail
        }
    }

    private var busyOverlay: some View {
        ZStack {
            Color.primary.opacity(0.06)
                .ignoresSafeArea()
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.large)
                Text(model.statusText)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 12, y: 4)
        }
        .transition(.opacity)
    }

    private var emptyDetail: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            if !model.transportConnected {
                Text(L10n.text("连接 iOS 采集端后会自动加载应用列表"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(L10n.text("点击上方局域网设备或填写主机地址连接，iOS 端需保持前台运行。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if model.isBusy && model.containers.isEmpty {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.text("正在加载应用列表..."))
                    .foregroundStyle(.secondary)
            } else if model.containers.isEmpty {
                Text(L10n.text("未发现 App 容器"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Button(L10n.text("重新加载")) {
                    Task { await model.discoverContainers(forceRefreshAppNames: true) }
                }
                .disabled(model.isBusy)
            } else {
                Text(L10n.text("从左侧选择一个应用"))
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text(L10n.text("选择后会自动扫描并显示沙盒目录结构、可删除目录与文件浏览入口。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    private func deletionStatsBar(_ container: InstalledContainer) -> some View {
        let deviceStats = model.totalDeviceDeletionStats
        let appStats = model.deletionStats(for: container)
        return HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text("真机总清理空间"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(BridgeProtocol.formatBytes(deviceStats.bytes))
                    .font(.title3.monospacedDigit().weight(.semibold))
                Text(L10n.format("本机累计：%ld 次清理 · %ld 个文件 · %ld 个目录", deviceStats.operations, deviceStats.files, deviceStats.directories))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Divider()
                .frame(height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.format("当前 App 本机已删（%@）", container.displayName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(BridgeProtocol.formatBytes(appStats.bytes))
                    .font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(appStats.bytes > 0 ? Color.orange : Color.primary)
                Text(L10n.format("%ld 次清理 · %ld 个文件 · %ld 个目录", appStats.operations, appStats.files, appStats.directories))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06))
    }

    private func containerHeader(_ container: InstalledContainer) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(container.displayName)
                        .font(.title3.bold())
                        .lineLimit(1)
                    Text(L10n.text(container.kind))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                    if container.isSystemApp {
                        Text(L10n.text("系统应用 · 高风险"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.12), in: Capsule())
                    }
                }
                Text(container.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 2) {
                if let scan = model.scan, scan.root == container.path {
                    Text(BridgeProtocol.formatBytes(scan.totalBytes))
                        .font(.title3.monospacedDigit())
                    Text(L10n.format("%ld 文件 / %ld 目录", scan.fileCount, scan.dirCount))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let size = model.containerSizes[container.id] {
                    Text(BridgeProtocol.formatBytes(size))
                        .font(.title3.monospacedDigit())
                    Text(L10n.text("等待扫描"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.isBusy ? L10n.text("计算中...") : L10n.text("未计算大小"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task { await model.scanSelectedContainer() }
                } label: {
                    HStack(spacing: 5) {
                        if model.isScanning {
                            ProgressView()
                                .controlSize(.mini)
                            Text(L10n.text("扫描中..."))
                        } else {
                            Image(systemName: "arrow.clockwise")
                            Text(L10n.text("重新扫描"))
                        }
                    }
                }
                .disabled(model.isBusy || !model.transportConnected)

                Button {
                    Task { await model.exportReportToMac() }
                } label: {
                    Label(L10n.text("导出报告"), systemImage: "square.and.arrow.down")
                }
                .disabled(model.isBusy || model.scan?.root != container.path)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func containerDetail(_ container: InstalledContainer) -> some View {
        if let scan = model.scan, scan.root == container.path {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !model.lastResultText.isEmpty {
                        GroupBox(L10n.text("最近操作")) {
                            Text(model.lastResultText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }

                    scanOverview(scan)
                    cleanupSection(scan)
                    directoryTreeSection(scan)
                }
                .padding(14)
            }
        } else {
            VStack(spacing: 12) {
                if model.isBusy {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.format("正在扫描 %@ 的沙盒目录...", container.displayName))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("尚未扫描该应用沙盒"))
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await model.scanSelectedContainer() }
                    } label: {
                        Label(L10n.text("扫描选中容器"), systemImage: "magnifyingglass")
                    }
                    .disabled(model.isBusy || !model.transportConnected)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(30)
        }
    }

    private func scanOverview(_ scan: ScanSummary) -> some View {
        GroupBox(L10n.text("扫描概览")) {
            VStack(alignment: .leading, spacing: 6) {
                summaryRow(L10n.text("根目录"), scan.root, mono: true)
                summaryRow(L10n.text("总占用"), BridgeProtocol.formatBytes(scan.totalBytes))
                if scan.groupBytes > 0 {
                    summaryRow(L10n.text("App Group 数据"), BridgeProtocol.formatBytes(scan.groupBytes))
                }
                summaryRow(L10n.text("文件 / 目录"), "\(scan.fileCount) / \(scan.dirCount)")
                summaryRow(L10n.text("可删除项"), L10n.format("%ld 个，%@", scan.ruleMatches.count, BridgeProtocol.formatBytes(scan.cleanableBytes)))
                if scan.protectedFiles > 0 {
                    summaryRow(L10n.text("数据库文件"), L10n.format("%ld 个（随目录一起删除）", scan.protectedFiles))
                }
                if scan.symlinkCount > 0 {
                    summaryRow(L10n.text("符号链接"), L10n.format("%ld 个（不跟随）", scan.symlinkCount))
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sortedCandidates(_ candidates: [DirectoryNode]) -> [DirectoryNode] {
        candidates.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.relativePath.localizedCaseInsensitiveCompare(rhs.relativePath) == .orderedAscending
        }
    }

    private var cleanupRuleText: String {
        if let ruleset = model.scan?.ruleset, ruleset.source == .remote {
            return L10n.format("当前使用 %@，共 %ld 条规则；规则可匹配文件和目录路径。默认列表只显示规则命中的条目，未匹配项可在目录树中手动查看。",
                               ruleset.sourceNames.joined(separator: L10n.text("、")),
                               ruleset.ruleCount)
        }
        return L10n.text("未找到远程规则，使用内置通用规则：目录名匹配 caches、cache、tmp、temp、logs、log、.cache、.tmp。沙盒固定目录本身不会列入。")
    }

    private func cleanupSection(_ scan: ScanSummary) -> some View {
        let matches = scan.ruleMatches
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.format("可删除项（%ld）", matches.count))
                            .font(.headline)
                        if selectedContainerIsSystemApp {
                            Text(systemAppRiskWarning)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Text(cleanupRuleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !model.selectedCandidates.isEmpty {
                            Text(L10n.format("已选 %ld 个，%@", model.selectedCandidates.count, BridgeProtocol.formatBytes(model.selectedCandidateBytes)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    Button {
                        activeSheet = .candidates
                    } label: {
                        Label(L10n.text("打开可删除项"), systemImage: "list.bullet.rectangle")
                    }
                    .disabled(model.isBusy)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var candidatesSheet: some View {
        let matches = model.scan?.ruleMatches ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("可删除项"))
                    .font(.headline)
                if let scan = model.scan {
                    Text("· \(scan.root)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(L10n.text("关闭")) {
                    activeSheet = nil
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if selectedContainerIsSystemApp {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Text(systemAppRiskWarning)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }

                    GroupBox(L10n.text("规则库")) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let ruleset = model.scan?.ruleset {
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
                                    if let error = ruleset.error {
                                        Text(SafetyRuleErrorText.localized(error))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let bundleId = model.selectedContainer?.identifier, !bundleId.isEmpty {
                                    Text(L10n.format("当前应用：%@", bundleId))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text(L10n.text("暂无规则信息"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            DisclosureGroup(isExpanded: $showRuleSourceEditor) {
                                ruleSourceEditor
                            } label: {
                                Label(L10n.text("编辑规则 URL"), systemImage: "slider.horizontal.3")
                                    .font(.subheadline)
                            }
                            Text(cleanupRuleText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(.orange)
                            Text(L10n.text("免责声明：清理规则来自社区、仓库或用户手动添加的在线地址，可能过期、错误或不适用于当前 App 版本；工具无法判断目录内容是否包含聊天记录、账号或支付数据。请自行确认并完成备份，因使用本工具造成的数据丢失或损坏由使用者自行承担。"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    let allow = matches.filter { ($0.safety?.decision ?? .allow) == .allow }
                    let review = matches.filter { $0.safety?.decision == .review }
                    let kept = matches.filter { $0.safety?.decision == .deny }

                    HStack {
                        Text(L10n.format("共 %ld 个匹配项", matches.count))
                            .font(.subheadline)
                        Spacer()
                        if !model.selectedCandidates.isEmpty {
                            Text(L10n.format("已选 %ld 个，%@", model.selectedCandidates.count, BridgeProtocol.formatBytes(model.selectedCandidateBytes)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button(model.allCandidatesSelected ? L10n.text("取消全选") : L10n.text("全选建议清理")) {
                            model.toggleSelectAllCandidates()
                        }
                        .disabled(model.isBusy || allow.isEmpty)
                    }

                    if matches.isEmpty {
                        GroupBox {
                            Text(L10n.text("未匹配到可清理项"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                        }
                    } else {
                        if !allow.isEmpty {
                            GroupBox(L10n.format("建议清理（%ld）", allow.count)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(allow) { item in
                                        ruleMatchRow(item)
                                        if item.id != allow.last?.id {
                                            Divider()
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if !review.isEmpty {
                            GroupBox(L10n.format("需确认（%ld）", review.count)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(review) { item in
                                        ruleMatchRow(item)
                                        if item.id != review.last?.id {
                                            Divider()
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if !kept.isEmpty {
                            GroupBox(L10n.format("建议保留（%ld）", kept.count)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(kept) { item in
                                        ruleMatchRow(item)
                                        if item.id != kept.last?.id {
                                            Divider()
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    Text(L10n.text("清理前请确认已完成备份。删除后会自动重新扫描当前容器。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            }
            Divider()
            HStack {
                Button(role: .destructive) {
                    showCleanConfirm = true
                } label: {
                    Label(cleanConfirmIsHighRisk ? L10n.text("清理选中项（高风险）") : L10n.text("清理选中项"), systemImage: "trash")
                }
                .disabled(model.isBusy || model.selectedCandidates.isEmpty)

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(minWidth: 760, idealWidth: 840, minHeight: 540, idealHeight: 620)
        .alert(cleanConfirmTitle, isPresented: $showCleanConfirm) {
            Button(L10n.text("取消"), role: .cancel) {}
            Button(cleanConfirmIsHighRisk ? L10n.text("仍要清理（高风险）") : L10n.text("清理"), role: .destructive) {
                Task { await model.cleanSelected() }
            }
        } message: {
            Text(cleanConfirmMessage)
        }
    }

    private var ruleSourceEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(RuleSourceDefaults.builtInName)
                    Text(RuleSourceDefaults.builtInTemplate)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Text(L10n.text("始终启用"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if model.ruleSources.isEmpty {
                Text(L10n.text("尚未添加自定义规则源"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            ForEach(model.ruleSources) { source in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.name)
                        Text(source.url)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if let error = source.lastError, !error.isEmpty {
                            Text(L10n.format("规则拉取失败：%@", SafetyRuleErrorText.localized(error)))
                                .font(.caption2)
                                .foregroundStyle(.red)
                        }
                        if let fetchedAt = source.lastFetchedAt {
                            Text(L10n.format("最近获取：%@", FileTimestamp.format(fetchedAt)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { source.enabled },
                        set: { model.setRuleSourceEnabled($0, for: source) }
                    ))
                    .labelsHidden()
                    Button(role: .destructive) {
                        model.removeRuleSource(source)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                }
                Divider()
            }

            TextField(L10n.text("名称"), text: $ruleSourceName)
            TextField(L10n.text("规则地址"), text: $ruleSourceURL, axis: .vertical)
                .font(.caption.monospaced())
            HStack {
                Button(L10n.text("恢复默认地址")) {
                    ruleSourceURL = RuleSourceDefaults.builtInTemplate
                }
                Spacer()
                Button(L10n.text("添加并保存")) {
                    Task { await addRuleSource() }
                }
                .disabled(isAddingRuleSource ||
                          ruleSourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isAddingRuleSource {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            if let ruleSourceError {
                Text(ruleSourceError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let ruleSourceNotice {
                Text(ruleSourceNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Text(L10n.text("默认地址已填入项目内置规则；可以直接删除并填写你自己找到的规则 URL。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(L10n.text("保存后 iOS 端会在下一次扫描时拉取并校验规则格式。"))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func addRuleSource() async {
        isAddingRuleSource = true
        let result = await model.addRuleSourceValidated(name: ruleSourceName,
                                                        url: ruleSourceURL)
        isAddingRuleSource = false
        ruleSourceError = result.error
        ruleSourceNotice = result.notice
        if result.saved {
            ruleSourceName = ""
            ruleSourceURL = RuleSourceDefaults.builtInTemplate
        }
    }

    private func candidateRow(_ node: DirectoryNode) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { model.selectedCandidates.contains(node.path) },
                set: { _ in model.toggleCandidate(node) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                Text(node.relativePath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Text(BridgeProtocol.formatBytes(node.bytes))
                    Text(L10n.format("%ld 文件", node.fileCount))
                    if let safety = node.safety {
                        Text(safetyLabel(safety))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(safetyColor(safety))
                    }
                    if node.protectedFiles > 0, node.safety?.decision != .review {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func ruleMatchRow(_ item: RuleMatchItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if item.safety?.decision == .deny {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.red)
                    .frame(width: 16)
            } else {
                Toggle("", isOn: Binding(
                    get: { model.selectedCandidates.contains(item.path) },
                    set: { _ in model.toggleRuleMatch(item) }
                ))
                .labelsHidden()
                .toggleStyle(.checkbox)
            }

            Image(systemName: item.isDirectory ? "folder" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.relativePath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Text(BridgeProtocol.formatBytes(item.bytes))
                    if item.isDirectory {
                        Text(L10n.format("%ld 文件", item.fileCount))
                    }
                    if let safety = item.safety {
                        Text(safetyLabel(safety))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(safetyColor(safety))
                    }
                    if item.protectedFiles > 0, item.safety?.decision != .review {
                        Text(L10n.text("有风险"))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func keptRow(_ node: DirectoryNode) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.red)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.relativePath)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Text(BridgeProtocol.formatBytes(node.bytes))
                    Text(L10n.format("%ld 文件", node.fileCount))
                    if let safety = node.safety {
                        Text(safetyLabel(safety))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(safetyColor(safety))
                    }
                    if let reason = node.safety?.reason {
                        Text(SafetyReasonText.localized(reason))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func safetyLabel(_ assessment: SafetyAssessment) -> String {
        switch assessment.decision {
        case .allow:
            return assessment.source == .remote ? (assessment.sourceName ?? L10n.text("远程规则")) : L10n.text("通用规则")
        case .deny:
            return L10n.text("建议保留")
        case .review:
            return L10n.text("有风险")
        }
    }

    private func safetyColor(_ assessment: SafetyAssessment) -> Color {
        switch assessment.decision {
        case .allow: return .green
        case .deny: return .red
        case .review: return .orange
        }
    }

    private func directoryTreeSection(_ scan: ScanSummary) -> some View {
        let rows = treeRows
        let selectablePaths = rows.compactMap { row -> String? in
            switch row.content {
            case .directory(let node):
                return node.path
            case .file(let entry):
                return entry.path
            case .status:
                return nil
            }
        }
        let selection = currentTreeSelection(rows: rows)
        let selectionSnapshot = TreeSelectionSnapshot(selectedPaths: selectedTreePaths,
                                                      selectedDirectories: selectedDirectoryPaths)
        let selectedFiles = selection.files.filter(\.isRegular)
        let allRows = rows.compactMap { row -> RemoteEntry? in
            if case .file(let entry) = row.content { return entry }
            return nil
        }
        let deleteSelection = TreeDeleteSelection(directories: selection.directories, files: selection.files)
        let canDeleteSelected = !deleteSelection.isEmpty && !deleteSelection.hasFixedDirectory
        return GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.format("目录结构（%ld 个目录）", scan.directories.count))
                        .font(.headline)
                    Spacer()
                    Button {
                        model.reloadBackups()
                        activeSheet = .backups
                    } label: {
                        Label(L10n.format("备份记录（%ld）", model.backupsForSelectedContainer.count), systemImage: "clock.arrow.circlepath")
                    }
                    .controlSize(.small)
                    Button(L10n.text("全选文件")) {
                        selectedTreePaths.formUnion(allRows.map(\.path))
                        lastSelectedTreePath = nil
                    }
                    .controlSize(.small)
                    .disabled(allRows.isEmpty)
                    .help(L10n.text("选择目录树中当前已显示的全部文件"))
                    Button(L10n.text("展开顶层")) {
                        let topLevel = Set(model.directoryTree.map(\.id))
                        expandedDirectories = topLevel
                        loadTreeEntries(for: topLevel)
                    }
                    .controlSize(.small)
                    .disabled(model.directoryTree.isEmpty)
                    Button(L10n.text("全部折叠")) {
                        expandedDirectories = []
                    }
                    .controlSize(.small)
                    .disabled(expandedDirectories.isEmpty)
                }

                if !selectedTreePaths.isEmpty {
                    HStack(spacing: 8) {
                        Text(L10n.format("已选 %ld 项（目录 %ld，文件 %ld）",
                                         selection.directories.count + selection.files.count,
                                         selection.directories.count,
                                         selection.files.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button(L10n.text("预览选中")) {
                            Task { await previewSelectedTreeFiles() }
                        }
                        .disabled(model.isBusy || !model.transportConnected || selectedFiles.isEmpty)
                        .help(L10n.text("打开第一个选中文件的本机预览，可用方向键切换"))

                        Button(L10n.text("读取选中")) {
                            Task { await model.readRemoteFilesToDirectory(selectedFiles) }
                        }
                        .disabled(model.isBusy || !model.transportConnected || selectedFiles.isEmpty)
                        .help(L10n.text("把选中的普通文件读取到 Mac 上的目录"))

                        Button(L10n.text("备份目录")) {
                            Task { await model.backupDirectories(selection.directories) }
                        }
                        .disabled(model.isBusy || !model.transportConnected || selection.directories.isEmpty)
                        .help(L10n.text("批量备份选中的目录"))

                        Button {
                            pendingTreeConfirmation = .deleteSelection(deleteSelection)
                        } label: {
                            HStack(spacing: 4) {
                                if model.isDeleting {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L10n.text("批量删除"))
                            }
                        }
                        .disabled(model.isBusy || !model.transportConnected || !canDeleteSelected)
                        .help(L10n.text("批量删除选中的目录和文件（固定沙盒目录本身不可删除）"))

                        Button(L10n.text("清除选择")) {
                            selectedTreePaths = []
                            lastSelectedTreePath = nil
                        }
                    }
                    .controlSize(.small)
                }

                Text(L10n.text("点击目录展开/折叠；勾选行可多选，按住 Shift 点击勾选框可连续选择，选中后目录树上方出现批量操作栏，右击菜单也可批量预览、读取、备份或删除选中的目录与文件。文件双击或点击眼睛图标可打开本机预览（图片、文本、视频、HTML 在 app 内直接预览，其他格式回退 Quick Look），预览中可用方向键切换；右击文件可读取到 Mac。目录和文件右侧的垃圾桶按钮或右击菜单均可快速删除，仅沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if rows.isEmpty {
                    Text(L10n.text("该容器下没有可显示的目录。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            directoryTreeRow(row,
                                             deleteSelection: deleteSelection,
                                             selectedFiles: selectedFiles,
                                             selectablePaths: selectablePaths,
                                             selectionSnapshot: selectionSnapshot)
                            Divider()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var selectedDirectoryPaths: Set<String> {
        guard let directories = model.scan?.directories else { return [] }
        let directoryPaths = Set(directories.map(\.path))
        return selectedTreePaths.intersection(directoryPaths)
    }

    private func selectionButton(path: String,
                                 label: String,
                                 orderedPaths: [String],
                                 selectionSnapshot: TreeSelectionSnapshot,
                                 loadEntries: Bool = false) -> some View {
        let selected = selectionSnapshot.contains(path)
        return Button {
            if loadEntries, !selected {
                Task { @MainActor in
                    await model.loadTreeEntriesIfNeeded(path: path)
                    toggleTreeSelection(path, orderedPaths: orderedPaths)
                }
            } else {
                toggleTreeSelection(path, orderedPaths: orderedPaths)
            }
        } label: {
            Image(systemName: selected ? "checkmark.square.fill" : "square")
                .font(.caption)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .frame(width: 16, height: 16)
        .accessibilityLabel(selected ? L10n.format("取消选择 %@", label) : L10n.format("选择 %@", label))
        .help(selected ? L10n.text("取消选择（按住 Shift 可连续选择）") : L10n.text("选择（按住 Shift 可连续选择）"))
    }

    private func toggleTreeSelection(_ path: String, orderedPaths: [String]) {
        let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
        if flags.contains(.shift),
           let anchor = lastSelectedTreePath,
           let range = TreeSelectionRange.paths(anchor: anchor, target: path, orderedPaths: orderedPaths) {
            selectedTreePaths = range
            return
        }
        if selectedTreePaths.contains(path) {
            selectedTreePaths.remove(path)
        } else if let selectedAncestor = selectedDirectoryPaths.first(where: {
            path.hasPrefix($0 + "/")
        }) {
            selectedTreePaths.remove(selectedAncestor)
            selectedTreePaths.insert(path)
        } else {
            if model.scan?.directories.contains(where: { $0.path == path }) == true {
                selectedTreePaths = selectedTreePaths.filter { !$0.hasPrefix(path + "/") }
            }
            selectedTreePaths.insert(path)
        }
        lastSelectedTreePath = path
    }

    private func currentTreeSelection(rows: [DirectoryTreeRow]? = nil) -> (directories: [DirectoryNode], files: [RemoteEntry]) {
        let source = rows ?? treeRows
        var directories: [DirectoryNode] = []
        var files: [RemoteEntry] = []
        for row in source {
            switch row.content {
            case .directory(let node) where selectedTreePaths.contains(node.path):
                directories.append(node)
            case .file(let entry) where selectedTreePaths.contains(entry.path):
                files.append(entry)
            default:
                break
            }
        }

        let fixedDirectories = directories.filter {
            QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath)
        }
        if !fixedDirectories.isEmpty, let scan = model.scan {
            directories.removeAll {
                QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath)
            }
            for fixed in fixedDirectories {
                let children = scan.directories.filter { node in
                    (node.path as NSString).deletingLastPathComponent == fixed.path
                        && QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots)
                        && node.safety?.decision != .deny
                }
                directories.append(contentsOf: children)
                if let entries = model.treeEntriesByDirectory[fixed.path] {
                    files.append(contentsOf: entries.filter { entry in
                        !entry.isDirectory
                            && QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots)
                    })
                }
            }
        }
        return MacCleanerModel.nonOverlappingSelection(directories: directories, files: files)
    }

    private func treeRegularFiles() -> [RemoteEntry] {
        treeRows.compactMap { row -> RemoteEntry? in
            if case .file(let entry) = row.content, entry.isRegular { return entry }
            return nil
        }
    }

    private func rebuildTreeRows(expanded: Set<String>? = nil) {
        let rows = flattenedRows(model.directoryTree, expanded: expanded ?? expandedDirectories)
        let selectablePaths = rows.compactMap { row -> String? in
            switch row.content {
            case .directory(let node):
                return node.path
            case .file(let entry):
                return entry.path
            case .status:
                return nil
            }
        }
        let visible = Set(selectablePaths)
        selectedTreePaths.formIntersection(visible)
        if let anchor = lastSelectedTreePath, !visible.contains(anchor) {
            lastSelectedTreePath = nil
        }
        treeRows = rows
    }

    private func previewTreeEntry(_ entry: RemoteEntry) async {
        guard entry.isRegular else { return }
        let selectedFiles = currentTreeSelection().files.filter(\.isRegular)
        if selectedTreePaths.contains(entry.path), selectedFiles.count > 1 {
            await model.previewEntries(selectedFiles)
        } else {
            await model.previewEntry(entry, siblings: treeRegularFiles())
        }
    }

    private func previewSelectedTreeFiles() async {
        let selectedFiles = currentTreeSelection().files.filter(\.isRegular)
        if selectedFiles.count > 1 {
            await model.previewEntries(selectedFiles)
        } else if let first = selectedFiles.first {
            await model.previewEntry(first, siblings: treeRegularFiles())
        }
    }

    @ViewBuilder
    private func directoryTreeRow(_ row: DirectoryTreeRow,
                                  deleteSelection: TreeDeleteSelection,
                                  selectedFiles: [RemoteEntry],
                                  selectablePaths: [String],
                                  selectionSnapshot: TreeSelectionSnapshot) -> some View {
        switch row.content {
        case .directory(let node):
            directoryTreeDirectoryRow(row: row,
                                      node: node,
                                      deleteSelection: deleteSelection,
                                      selectablePaths: selectablePaths,
                                      selectionSnapshot: selectionSnapshot)
        case .file(let entry):
            directoryTreeFileRow(row: row,
                                 entry: entry,
                                 deleteSelection: deleteSelection,
                                 selectedFiles: selectedFiles,
                                 selectablePaths: selectablePaths,
                                 selectionSnapshot: selectionSnapshot)
        case .status(let message):
            directoryTreeStatusRow(row: row, message: message)
        }
    }

    private func directoryTreeDirectoryRow(row: DirectoryTreeRow,
                                           node: DirectoryNode,
                                           deleteSelection: TreeDeleteSelection,
                                           selectablePaths: [String],
                                           selectionSnapshot: TreeSelectionSnapshot) -> some View {
        let expanded = expandedDirectories.contains(row.id)
        let selected = selectionSnapshot.contains(node.path)
        let isFixedSandbox = QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath)
        let isTreeRoot = node.relativePath.isEmpty
        return HStack(spacing: 6) {
            selectionButton(path: node.path,
                            label: node.relativePath.isEmpty ? node.name : node.relativePath,
                            orderedPaths: selectablePaths,
                            selectionSnapshot: selectionSnapshot,
                            loadEntries: !isTreeRoot && isFixedSandbox)
                .disabled(isTreeRoot)

            HStack(spacing: 6) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)

                Image(systemName: node.cleanable ? "folder.fill.badge.minus" : "folder")
                    .font(.caption)
                    .foregroundStyle(node.cleanable ? Color.accentColor : Color.secondary)
                    .frame(width: 16)

                Text(node.name)
                    .font(.caption.monospaced())
                    .lineLimit(1)

                if node.protectedFiles > 0 {
                    Text(L10n.text("有风险"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if node.unreadable {
                    Text(L10n.text("不可读"))
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                if node.truncated {
                    Text(L10n.text("已截断"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer(minLength: 8)

                Text(L10n.format("%ld 文件", node.fileCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(BridgeProtocol.formatBytes(node.bytes))
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 70, alignment: .trailing)

                Button {
                    pendingTreeConfirmation = .delete(node)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(isFixedSandbox ? Color.secondary : Color.red)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L10n.text("快速删除"))
                .accessibilityLabel(L10n.format("快速删除 %@", node.name))
                .disabled(model.isBusy || !model.transportConnected || isFixedSandbox || isTreeRoot)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                toggleDirectoryExpansion(node.path)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        .help(node.relativePath)
        .contextMenu {
            Button {
                pendingTreeConfirmation = .delete(node)
            } label: {
                Label(L10n.text("快速删除"), systemImage: "trash")
            }
            .disabled(model.isBusy || !model.transportConnected || isFixedSandbox || isTreeRoot)

            Button {
                Task { await model.backupDirectory(node) }
            } label: {
                Label(L10n.text("备份此目录"), systemImage: "externaldrive.badge.plus")
            }
            .disabled(model.isBusy || !model.transportConnected || isTreeRoot)

            Button {
                if let backup = model.latestBackup(for: node) {
                    pendingTreeConfirmation = .restore(backup)
                }
            } label: {
                Label(L10n.text("恢复最新备份"), systemImage: "arrow.counterclockwise")
            }
            .disabled(model.isBusy || !model.transportConnected || model.latestBackup(for: node) == nil)

            if !deleteSelection.isEmpty {
                Divider()
                Button {
                    Task { await model.backupDirectories(deleteSelection.directories) }
                } label: {
                    Label(L10n.text("批量备份选中目录"), systemImage: "externaldrive.badge.plus")
                }
                .disabled(model.isBusy || !model.transportConnected || deleteSelection.directories.isEmpty)

                Button(role: .destructive) {
                    pendingTreeConfirmation = .deleteSelection(deleteSelection)
                } label: {
                    Label(L10n.format("批量删除选中项（%ld）", deleteSelection.count), systemImage: "trash")
                }
                .disabled(model.isBusy || !model.transportConnected || deleteSelection.isEmpty || deleteSelection.hasFixedDirectory)
            }

            Divider()

            Button {
                model.reloadBackups()
                activeSheet = .backups
            } label: {
                Label(L10n.text("查看备份记录..."), systemImage: "clock.arrow.circlepath")
            }
        }
    }

    private func directoryTreeFileRow(row: DirectoryTreeRow,
                                      entry: RemoteEntry,
                                      deleteSelection: TreeDeleteSelection,
                                      selectedFiles: [RemoteEntry],
                                      selectablePaths: [String],
                                      selectionSnapshot: TreeSelectionSnapshot) -> some View {
        let selected = selectionSnapshot.contains(entry.path)
        return HStack(spacing: 6) {
            selectionButton(path: entry.path,
                            label: entry.name,
                            orderedPaths: selectablePaths,
                            selectionSnapshot: selectionSnapshot)

            HStack(spacing: 6) {
                Image(systemName: entry.isSymlink ? "link" : "doc")
                    .font(.caption)
                    .foregroundStyle(entry.isSymlink ? Color.orange : Color.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .font(.caption.monospaced())
                            .lineLimit(1)

                        if entry.protected {
                            Text(L10n.text("有风险"))
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        if entry.isSymlink {
                            Text(entry.linkTarget.isEmpty ? L10n.text("符号链接") : "-> \(entry.linkTarget)")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    }
                    if !entry.timestampText.isEmpty {
                        Text(entry.timestampText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    Task { await previewTreeEntry(entry) }
                } label: {
                    Image(systemName: "eye")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help(L10n.text("本机预览（图片/文本/视频/HTML 在 app 内打开，其他格式使用 Quick Look）"))
                .accessibilityLabel(L10n.format("本机预览 %@", entry.name))
                .disabled(model.isBusy || !model.transportConnected || !entry.isRegular)

                Button {
                    pendingTreeConfirmation = .deleteFile(entry)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(Color.red)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(L10n.text("快速删除"))
                .accessibilityLabel(L10n.format("快速删除 %@", entry.name))
                .disabled(model.isBusy || !model.transportConnected)

                Text(BridgeProtocol.formatBytes(entry.bytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 70, alignment: .trailing)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                Task { await previewTreeEntry(entry) }
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .padding(.vertical, 3)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        .help(entryHelpText(entry))
        .contextMenu {
            Button {
                Task { await previewTreeEntry(entry) }
            } label: {
                Label(L10n.text("本机预览"), systemImage: "eye")
            }
            .disabled(model.isBusy || !model.transportConnected || !entry.isRegular)

            Button {
                Task { await model.readRemoteFile(path: entry.path) }
            } label: {
                Label(L10n.text("读取到 Mac"), systemImage: "square.and.arrow.down")
            }
            .disabled(model.isBusy || !model.transportConnected || !entry.isRegular)

            Button(role: .destructive) {
                pendingTreeConfirmation = .deleteFile(entry)
            } label: {
                Label(L10n.text("快速删除"), systemImage: "trash")
            }
            .disabled(model.isBusy || !model.transportConnected)

            if !deleteSelection.isEmpty {
                Divider()
                Button {
                    Task { await previewSelectedTreeFiles() }
                } label: {
                    Label(L10n.text("预览选中文件"), systemImage: "eye")
                }
                .disabled(model.isBusy || !model.transportConnected || selectedFiles.isEmpty)

                Button {
                    Task { await model.readRemoteFilesToDirectory(selectedFiles) }
                } label: {
                    Label(L10n.text("读取选中文件到 Mac"), systemImage: "square.and.arrow.down")
                }
                .disabled(model.isBusy || !model.transportConnected || selectedFiles.isEmpty)

                Button(role: .destructive) {
                    pendingTreeConfirmation = .deleteSelection(deleteSelection)
                } label: {
                    Label(L10n.format("批量删除选中项（%ld）", deleteSelection.count), systemImage: "trash")
                }
                .disabled(model.isBusy || !model.transportConnected || deleteSelection.isEmpty || deleteSelection.hasFixedDirectory)
            }
        }
    }

    private func entryHelpText(_ entry: RemoteEntry) -> String {
        var lines = [entry.isSymlink && !entry.linkTarget.isEmpty ? "\(entry.path) -> \(entry.linkTarget)" : entry.path]
        if !entry.timestampText.isEmpty {
            lines.append(entry.timestampText)
        }
        return lines.joined(separator: "\n")
    }

    private func directoryTreeStatusRow(row: DirectoryTreeRow, message: String) -> some View {
        HStack(spacing: 6) {
            Color.clear
                .frame(width: 16, height: 16)
            Image(systemName: "ellipsis")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(message)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .padding(.vertical, 3)
    }

    private func toggleDirectoryExpansion(_ path: String) {
        if expandedDirectories.contains(path) {
            expandedDirectories.remove(path)
        } else {
            expandedDirectories.insert(path)
            Task { await model.loadTreeEntriesIfNeeded(path: path) }
        }
    }

    private func loadTreeEntries(for paths: Set<String>) {
        guard model.transportConnected else { return }
        for path in paths {
            Task { await model.loadTreeEntriesIfNeeded(path: path) }
        }
    }

    private func flattenedRows(_ nodes: [DirectoryTreeNode],
                               expanded: Set<String>,
                               depth: Int = 0) -> [DirectoryTreeRow] {
        var rows: [DirectoryTreeRow] = []
        for item in nodes {
            rows.append(DirectoryTreeRow(
                id: item.id,
                depth: depth,
                content: .directory(item.node)
            ))
            guard expanded.contains(item.id) else { continue }
            let children = item.children ?? []
            if !children.isEmpty {
                rows.append(contentsOf: flattenedRows(children, expanded: expanded, depth: depth + 1))
            }
            let path = item.node.path
            if let entries = model.treeEntriesByDirectory[path] {
                let files = entries.filter { !$0.isDirectory }
                if files.isEmpty {
                    if children.isEmpty {
                        rows.append(DirectoryTreeRow(
                            id: "\(item.id)|empty",
                            depth: depth + 1,
                            content: .status(L10n.text("（空目录）"))
                        ))
                    }
                } else {
                    for file in files {
                        rows.append(DirectoryTreeRow(
                            id: file.id,
                            depth: depth + 1,
                            content: .file(file)
                        ))
                    }
                }
            } else if let message = model.treeListErrors[path] {
                rows.append(DirectoryTreeRow(
                    id: "\(item.id)|error",
                    depth: depth + 1,
                    content: .status(L10n.format("读取失败：%@", message))
                ))
            } else if model.treeLoadingPaths.contains(path) || !children.isEmpty {
                rows.append(DirectoryTreeRow(
                    id: "\(item.id)|loading",
                    depth: depth + 1,
                    content: .status(L10n.text("正在读取文件..."))
                ))
            } else {
                rows.append(DirectoryTreeRow(
                    id: "\(item.id)|pending",
                    depth: depth + 1,
                    content: .status(L10n.text("正在读取文件..."))
                ))
            }
        }
        return rows
    }

    private func summaryRow(_ title: String, _ value: String, mono: Bool = false) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? .caption.monospaced() : .body)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    // MARK: - Backups sheet

    private var backupsSheet: some View {
        let backups = model.backupsForSelectedContainer
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("备份记录"))
                    .font(.headline)
                if let container = model.selectedContainer {
                    Text(L10n.format("%@ · %ld 个备份", container.displayName, backups.count))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.text("在 Finder 中显示")) {
                    try? FileManager.default.createDirectory(at: model.backupRootURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([model.backupRootURL])
                }
                Button(L10n.text("关闭")) {
                    activeSheet = nil
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()

            if backups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "externaldrive")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("当前应用容器暂无备份"))
                        .foregroundStyle(.secondary)
                    Text(L10n.text("在目录树中右击任意目录，选择“备份此目录”即可保存到本机。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(30)
            } else {
                List {
                    ForEach(backups) { backup in
                        backupRow(backup)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }

            Divider()
            Text(L10n.format("备份保存在本机：%@。恢复会把备份中的全部文件写回原容器路径，并恢复空目录与符号链接，不会删除目标目录中多余文件；备份/恢复自动分块传输，不受单文件 32 MB 限制。", model.backupRootURL.path))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 460, idealHeight: 540)
        .alert(L10n.text("确认恢复备份？"), isPresented: sheetRestoreBinding, presenting: pendingSheetRestore) { backup in
            Button(L10n.text("取消"), role: .cancel) { pendingSheetRestore = nil }
            Button(L10n.text("恢复"), role: .destructive) {
                pendingSheetRestore = nil
                activeSheet = nil
                Task { await model.restoreBackup(backup) }
            }
        } message: { backup in
            Text(restoreConfirmationMessage(backup))
        }
    }

    private var sheetRestoreBinding: Binding<Bool> {
        Binding(
            get: { pendingSheetRestore != nil },
            set: { if !$0 { pendingSheetRestore = nil } }
        )
    }

    private func backupRow(_ backup: DirectoryBackup) -> some View {
        let manifest = backup.manifest
        let created = manifest.createdAt.formatted(date: .abbreviated, time: .shortened)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "externaldrive.fill")
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(manifest.relativePath)
                    .font(.caption.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                Text(L10n.format("%@ · %ld 文件 / %ld 目录 · %@", created, manifest.fileCount, manifest.directoryCount, BridgeProtocol.formatBytes(manifest.totalBytes)))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if manifest.protectedFileCount > 0 {
                        Text(L10n.format("含数据库文件 %ld 个（已备份并恢复）", manifest.protectedFileCount))
                            .foregroundStyle(.orange)
                    }
                    if let symlinks = manifest.symlinks, !symlinks.isEmpty {
                        Text(L10n.format("含符号链接 %ld 个（已备份并恢复）", symlinks.count))
                            .foregroundStyle(.orange)
                    }
                    if manifest.skippedSymlinks > 0 {
                        Text(L10n.format("跳过无法读取目标的符号链接 %ld 个", manifest.skippedSymlinks))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button(L10n.text("恢复")) {
                pendingSheetRestore = backup
            }
            .disabled(model.isBusy || !model.transportConnected)
            .help(L10n.format("把该备份恢复到 %@", manifest.sourcePath))
        }
        .padding(.vertical, 4)
    }

    // MARK: - Logs sheet

    private var logsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L10n.text("运行日志"))
                    .font(.headline)
                Spacer()
                Button(L10n.text("清空日志")) {
                    model.clearLogs()
                }
                Button(L10n.text("关闭")) {
                    activeSheet = nil
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            logsView
        }
        .frame(minWidth: 720, minHeight: 480)
    }

    private var logsView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(model.logs.isEmpty ? L10n.text("(暂无日志)") : model.logs)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .id("log-bottom")
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: model.logs) { _, _ in
                    proxy.scrollTo("log-bottom", anchor: .bottom)
                }
            }
            Text(L10n.format("连接信息：%@ %@", model.connectionState, model.serverInfo))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
    }
}

private struct InAppPreviewSheet: View {
    @ObservedObject var model: MacCleanerModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let item = model.previewItem {
                header(item)
                Divider()
                content(item)
                    .id(item.id)
            } else {
                ProgressView(L10n.text("正在准备预览..."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 860, idealWidth: 1040, minHeight: 620, idealHeight: 720)
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .focused($focused)
        .onAppear { focused = true }
        .onChange(of: model.previewItem?.id) { _, _ in
            focused = true
        }
        .onKeyPress(.leftArrow) {
            Task { await model.previewPrevious() }
            return .handled
        }
        .onKeyPress(.upArrow) {
            Task { await model.previewPrevious() }
            return .handled
        }
        .onKeyPress(.rightArrow) {
            Task { await model.previewNext() }
            return .handled
        }
        .onKeyPress(.downArrow) {
            Task { await model.previewNext() }
            return .handled
        }
        .onKeyPress(.escape) {
            model.clearPreview()
            return .handled
        }
    }

    private func header(_ item: PreviewItem) -> some View {
        HStack(spacing: 10) {
            Image(systemName: iconName(for: item.kind))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                    .lineLimit(1)
                Text(L10n.format("%@ · %@ · %ld/%ld · %@", item.kind.displayName, BridgeProtocol.formatBytes(item.byteCount), model.previewIndex + 1, max(1, model.previewCount), item.temporaryURL == nil ? L10n.text("内存") : L10n.text("临时文件")))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Button(L10n.text("上一项")) {
                Task { await model.previewPrevious() }
            }
            .disabled(model.isBusy || !model.canPreviewPrevious)
            Button(L10n.text("下一项")) {
                Task { await model.previewNext() }
            }
            .disabled(model.isBusy || !model.canPreviewNext)
            Button(L10n.text("关闭")) {
                model.clearPreview()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func iconName(for kind: PreviewKind) -> String {
        switch kind {
        case .image: return "photo"
        case .text: return "doc.text"
        case .html: return "globe"
        case .video: return "play.rectangle"
        case .quickLook: return "eye"
        }
    }

    @ViewBuilder
    private func content(_ item: PreviewItem) -> some View {
        switch item.content {
        case .image(let image):
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
                .background(Color(nsColor: .underPageBackgroundColor))
        case .text(let text):
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(Color(nsColor: .textBackgroundColor))
        case .htmlString(let html):
            InAppWebView(identity: item.id, source: .html(html))
        case .htmlFile(let url):
            InAppWebView(identity: item.id, source: .file(url))
        case .video(let url):
            InAppVideoView(url: url)
                .background(Color.black)
        }
    }
}

private struct InAppWebView: NSViewRepresentable {
    enum Source {
        case html(String)
        case file(URL)
    }

    let identity: UUID
    let source: Source

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        load(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        load(nsView, coordinator: context.coordinator)
    }

    private func load(_ view: WKWebView, coordinator: Coordinator) {
        guard coordinator.loadedIdentity != identity else { return }
        coordinator.loadedIdentity = identity
        switch source {
        case .html(let html):
            view.loadHTMLString(html, baseURL: nil)
        case .file(let url):
            view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    final class Coordinator {
        var loadedIdentity: UUID?
    }
}

private struct InAppVideoView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = context.coordinator.player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if context.coordinator.url != url {
            context.coordinator.load(url: url)
        }
        if nsView.player !== context.coordinator.player {
            nsView.player = context.coordinator.player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: Coordinator) {
        nsView.player?.pause()
        nsView.player = nil
    }

    final class Coordinator {
        private(set) var url: URL
        private(set) var player: AVPlayer

        init(url: URL) {
            self.url = url
            self.player = AVPlayer(url: url)
        }

        func load(url: URL) {
            self.url = url
            player.pause()
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
        }
    }
}

#Preview {
    MacContentView()
}
