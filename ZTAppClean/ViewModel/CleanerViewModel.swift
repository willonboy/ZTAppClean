//
//  CleanerViewModel.swift
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

import Combine
import Foundation
import UIKit

private enum PreviewLoadError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

@MainActor
final class LogStore: ObservableObject {
    @Published private(set) var text: String = ""

    private var pending: String = ""
    private var flushTask: Task<Void, Never>?

    func append(_ line: String) {
        pending += line + "\n"
        scheduleFlush()
    }

    func clear() {
        flushTask?.cancel()
        flushTask = nil
        pending = ""
        text = ""
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        var updated = text + pending
        pending = ""
        if updated.utf8.count > 60_000 {
            updated = String(updated.suffix(40_000))
        }
        text = updated
    }
}

@MainActor
final class ContainerSizeStore: ObservableObject {
    @Published private(set) var sizes: [String: UInt64] = [:]

    func reset() {
        sizes = [:]
    }

    func merge(_ updates: [String: UInt64]) {
        guard !updates.isEmpty else { return }
        var next = sizes
        for (key, value) in updates {
            next[key] = value
        }
        sizes = next
    }
}

@MainActor
final class CleanerViewModel: ObservableObject {
    @Published var targetPath: String = ""
    @Published var containers: [InstalledContainer] = []
    @Published var scan: ScanSummary?
    @Published var isBusy: Bool = false
    @Published var statusText: String = L10n.text("就绪")
    @Published var lastResultText: String = ""
    @Published var errorMessage: String?
    @Published var identityText: String = ""
    @Published var connected: Bool = false
    @Published var discoveryNote: String = ""
    @Published var shareItem: ShareItem?

    @Published private(set) var autoSetupAttempt: Int = 0
    @Published private(set) var autoSetupInProgress: Bool = false
    @Published private(set) var autoSetupFailed: Bool = false

    @Published private(set) var expandedTreeDirectories: Set<String> = []
    @Published private(set) var directoryTreeRows: [DirectoryTreeRow] = []
    @Published private(set) var selectedTreePaths: Set<String> = []
    @Published private(set) var deletionStatsByContainer: [String: DeletionStats] = [:]
    @Published var previewItem: FilePreviewItem?
    @Published var previewLoadingPath: String?

    let commandServer: CommandServer
    private let deletionStatsURL: URL
    let logStore = LogStore()
    let containerSizesStore = ContainerSizeStore()

    private let workQueue = DispatchQueue(label: "com.zt.appclean.work", qos: .userInitiated)
    private var scanRaw: [String: Any]?
    private var sizeLoadTask: Task<Void, Never>?
    private var autoSetupTask: Task<Void, Never>?
    private var treeLoadGeneration: Int = 0
    private var treeRootNodes: [DirectoryTreeNode] = []
    private var treeEntriesByDirectory: [String: [RemoteEntry]] = [:]
    private var treeLoadingPaths: Set<String> = []
    private var treeErrors: [String: String] = [:]

    private var previewTempRoot: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(FilePreviewSupport.tempDirectoryName, isDirectory: true)
    }

    init() {
        deletionStatsURL = DeletionStatsStore.defaultURL()
        deletionStatsByContainer = DeletionStatsStore.load(from: deletionStatsURL)
        commandServer = CommandServer(serviceName: "ZTAppClean-\(UIDevice.current.name)")
        hd_set_logger { [weak self] line in
            let text = line ?? ""
            Task { @MainActor [weak self] in
                self?.appendLog(text)
            }
        }
        commandServer.handler = { [weak self] command, params in
            guard let self else { return ["ok": false, "error": "view model unavailable"] }
            return await self.handleRemoteCommand(command: command, params: params)
        }
        commandServer.start()
        startAutomaticSetup()
    }

    // MARK: - Derived state

    var selectedContainer: InstalledContainer? {
        let raw = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        func normalized(_ path: String) -> String {
            var value = path
            while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
            return value
        }
        let target = normalized(raw)
        return containers.first { normalized($0.path) == target }
    }

    var isSystemContainerSelected: Bool {
        selectedContainer?.isSystemApp ?? false
    }

    var totalDeletionStats: DeletionStats {
        deletionStatsByContainer.values.reduce(DeletionStats(), +)
    }

    func deletionStats(for container: InstalledContainer) -> DeletionStats {
        deletionStatsByContainer[container.path] ?? DeletionStats()
    }

    var selectedContainerDeletionStats: DeletionStats {
        guard let container = selectedContainer else { return DeletionStats() }
        return deletionStats(for: container)
    }

    var selectedTreeSelection: TreeDeleteSelection {
        guard let scan else { return .empty }
        let files = treeEntriesByDirectory.values.flatMap { $0 }
        return TreeSelectionPolicy.selection(directories: scan.directories,
                                             files: files,
                                             selectedPaths: selectedTreePaths,
                                             scanRoot: scan.root)
    }

    var allTreeCandidatesSelected: Bool {
        guard let scan, !scan.candidates.isEmpty else { return false }
        return scan.candidates.allSatisfy { selectedTreePaths.contains($0.path) }
    }

    func isTreeRowSelected(_ row: DirectoryTreeRow) -> Bool {
        selectedTreePaths.contains(row.id)
    }

    func canSelectTreeRow(_ row: DirectoryTreeRow) -> Bool {
        guard let scan else { return false }
        switch row.content {
        case .directory(let node):
            return QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root)
        case .file(let entry):
            return QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root)
        case .status:
            return false
        }
    }

    // MARK: - Logging

    func appendLog(_ line: String) {
        logStore.append(line)
    }

    func clearLogs() {
        logStore.clear()
    }

    // MARK: - Operation wrapper

    private func runOnWorkQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            workQueue.async {
                continuation.resume(returning: work())
            }
        }
    }

    private func setBusy(_ busy: Bool, status: String? = nil) {
        isBusy = busy
        if let status { statusText = status }
    }

    // MARK: - Automatic setup

    /// Automatically connects to the device service and discovers App
    /// containers, retrying up to three times before exposing manual actions.
    func startAutomaticSetup() {
        autoSetupTask?.cancel()
        autoSetupFailed = false
        autoSetupInProgress = true
        autoSetupAttempt = 0
        autoSetupTask = Task { [weak self] in
            await self?.runAutomaticSetup()
        }
    }

    private func runAutomaticSetup() async {
        for attempt in 1...AutomaticRetryPolicy.maxAttempts {
            if Task.isCancelled { return }
            autoSetupAttempt = attempt
            let didConnect = await connect(isAutomatic: true)
            if Task.isCancelled { return }
            var setupSucceeded = false
            if didConnect {
                setupSucceeded = await discoverContainers(isAutomatic: true)
            }
            if Task.isCancelled { return }
            if setupSucceeded {
                autoSetupInProgress = false
                autoSetupFailed = false
                autoSetupAttempt = 0
                statusText = L10n.text("已自动连接并枚举容器")
                if scan == nil, !targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    await scanTarget()
                }
                return
            }
            if AutomaticRetryPolicy.shouldRetry(afterAttempt: attempt) {
                let delay = AutomaticRetryPolicy.delay(afterAttempt: attempt)
                statusText = L10n.format("自动连接失败（第 %ld/%ld 次），%.1f 秒后重试...", attempt, AutomaticRetryPolicy.maxAttempts, delay)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled { return }
            }
        }
        autoSetupInProgress = false
        autoSetupFailed = true
        autoSetupAttempt = 0
        statusText = L10n.format("自动连接已尝试 %ld 次仍失败，请手动重试", AutomaticRetryPolicy.maxAttempts)
    }

    func handleAppBecameActive() {
        commandServer.retryIfNeeded()
        if (!connected || autoSetupFailed) && !autoSetupInProgress && !isBusy {
            startAutomaticSetup()
        }
    }

    // MARK: - Connect and discover

    @discardableResult
    func connect(isAutomatic: Bool = false) async -> Bool {
        guard !isBusy else { return false }
        if !isAutomatic { errorMessage = nil }
        setBusy(true, status: isAutomatic ? L10n.text("正在自动连接 VoiceShortcuts.xpc...") : L10n.text("正在连接 VoiceShortcuts.xpc..."))
        let result = await runOnWorkQueue { ModelParser.asDict(hd_connect()) }
        connected = ModelParser.bool(result, "ok")
        if connected {
            let identity = await runOnWorkQueue { ModelParser.asDict(hd_identity()) }
            let os = ModelParser.string(identity, "os")
            let build = ModelParser.string(identity, "build")
            let uid = ModelParser.int(identity, "uid")
            identityText = "os=\(os) build=\(build) uid=\(uid)"
            appendLog("connected: \(identityText)")
        } else {
            let message = ModelParser.string(result, "error")
            if !isAutomatic {
                errorMessage = message.isEmpty ? L10n.text("连接失败") : message
            }
            appendLog("connect failed: \(message)")
        }
        setBusy(false, status: connected ? L10n.text("已连接") : L10n.text("连接失败"))
        return connected
    }

    @discardableResult
    func discoverContainers(isAutomatic: Bool = false) async -> Bool {
        guard !isBusy else { return false }
        if !isAutomatic { errorMessage = nil }
        setBusy(true, status: isAutomatic ? L10n.text("正在自动枚举应用容器...") : L10n.text("正在授权容器根目录并枚举应用..."))
        let roots = [
            "/private/var/mobile/Containers/Data/Application",
        ]
        let payload = await runOnWorkQueue { () -> (notes: [String], rawApps: [[String: Any]]) in
            var notes: [String] = []
            for root in roots {
                let granted = ModelParser.asDict(hd_photos_grant(root))
                let ok = ModelParser.bool(granted, "ok")
                let detail = ok ? "ok" : (ModelParser.string(granted, "error").isEmpty
                    ? ModelParser.string(granted, "detail") : ModelParser.string(granted, "error"))
                notes.append("\(root): \(ok ? "granted" : "failed") \(detail)")
            }
            let rawApps = HDCleanDiscoverContainers()
            return (notes, rawApps)
        }

        for note in payload.notes {
            appendLog("discover \(note)")
        }
        cancelContainerSizeLoading()
        containerSizesStore.reset()
        containers = payload.rawApps.map { ModelParser.container($0) }
            .filter { $0.kind == "App" }
        if containers.isEmpty {
            if !isAutomatic {
                errorMessage = L10n.text("未发现 App 容器，请确认已连接且系统版本未修复")
            }
            discoveryNote = L10n.text("未发现 App 容器")
            setBusy(false, status: L10n.text("容器枚举失败"))
            return false
        }
        discoveryNote = L10n.format("发现 %ld 个 App 容器", containers.count)
        if targetPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let wechat = containers.first(where: { $0.identifier == "com.tencent.xin" }) {
            targetPath = wechat.path
            discoveryNote += L10n.text("，已选中微信主容器")
        }
        loadContainerSizes()
        setBusy(false, status: L10n.text("容器枚举完成"))
        return true
    }

    func loadContainerSizes() {
        cancelContainerSizeLoading()
        let targets = containers
        sizeLoadTask = Task { [weak self] in
            var pending: [String: UInt64] = [:]
            var lastFlush = Date()
            for container in targets {
                if Task.isCancelled { return }
                guard let self else { return }
                if self.containerSizesStore.sizes[container.id] != nil { continue }
                let size: UInt64 = await self.runOnWorkQueue {
                    let granted = ModelParser.asDict(hd_photos_grant(container.path))
                    if !ModelParser.bool(granted, "ok") { return 0 }
                    let usage = ModelParser.asDict(HDCleanDirectoryUsage(container.path))
                    return ModelParser.bool(usage, "ok") ? ModelParser.uint64(usage, "bytes") : 0
                }
                if Task.isCancelled { return }
                pending[container.id] = size
                if pending.count >= 8 || Date().timeIntervalSince(lastFlush) >= 0.4 {
                    self.containerSizesStore.merge(pending)
                    pending.removeAll()
                    lastFlush = Date()
                }
            }
            if !pending.isEmpty {
                self?.containerSizesStore.merge(pending)
            }
        }
    }

    func cancelContainerSizeLoading() {
        sizeLoadTask?.cancel()
        sizeLoadTask = nil
    }

    func selectContainer(_ container: InstalledContainer) {
        targetPath = container.path
        scan = nil
        scanRaw = nil
        lastResultText = ""
        resetTreeState()
        cleanupPreviewCache()
        Task { [weak self] in
            await self?.scanTarget()
        }
    }

    // MARK: - Scan

    func scanTarget() async {
        guard !isBusy else { return }
        errorMessage = nil
        let path = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            errorMessage = L10n.text("请输入目标容器路径，或先从应用列表选择")
            return
        }

        setBusy(true, status: L10n.text("正在授权并扫描目录..."))
        let granted = await runOnWorkQueue { ModelParser.asDict(hd_photos_grant(path)) }
        guard ModelParser.bool(granted, "ok") else {
            let errorText = ModelParser.string(granted, "error")
            let detailText = ModelParser.string(granted, "detail")
            let message = errorText.isEmpty ? detailText : errorText
            errorMessage = L10n.format("授权失败: %@", message.isEmpty ? L10n.text("未知错误") : message)
            appendLog("scan grant failed: \(message)")
            setBusy(false, status: L10n.text("授权失败"))
            return
        }

        let resolved = ModelParser.string(granted, "url")
        let scanPath = resolved.isEmpty ? path : resolved
        let tokenClass = ModelParser.string(granted, "tokenClass")
        appendLog("scan target: \(scanPath) token=\(tokenClass)")

        let raw = await runOnWorkQueue {
            ModelParser.asDict(HDCleanScanTree(scanPath, 16, 200_000))
        }
        guard let summary = ModelParser.scan(raw) else {
            let message = ModelParser.string(raw, "error")
            errorMessage = L10n.format("扫描失败: %@", message.isEmpty ? L10n.text("未知错误") : message)
            setBusy(false, status: L10n.text("扫描失败"))
            return
        }

        resetTreeState()
        scan = summary
        scanRaw = raw
        treeRootNodes = DirectoryTreeBuilder.build(summary.directories)
        rebuildDirectoryTreeRows()
        lastResultText = ""
        appendLog(String(format: "scan done: %.2fs bytes=%llu files=%d dirs=%d candidates=%d cleanable=%llu",
                         summary.elapsed, summary.totalBytes, summary.fileCount,
                         summary.dirCount, summary.candidates.count, summary.cleanableBytes))
        setBusy(false, status: L10n.text("扫描完成"))
    }

    // MARK: - Selection

    func toggleTreeSelection(_ path: String) {
        guard let scan else { return }
        let directoryPaths = Set(scan.directories.map(\.path))
        selectedTreePaths = TreeSelectionPolicy.toggle(path: path,
                                                       selected: selectedTreePaths,
                                                       directoryPaths: directoryPaths)
    }

    func clearTreeSelection() {
        selectedTreePaths.removeAll()
    }

    func toggleSelectAllTreeCandidates() {
        guard let scan else { return }
        let candidatePaths = Set(scan.candidates.map(\.path))
        guard !candidatePaths.isEmpty else { return }
        if candidatePaths.isSubset(of: selectedTreePaths) {
            selectedTreePaths.subtract(candidatePaths)
        } else {
            selectedTreePaths = candidatePaths
        }
    }

    // MARK: - Clean

    private func performDelete(paths: [String]) async -> CleanActionResult? {
        guard !isBusy else { return nil }
        guard !paths.isEmpty else {
            errorMessage = L10n.text("请先选择要删除的目录")
            return nil
        }
        errorMessage = nil
        setBusy(true, status: L10n.text("正在清理选中目录..."))
        let raw = await runOnWorkQueue {
            ModelParser.asDict(HDCleanDeleteItems(paths))
        }
        let result = ModelParser.cleanResult(raw)
        lastResultText = describe(result)
        recordDeletionResult(result)

        for item in result.results where !item.allowed {
            appendLog("delete rejected: \(item.path) reason=\(item.reason)")
        }
        appendLog(String(format: "delete done: bytes=%llu files=%d dirs=%d skippedProtected=%d errors=%d",
                         result.totalReclaimedBytes, result.totalFiles,
                         result.totalDirs, result.totalSkippedProtected, result.totalErrors))
        setBusy(false, status: L10n.text("清理完成"))
        return result
    }

    private func recordDeletionResult(_ result: CleanActionResult) {
        let deltas = DeletionStatsAggregator.deltas(from: result) { path in
            HDCleanContainerPathForPath(path)
        }
        guard !deltas.isEmpty else { return }
        var next = deletionStatsByContainer
        for (containerPath, delta) in deltas {
            next[containerPath, default: DeletionStats()] = (next[containerPath] ?? DeletionStats()) + delta
        }
        deletionStatsByContainer = next
        saveDeletionStats()
        for (containerPath, delta) in deltas {
            let containerStats = next[containerPath] ?? DeletionStats()
            appendLog(String(format: "deletion stats: container=%@ appBytes=%llu totalBytes=%llu bytes=%llu files=%d dirs=%d ops=%d",
                             containerPath, containerStats.bytes, totalDeletionStats.bytes,
                             delta.bytes, delta.files, delta.directories, containerStats.operations))
        }
    }

    private func saveDeletionStats() {
        do {
            try DeletionStatsStore.save(deletionStatsByContainer, to: deletionStatsURL)
        } catch {
            appendLog("deletion stats save failed: \(error.localizedDescription)")
        }
    }

    private func describe(_ result: CleanActionResult) -> String {
        let bytes = Self.formatBytes(result.totalReclaimedBytes)
        var text = L10n.format("清理结果：已释放 %@，删除文件 %ld 个，目录 %ld 个", bytes, result.totalFiles, result.totalDirs)
        if result.totalErrors > 0 {
            text += L10n.format("；错误 %ld 个", result.totalErrors)
        }
        if let rejected = result.results.first(where: { !$0.allowed }) {
            text += L10n.format("；被拒绝: %@（%@）", rejected.path, rejected.reason)
        }
        return text
    }

    private func offsetParameter(_ params: [String: Any]) -> UInt64? {
        if let number = params["offset"] as? NSNumber { return number.uint64Value }
        if let value = params["offset"] as? UInt64 { return value }
        if let text = params["offset"] as? String, let value = UInt64(text) { return value }
        return nil
    }

    func deleteSelectedTreeItems() async {
        guard let scan else {
            errorMessage = L10n.text("请先扫描目标容器")
            return
        }
        let selection = selectedTreeSelection
        guard !selection.isEmpty else {
            errorMessage = L10n.text("请先选择需要删除的目录或文件")
            return
        }
        for node in selection.directories {
            guard !QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath) else {
                errorMessage = L10n.format("沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除：%@", node.relativePath)
                return
            }
            guard QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root) else {
                errorMessage = L10n.text("目标目录不在当前扫描范围内")
                return
            }
        }
        for entry in selection.files {
            guard QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root) else {
                errorMessage = L10n.text("目标文件不在当前扫描范围内")
                return
            }
        }
        guard let result = await performDelete(paths: selection.paths) else { return }
        let summary = lastResultText
        if result.ok || result.totalFiles > 0 || result.totalDirs > 0 {
            await scanTarget()
            lastResultText = summary
        }
        appendLog(String(format: "batch delete: dirs=%d files=%d ok=%d",
                         selection.directories.count, selection.files.count, result.ok ? 1 : 0))
        if result.ok {
            statusText = L10n.text("批量删除完成")
        } else {
            statusText = L10n.text("批量删除未完成")
            if let rejected = result.results.first(where: { !$0.allowed }) {
                errorMessage = L10n.format("删除失败：%@", rejected.reason)
            } else if result.totalErrors > 0 {
                errorMessage = L10n.format("删除未完成：存在 %ld 个错误", result.totalErrors)
            }
        }
    }

    // MARK: - Directory tree quick delete

    func quickDeleteDirectory(_ node: DirectoryNode) async {
        guard let scan else {
            errorMessage = L10n.text("请先扫描目标容器")
            return
        }
        if QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath) {
            errorMessage = L10n.text("沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除")
            return
        }
        guard QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root) else {
            errorMessage = L10n.text("目标目录不在当前扫描范围内")
            return
        }
        await performQuickDelete(paths: [node.path], label: node.relativePath)
    }

    func quickDeleteFile(_ entry: RemoteEntry) async {
        guard let scan else {
            errorMessage = L10n.text("请先扫描目标容器")
            return
        }
        guard QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root) else {
            errorMessage = L10n.text("目标文件不在当前扫描范围内")
            return
        }
        await performQuickDelete(paths: [entry.path], label: entry.name)
    }

    private func performQuickDelete(paths: [String], label: String) async {
        guard let result = await performDelete(paths: paths) else { return }
        let summary = lastResultText
        if result.ok || result.totalFiles > 0 || result.totalDirs > 0 {
            await scanTarget()
            lastResultText = summary
        }
        appendLog("quick delete: \(label) ok=\(result.ok ? 1 : 0)")
        if result.ok {
            statusText = L10n.text("快速删除完成")
        } else {
            statusText = L10n.text("快速删除未完成")
            if let rejected = result.results.first(where: { !$0.allowed }) {
                errorMessage = L10n.format("删除失败：%@", rejected.reason)
            } else if result.totalErrors > 0 {
                errorMessage = L10n.format("删除未完成：存在 %ld 个错误", result.totalErrors)
            }
        }
    }

    // MARK: - Export

    func exportReport() async {
        guard !isBusy else { return }
        guard let raw = scanRaw else {
            errorMessage = L10n.text("请先扫描目标容器")
            return
        }
        errorMessage = nil
        setBusy(true, status: L10n.text("正在导出扫描报告..."))
        let result = await runOnWorkQueue {
            ModelParser.asDict(HDCleanExportReport(raw, "clean-report"))
        }
        let parsed = ModelParser.exportResult(result)
        if parsed.ok, let path = parsed.path {
            shareItem = ShareItem(url: URL(fileURLWithPath: path))
            lastResultText = L10n.format("扫描报告已导出：%@（%@）", path, Self.formatBytes(parsed.bytes))
        } else {
            errorMessage = L10n.format("导出失败: %@", parsed.error ?? L10n.text("未知错误"))
        }
        setBusy(false, status: L10n.text("导出完成"))
    }

    func exportCandidate(_ node: DirectoryNode) async {
        guard !isBusy else { return }
        errorMessage = nil
        setBusy(true, status: L10n.format("正在导出 %@...", node.relativePath))
        let result = await runOnWorkQueue {
            ModelParser.asDict(HDCleanExportItem(node.path, node.relativePath))
        }
        let parsed = ModelParser.exportResult(result)
        if parsed.ok, let path = parsed.path {
            shareItem = ShareItem(url: URL(fileURLWithPath: path))
            lastResultText = L10n.format("已导出到应用 Documents：%@（%@）", path, Self.formatBytes(parsed.bytes))
        } else {
            errorMessage = L10n.format("导出失败: %@", parsed.error ?? L10n.text("未知错误"))
        }
        setBusy(false, status: L10n.text("导出完成"))
    }

    // MARK: - Remote Mac commands

    private func grantForPath(_ rawPath: String) async -> [String: Any]? {
        let path = HDCleanPolicyNormalizePath(rawPath)
        guard !path.isEmpty, HDCleanPolicyMatchedRoot(path) != nil else {
            return ["ok": false, "error": "path is outside allowed container roots"]
        }
        guard let container = HDCleanContainerPathForPath(path) else {
            return ["ok": false, "error": "cannot resolve container path"]
        }
        let granted = await runOnWorkQueue { ModelParser.asDict(hd_photos_grant(container)) }
        guard ModelParser.bool(granted, "ok") else {
            let errorText = ModelParser.string(granted, "error")
            let detailText = ModelParser.string(granted, "detail")
            let message = errorText.isEmpty ? detailText : errorText
            return ["ok": false, "error": "grant failed: \(message.isEmpty ? "unknown error" : message)"]
        }
        return nil
    }

    private func containerDictionary(_ container: InstalledContainer) -> [String: Any] {
        [
            "uuid": container.uuid,
            "identifier": container.identifier,
            "displayName": container.displayName,
            "kind": container.kind,
            "path": container.path,
        ]
    }

    func handleRemoteCommand(command: String, params: [String: Any]) async -> [String: Any] {
        appendLog("remote command: \(command)")
        switch command {
        case "ping":
            return [
                "ok": true,
                "app": "ZTAppClean",
                "version": "1.0",
                "port": Int(commandServer.port),
                "clients": commandServer.clientCount,
            ]

        case "status":
            return [
                "ok": true,
                "connected": connected,
                "identity": identityText,
                "targetPath": targetPath,
                "port": Int(commandServer.port),
                "clients": commandServer.clientCount,
            ]

        case "identity":
            let identity = await runOnWorkQueue { ModelParser.asDict(hd_identity()) }
            var result = identity
            result["ok"] = true
            return result

        case "connect":
            await connect()
            if connected {
                return ["ok": true, "connected": true, "identity": identityText]
            }
            return [
                "ok": false,
                "connected": false,
                "error": errorMessage ?? "connect failed",
            ]

        case "discover":
            await discoverContainers()
            let list = containers.map(containerDictionary)
            if list.isEmpty {
                return [
                    "ok": false,
                    "containers": [],
                    "note": discoveryNote,
                    "error": errorMessage ?? "no containers discovered",
                ]
            }
            return [
                "ok": true,
                "containers": list,
                "note": discoveryNote,
            ]

        case "size":
            let path = BridgeProtocol.string(params, "path")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            if let failure = await grantForPath(path) { return failure }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanDirectoryUsage(path))
            }

        case "scan":
            let path = BridgeProtocol.string(params, "path").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            guard HDCleanPolicyMatchedRoot(path) != nil else {
                return ["ok": false, "error": "path is outside allowed container roots"]
            }
            targetPath = path
            await scanTarget()
            if let raw = scanRaw, ModelParser.bool(raw, "ok") {
                return raw
            }
            return ["ok": false, "error": errorMessage ?? "scan failed"]

        case "delete":
            let paths = (params["paths"] as? [String]) ?? []
            guard !paths.isEmpty else { return ["ok": false, "error": "missing paths", "results": []] }
            let legacyDryRun: Bool
            if let value = params["dryRun"] as? Bool {
                legacyDryRun = value
            } else if let number = params["dryRun"] as? NSNumber {
                legacyDryRun = number.boolValue
            } else {
                legacyDryRun = false
            }
            if legacyDryRun {
                return ["ok": false, "error": "dry-run is not supported", "results": []]
            }
            for path in paths {
                if let failure = await grantForPath(path) {
                    return failure
                }
            }
            let raw = await runOnWorkQueue {
                ModelParser.asDict(HDCleanDeleteItems(paths))
            }
            let result = ModelParser.cleanResult(raw)
            lastResultText = describe(result)
            recordDeletionResult(result)
            appendLog(String(format: "remote delete: paths=%d", paths.count))
            return raw

        case "list":
            let path = BridgeProtocol.string(params, "path")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path", "entries": []] }
            if let failure = await grantForPath(path) { return failure }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanListDirectory(path))
            }

        case "read":
            let path = BridgeProtocol.string(params, "path")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            if let failure = await grantForPath(path) { return failure }
            let maxBytes = BridgeProtocol.int(params, "maxBytes")
            let limit = UInt(maxBytes > 0 ? maxBytes : 32 * 1024 * 1024)
            if let offset = offsetParameter(params) {
                return await runOnWorkQueue {
                    ModelParser.asDict(HDCleanReadFileChunk(path, offset, limit))
                }
            }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanReadFile(path, limit))
            }

        case "write":
            let path = BridgeProtocol.string(params, "path")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            guard let base64 = params["data"] as? String,
                  let data = Data(base64Encoded: base64) else {
                return ["ok": false, "error": "missing or invalid base64 data"]
            }
            if let failure = await grantForPath(path) { return failure }
            if let offset = offsetParameter(params) {
                return await runOnWorkQueue {
                    ModelParser.asDict(HDCleanWriteFileChunk(path, offset, data))
                }
            }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanWriteFile(path, data))
            }

        case "mkdir":
            let path = BridgeProtocol.string(params, "path")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            if let failure = await grantForPath(path) { return failure }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanCreateDirectory(path))
            }

        case "symlink":
            let path = BridgeProtocol.string(params, "path")
            let target = BridgeProtocol.string(params, "target")
            guard !path.isEmpty else { return ["ok": false, "error": "missing path"] }
            guard !target.isEmpty else { return ["ok": false, "error": "missing symlink target"] }
            if let failure = await grantForPath(path) { return failure }
            return await runOnWorkQueue {
                ModelParser.asDict(HDCleanCreateSymlink(path, target))
            }

        default:
            return ["ok": false, "error": "unknown command: \(command)"]
        }
    }

    // MARK: - Directory tree

    private func resetTreeState() {
        treeLoadGeneration += 1
        treeRootNodes = []
        directoryTreeRows = []
        expandedTreeDirectories.removeAll()
        selectedTreePaths.removeAll()
        treeEntriesByDirectory.removeAll()
        treeLoadingPaths.removeAll()
        treeErrors.removeAll()
    }

    private func rebuildDirectoryTreeRows() {
        directoryTreeRows = DirectoryTreeBuilder.flattenedRows(
            treeRootNodes,
            expanded: expandedTreeDirectories,
            entriesByDirectory: treeEntriesByDirectory,
            loadingPaths: treeLoadingPaths,
            errors: treeErrors
        )
    }

    func toggleTreeDirectory(_ node: DirectoryNode) {
        if expandedTreeDirectories.contains(node.path) {
            expandedTreeDirectories.remove(node.path)
            rebuildDirectoryTreeRows()
        } else {
            expandedTreeDirectories.insert(node.path)
            rebuildDirectoryTreeRows()
            loadTreeEntriesIfNeeded(for: node.path)
        }
    }

    func loadTreeEntriesIfNeeded(for path: String) {
        guard treeEntriesByDirectory[path] == nil, !treeLoadingPaths.contains(path) else { return }
        let generation = treeLoadGeneration
        treeLoadingPaths.insert(path)
        treeErrors[path] = nil
        rebuildDirectoryTreeRows()
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.loadTreeEntriesOnWorkQueue(path: path)
            guard self.treeLoadGeneration == generation else { return }
            self.treeLoadingPaths.remove(path)
            if let error = outcome.error {
                self.treeErrors[path] = error
            } else {
                self.treeEntriesByDirectory[path] = outcome.entries
            }
            self.rebuildDirectoryTreeRows()
        }
    }

    private func loadTreeEntriesOnWorkQueue(path: String) async -> (entries: [RemoteEntry], error: String?) {
        await runOnWorkQueue {
            guard let container = HDCleanContainerPathForPath(path) else {
                return ([], L10n.text("路径不在允许的容器根目录内"))
            }
            let granted = ModelParser.asDict(hd_photos_grant(container))
            guard ModelParser.bool(granted, "ok") else {
                let errorText = ModelParser.string(granted, "error")
                let detailText = ModelParser.string(granted, "detail")
                let message = errorText.isEmpty ? detailText : errorText
                return ([], message.isEmpty ? L10n.text("容器授权失败") : L10n.format("容器授权失败：%@", message))
            }
            let raw = ModelParser.asDict(HDCleanListDirectory(path))
            guard ModelParser.bool(raw, "ok") else {
                let message = ModelParser.string(raw, "error")
                return ([], message.isEmpty ? L10n.text("无法读取目录") : message)
            }
            let rawEntries = raw["entries"] as? [[String: Any]] ?? []
            return (DirectoryTreeBuilder.parseRemoteEntries(rawEntries), nil)
        }
    }

    // MARK: - File quick preview

    func cleanupPreviewCache() {
        previewItem = nil
        try? FileManager.default.removeItem(at: previewTempRoot)
    }

    func previewFile(_ entry: RemoteEntry) async {
        guard !isBusy, !entry.isDirectory, previewLoadingPath == nil else { return }
        errorMessage = nil
        previewLoadingPath = entry.path
        cleanupPreviewCache()
        setBusy(true, status: L10n.format("正在准备预览：%@", entry.name))

        let root = previewTempRoot
        let fileName = FilePreviewSupport.sanitizedFileName(entry.name)
        let outcome: (item: FilePreviewItem?, error: String?) = await runOnWorkQueue {
            let fm = FileManager.default
            try? fm.removeItem(at: root)
            let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return (nil, error.localizedDescription)
            }

            guard let container = HDCleanContainerPathForPath(entry.path) else {
                try? fm.removeItem(at: directory)
                return (nil, L10n.text("路径不在允许的容器根目录内"))
            }
            let granted = ModelParser.asDict(hd_photos_grant(container))
            guard ModelParser.bool(granted, "ok") else {
                try? fm.removeItem(at: directory)
                let errorText = ModelParser.string(granted, "error")
                let detailText = ModelParser.string(granted, "detail")
                let message = errorText.isEmpty ? detailText : errorText
                return (nil, message.isEmpty ? L10n.text("容器授权失败") : L10n.format("容器授权失败：%@", message))
            }

            let fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
            guard fm.createFile(atPath: fileURL.path, contents: nil) else {
                try? fm.removeItem(at: directory)
                return (nil, L10n.text("无法创建预览临时文件"))
            }

            do {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                var offset: UInt64 = 0
                var totalSize: UInt64 = 0
                while true {
                    let raw = ModelParser.asDict(HDCleanReadFileChunk(entry.path, offset, FilePreviewSupport.chunkBytes))
                    guard ModelParser.bool(raw, "ok") else {
                        let message = ModelParser.string(raw, "error")
                        throw PreviewLoadError.message(message.isEmpty ? L10n.text("读取文件失败") : message)
                    }
                    if offset == 0 {
                        totalSize = ModelParser.uint64(raw, "size")
                        if totalSize > FilePreviewSupport.maxPreviewBytes {
                            throw PreviewLoadError.message(
                                L10n.format("文件过大（%@），暂不支持快速预览", Self.formatBytes(totalSize))
                            )
                        }
                    }
                    guard let base64 = raw["data"] as? String,
                          let chunk = Data(base64Encoded: base64) else {
                        throw PreviewLoadError.message(L10n.text("读取到的文件数据无效"))
                    }
                    try handle.write(contentsOf: chunk)
                    let length = ModelParser.uint64(raw, "length")
                    offset += UInt64(chunk.count)
                    if length == 0 || chunk.isEmpty || offset >= totalSize {
                        break
                    }
                }
                return (FilePreviewItem(url: fileURL, name: entry.name, tempDirectory: directory), nil)
            } catch {
                try? fm.removeItem(at: directory)
                return (nil, error.localizedDescription)
            }
        }

        previewLoadingPath = nil
        setBusy(false, status: outcome.item == nil ? L10n.text("预览失败") : L10n.text("预览准备完成"))
        if let item = outcome.item {
            previewItem = item
            statusText = L10n.text("预览已打开")
        } else {
            let message = outcome.error ?? L10n.text("未知错误")
            cleanupPreviewCache()
            errorMessage = L10n.format("预览失败：%@", message)
            appendLog("preview failed: \(entry.path) error=\(message)")
        }
    }

    // MARK: - Formatting

    static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
