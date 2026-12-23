//
//  CleanerViewModel.swift
//  SodaClean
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
    @Published private(set) var busyKind: BusyKind?

    enum BusyKind {
        case scan
        case delete
        case other
    }

    var isDeleting: Bool { busyKind == .delete }
    var isRefreshing: Bool { busyKind == .scan }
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
    @Published private(set) var treeSelection: TreeDeleteSelection = .empty
    @Published private(set) var isTreeBuilding: Bool = false
    @Published private(set) var deletionStatsByContainer: [String: DeletionStats] = [:]
    @Published private(set) var deletionRecords: [DeletionRecord] = []
    @Published var previewItem: FilePreviewItem?
    @Published var previewLoadingPath: String?

    let commandServer: CommandServer
    let ruleSourceStore = RuleSourceStore()
    private let deletionStatsURL: URL
    private let deletionRecordsURL: URL
    let logStore = LogStore()
    let containerSizesStore = ContainerSizeStore()

    private let workQueue = DispatchQueue(label: "com.zt.appclean.work", qos: .userInitiated)
    private let safetyRules = SafetyRuleRepository()
    private var loadedSafetyRules: LoadedSafetyRules?
    private var safetyMatcher: SafetyRuleMatcher?
    private var safetyBundleId: String = ""
    private var scanRaw: [String: Any]?
    private var sizeLoadTask: Task<Void, Never>?
    private var autoSetupTask: Task<Void, Never>?
    private var pendingScanTask: Task<Void, Never>?
    private var scanGeneration: Int = 0
    private var treeLoadGeneration: Int = 0
    private var treeRowGeneration: Int = 0
    private var treeRootNodes: [DirectoryTreeNode] = []
    private var treeEntriesByDirectory: [String: [RemoteEntry]] = [:]
    private var treeLoadingPaths: Set<String> = []
    private var treeErrors: [String: String] = [:]
    private var directoryByPath: [String: DirectoryNode] = [:]
    private var directoryPathSet: Set<String> = []
    private var fileByPath: [String: RemoteEntry] = [:]
    private var safetyByPath: [String: SafetyAssessment] = [:]

    private var previewTempRoot: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(FilePreviewSupport.tempDirectoryName, isDirectory: true)
    }

    init() {
        deletionStatsURL = DeletionStatsStore.defaultURL()
        deletionStatsByContainer = DeletionStatsStore.load(from: deletionStatsURL)
        deletionRecordsURL = DeletionRecordStore.defaultURL()
        deletionRecords = DeletionRecordStore.load(from: deletionRecordsURL)
        commandServer = CommandServer(serviceName: "SodaClean-\(DeviceDisplayName.current)")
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

    private static func normalizedPath(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }

    var selectedContainer: InstalledContainer? {
        let target = Self.normalizedPath(targetPath)
        guard !target.isEmpty else { return nil }
        return containers.first { Self.normalizedPath($0.path) == target }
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

    func deletionRecords(for container: InstalledContainer) -> [DeletionRecord] {
        let target = Self.normalizedPath(container.path)
        return deletionRecords
            .filter { Self.normalizedPath($0.containerPath) == target }
            .sorted { $0.date < $1.date }
    }

    var selectedContainerDeletionStats: DeletionStats {
        guard let container = selectedContainer else { return DeletionStats() }
        return deletionStats(for: container)
    }

    var selectedTreeSelection: TreeDeleteSelection {
        treeSelection
    }

    var defaultSelectableCandidates: [DirectoryNode] {
        scan?.candidates.filter { ($0.safety?.decision ?? .allow) != .review } ?? []
    }

    var defaultSelectableRuleMatches: [RuleMatchItem] {
        scan?.ruleMatches.filter { item in
            let decision = item.safety?.decision ?? .allow
            return decision == .allow
        } ?? []
    }

    private func rebuildTreeSelection() {
        guard let scan else {
            treeSelection = .empty
            return
        }
        var directories = selectedTreePaths.compactMap { directoryByPath[$0] }
        var files = selectedTreePaths.compactMap { fileByPath[$0] }
        let fixedDirectories = directories.filter {
            QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath)
        }
        if !fixedDirectories.isEmpty {
            directories.removeAll {
                QuickDeletePolicy.isFixedSandboxDirectory(relativePath: $0.relativePath)
            }
            for fixed in fixedDirectories {
                let children = directoryByPath.values.filter { node in
                    (node.path as NSString).deletingLastPathComponent == fixed.path
                        && QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots)
                        && safetyAssessment(forPath: node.path)?.decision != .deny
                }
                directories.append(contentsOf: children)
                if let entries = treeEntriesByDirectory[fixed.path] {
                    files.append(contentsOf: entries.filter { entry in
                        !entry.isDirectory
                            && QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots)
                            && safetyAssessment(forPath: entry.path)?.decision != .deny
                    })
                }
            }
        }
        treeSelection = TreeSelectionPolicy.selection(selectedDirectories: directories,
                                                      selectedFiles: files,
                                                      scanRoot: scan.root,
                                                      groupRoots: scan.groupRoots)
    }

    func canSelectRuleMatch(_ item: RuleMatchItem) -> Bool {
        guard let scan, item.safety?.decision != .deny else { return false }
        if item.isDirectory {
            guard let node = directoryByPath[item.path] else { return false }
            return QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots)
        }
        return QuickDeletePolicy.canDeleteFile(item.remoteEntry, scanRoot: scan.root, groupRoots: scan.groupRoots)
    }

    func isTreeRowSelected(_ row: DirectoryTreeRow) -> Bool {
        if selectedTreePaths.contains(row.id) { return true }
        return selectedDirectoryPaths.contains { row.id.hasPrefix($0 + "/") }
    }

    private var selectedDirectoryPaths: Set<String> {
        Set(selectedTreePaths.filter { directoryPathSet.contains($0) })
    }

    func canSelectTreeRow(_ row: DirectoryTreeRow) -> Bool {
        guard let scan else { return false }
        switch row.content {
        case .directory(let node):
            guard safetyAssessment(forPath: node.path)?.decision != .deny else { return false }
            if QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath) {
                return true
            }
            return QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots)
        case .file(let entry):
            guard safetyAssessment(forPath: entry.path)?.decision != .deny else { return false }
            return QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots)
        case .status:
            return false
        }
    }

    func safetyAssessment(forPath path: String) -> SafetyAssessment? {
        if let cached = safetyByPath[path] { return cached }
        guard let scan, let safetyMatcher else { return nil }
        let roots = [scan.root] + scan.groupRoots
        var matchedRoot: String?
        for rawRoot in roots {
            var root = rawRoot
            while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
            if path.hasPrefix(root + "/") {
                matchedRoot = root
                break
            }
        }
        guard let root = matchedRoot else { return nil }
        let relative = String(path.dropFirst(root.count + 1))
        let node = directoryByPath[path]
        let generic = node.map { $0.cleanable && HDCleanPolicyIsCleanupCandidateName($0.name) } ?? false
        let assessment = safetyMatcher.assessment(relativePath: relative,
                                                  protectedFiles: node?.protectedFiles ?? 0,
                                                  genericAllowed: generic)
        safetyByPath[path] = assessment
        return assessment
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

    private func setBusy(_ busy: Bool, status: String? = nil, kind: BusyKind = .other) {
        isBusy = busy
        busyKind = busy ? kind : nil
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
                errorMessage = message.isEmpty ? L10n.text("连接失败") : UserFacingErrorText.localized(message)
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
        let displayNames = await safetyRules.loadAppNames()
        if !displayNames.isEmpty {
            appendLog("app names loaded: \(displayNames.count)")
        }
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
            let rawApps = HDCleanDiscoverContainersWithDisplayNames(displayNames)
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
                let groupPaths = container.groupContainerPaths
                let size: UInt64 = await self.runOnWorkQueue {
                    let granted = ModelParser.asDict(hd_photos_grant(container.path))
                    if !ModelParser.bool(granted, "ok") { return 0 }
                    for group in groupPaths {
                        _ = hd_photos_grant(group)
                    }
                    let usage = ModelParser.asDict(HDCleanDirectoryUsageForContainer(container.path, groupPaths))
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

    private func updateContainerSize(for path: String, bytes: UInt64) {
        let normalized = Self.normalizedPath(path)
        guard let container = containers.first(where: {
            Self.normalizedPath($0.path) == normalized
        }) else { return }
        containerSizesStore.merge([container.id: bytes])
    }

    func prepareContainer(_ container: InstalledContainer) {
        let expectedPath = Self.normalizedPath(container.path)
        if Self.normalizedPath(targetPath) == expectedPath,
           scan != nil || isBusy || pendingScanTask != nil {
            return
        }
        selectContainer(container)
    }

    func selectContainer(_ container: InstalledContainer) {
        pendingScanTask?.cancel()
        pendingScanTask = nil
        scanGeneration += 1
        errorMessage = nil
        targetPath = container.path
        scan = nil
        scanRaw = nil
        loadedSafetyRules = nil
        safetyMatcher = nil
        lastResultText = ""
        resetTreeState()
        cleanupPreviewCache()
        scheduleScanForCurrentTarget()
    }

    private func scheduleScanForCurrentTarget() {
        pendingScanTask?.cancel()
        let expectedPath = Self.normalizedPath(targetPath)
        let expectedGeneration = scanGeneration
        pendingScanTask = Task { [weak self] in
            while let self, self.isBusy {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let self, !Task.isCancelled,
                  self.scanGeneration == expectedGeneration,
                  Self.normalizedPath(self.targetPath) == expectedPath else { return }
            self.pendingScanTask = nil
            await self.scanTarget()
        }
    }

    // MARK: - Scan

    func scanTarget() async {
        guard !isBusy else { return }
        pendingScanTask?.cancel()
        pendingScanTask = nil
        errorMessage = nil
        let path = targetPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            errorMessage = L10n.text("请输入目标容器路径，或先从应用列表选择")
            return
        }

        scanGeneration += 1
        let generation = scanGeneration
        let requestedPath = Self.normalizedPath(path)
        func isCurrentRequest() -> Bool {
            generation == scanGeneration && Self.normalizedPath(targetPath) == requestedPath
        }

        setBusy(true, status: L10n.text("正在授权并扫描目录..."), kind: .scan)
        let bundleId = selectedContainer?.identifier ?? ""
        let ruleSources = ruleSourceStore.sources
        let rulesTask = Task { await safetyRules.load(bundleId: bundleId, sources: ruleSources) }
        let granted = await runOnWorkQueue { ModelParser.asDict(hd_photos_grant(path)) }
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        guard ModelParser.bool(granted, "ok") else {
            let errorText = ModelParser.string(granted, "error")
            let detailText = ModelParser.string(granted, "detail")
            let message = errorText.isEmpty ? detailText : errorText
            errorMessage = L10n.format("授权失败: %@", message.isEmpty ? L10n.text("未知错误") : UserFacingErrorText.localized(message))
            appendLog("scan grant failed: \(message)")
            setBusy(false, status: L10n.text("授权失败"))
            return
        }

        let resolved = ModelParser.string(granted, "url")
        let scanPath = resolved.isEmpty ? path : resolved
        let tokenClass = ModelParser.string(granted, "tokenClass")
        appendLog("scan target: \(scanPath) token=\(tokenClass)")

        let scanContainer = containers.first {
            Self.normalizedPath($0.path) == requestedPath
        } ?? selectedContainer
        let groupRoots = scanContainer?.groupContainerPaths ?? []
        let raw = await runOnWorkQueue {
            for group in groupRoots {
                _ = hd_photos_grant(group)
            }
            return ModelParser.asDict(HDCleanScanTreeWithExtraRoots(scanPath, groupRoots, 16, 200_000))
        }
        let loadedRules = await rulesTask.value
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        let baseSummary = ModelParser.scan(raw)
        let fileMatches = await runOnWorkQueue { () -> [RuleMatchItem] in
            guard let baseSummary else { return [] }
            return SafetyRuleTargetResolver.resolve(root: baseSummary.root,
                                                    extraRoots: baseSummary.groupRoots,
                                                    directories: baseSummary.directories,
                                                    loaded: loadedRules)
        }
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        let enrichedRaw = SafetyScanEnricher.enrich(raw: raw,
                                                    bundleId: bundleId,
                                                    loaded: loadedRules,
                                                    fileMatches: fileMatches) { name in
            HDCleanPolicyIsCleanupCandidateName(name)
        }
        guard let summary = ModelParser.scan(enrichedRaw) else {
            let message = ModelParser.string(enrichedRaw, "error")
            errorMessage = L10n.format("扫描失败: %@", message.isEmpty ? L10n.text("未知错误") : UserFacingErrorText.localized(message))
            setBusy(false, status: L10n.text("扫描失败"))
            return
        }

        resetTreeState()
        scan = summary
        scanRaw = enrichedRaw
        updateContainerSize(for: summary.root, bytes: summary.totalBytes)
        loadedSafetyRules = loadedRules
        safetyMatcher = SafetyRuleMatcher(rules: loadedRules.rules)
        safetyBundleId = bundleId
        for source in ruleSourceStore.sources {
            let error = loadedRules.statuses[source.id.uuidString] ?? ""
            ruleSourceStore.updateStatus(for: source.id,
                                         error: error.isEmpty ? nil : error,
                                         fetchedAt: loadedRules.fetchedAt[source.id.uuidString])
        }

        let caches = await runOnWorkQueue {
            let directories = Dictionary(uniqueKeysWithValues: summary.directories.map { ($0.path, $0) })
            var safety: [String: SafetyAssessment] = [:]
            for node in summary.directories {
                if let assessment = node.safety { safety[node.path] = assessment }
            }
            var files: [String: RemoteEntry] = [:]
            for item in summary.ruleMatches where !item.isDirectory {
                files[item.path] = item.remoteEntry
                if let assessment = item.safety { safety[item.path] = assessment }
            }
            return (directories, Set(directories.keys), safety, files)
        }
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        directoryByPath = caches.0
        directoryPathSet = caches.1
        safetyByPath = caches.2
        fileByPath = caches.3

        isTreeBuilding = true
        let rootNodes = await runOnWorkQueue {
            DirectoryTreeBuilder.build(summary.directories)
        }
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        let initialRows = await runOnWorkQueue {
            DirectoryTreeBuilder.flattenedRows(rootNodes,
                                               expanded: [],
                                               entriesByDirectory: [:],
                                               loadingPaths: [],
                                               errors: [:])
        }
        guard isCurrentRequest() else {
            setBusy(false)
            return
        }
        treeRootNodes = rootNodes
        directoryTreeRows = initialRows
        isTreeBuilding = false
        rebuildTreeSelection()
        lastResultText = ""
        appendLog(String(format: "scan done: %.2fs bytes=%llu files=%d dirs=%d candidates=%d cleanable=%llu",
                         summary.elapsed, summary.totalBytes, summary.fileCount,
                         summary.dirCount, summary.candidates.count, summary.cleanableBytes))
        appendLog(String(format: "safety rules: source=%@ bundle=%@ rules=%d errors=%d",
                         loadedRules.source.rawValue, bundleId, loadedRules.rules.count, loadedRules.errors.count))
        setBusy(false, status: L10n.text("扫描完成"))
    }

    // MARK: - Selection

    func toggleTreeSelection(_ path: String) {
        guard scan != nil else { return }
        selectedTreePaths = TreeSelectionPolicy.toggle(path: path,
                                                       selected: selectedTreePaths,
                                                       directoryPaths: directoryPathSet)
        rebuildTreeSelection()
    }

    func toggleDirectorySelection(_ node: DirectoryNode) async {
        guard scan != nil else { return }
        if QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath),
           !selectedTreePaths.contains(node.path) {
            if !expandedTreeDirectories.contains(node.path) {
                expandedTreeDirectories.insert(node.path)
                rebuildDirectoryTreeRows(showLoading: false)
            }
            await ensureTreeEntriesLoaded(for: node.path)
        }
        toggleTreeSelection(node.path)
    }

    func selectAllTreeCandidates() {
        let paths = Set(defaultSelectableCandidates.map(\.path))
        guard !paths.isEmpty else { return }
        selectedTreePaths.formUnion(paths)
        rebuildTreeSelection()
    }

    func selectAllRuleMatches() {
        let paths = Set(defaultSelectableRuleMatches.map(\.path))
        guard !paths.isEmpty else { return }
        selectedTreePaths.formUnion(paths)
        rebuildTreeSelection()
    }

    func clearTreeSelection() {
        selectedTreePaths.removeAll()
        rebuildTreeSelection()
    }

    // MARK: - Clean

    private func performDelete(paths: [String]) async -> CleanActionResult? {
        guard !isBusy else { return nil }
        guard !paths.isEmpty else {
            errorMessage = L10n.text("请先选择要删除的目录")
            return nil
        }
        let denied = paths.filter { safetyAssessment(forPath: $0)?.decision == .deny }
        guard denied.isEmpty else {
            errorMessage = L10n.format("删除被安全规则拒绝：%@", denied.joined(separator: L10n.text("、")))
            return nil
        }
        errorMessage = nil
        setBusy(true, status: L10n.text("正在清理选中目录..."), kind: .delete)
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
        recordDeletionHistory(result)
        let currentContainers = containers
        let deltas = DeletionStatsAggregator.deltas(from: result) { path in
            ContainerDeletionAttributor.resolve(path: path, containers: currentContainers)?.containerPath
                ?? HDCleanContainerPathForPath(path)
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

    private func recordDeletionHistory(_ result: CleanActionResult) {
        let deleted = result.results.filter {
            $0.allowed && ($0.files > 0 || $0.dirs > 0 || $0.reclaimedBytes > 0)
        }
        guard !deleted.isEmpty else { return }

        var grouped: [String: [DeletionRecordedItem]] = [:]
        for item in deleted {
            let attribution: ContainerDeletionAttribution
            if let resolved = ContainerDeletionAttributor.resolve(path: item.path, containers: containers) {
                attribution = resolved
            } else if let fallbackRoot = HDCleanContainerPathForPath(item.path) {
                attribution = ContainerDeletionAttribution(containerPath: fallbackRoot,
                                                           relativePath: relativePath(item.path, in: fallbackRoot))
            } else {
                continue
            }
            let containerPath = attribution.containerPath
            let relative = attribution.relativePath
            guard !relative.isEmpty else { continue }
            let kind: String
            if item.isDirectory {
                kind = "directory"
            } else if item.isSymlink {
                kind = "symlink"
            } else {
                kind = "file"
            }
            grouped[containerPath, default: []].append(DeletionRecordedItem(
                path: item.path,
                relativePath: relative,
                kind: kind,
                reclaimedBytes: item.reclaimedBytes,
                files: item.files,
                dirs: item.dirs,
                skippedProtected: item.skippedProtected,
                errors: item.errors,
                leftover: item.leftover
            ))
        }
        guard !grouped.isEmpty else { return }

        let now = Date()
        var next = deletionRecords
        for (containerPath, items) in grouped {
            let container = containers.first {
                Self.normalizedPath($0.path) == Self.normalizedPath(containerPath)
            }
            let bundleId = (container?.identifier).flatMap { $0.isEmpty ? nil : $0 } ?? ""
            let appName = container?.displayName ?? (bundleId.isEmpty ? L10n.text("未知应用") : bundleId)
            next.append(DeletionRecord(id: UUID(),
                                       date: now,
                                       containerPath: containerPath,
                                       bundleId: bundleId,
                                       appName: appName,
                                       items: items))
        }
        deletionRecords = DeletionRecordStore.trimmed(next)
        saveDeletionRecords()
    }

    private func relativePath(_ path: String, in containerPath: String) -> String {
        let root = Self.normalizedPath(containerPath)
        var target = Self.normalizedPath(path)
        let prefix = root + "/"
        guard target.hasPrefix(prefix) else { return "" }
        target.removeFirst(prefix.count)
        return target
    }

    private func saveDeletionRecords() {
        do {
            try DeletionRecordStore.save(deletionRecords, to: deletionRecordsURL)
        } catch {
            appendLog("deletion records save failed: \(error.localizedDescription)")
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
            text += L10n.format("；被拒绝: %@（%@）", rejected.path, UserFacingErrorText.localized(rejected.reason))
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
            guard QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots) else {
                errorMessage = L10n.text("目标目录不在当前扫描范围内")
                return
            }
        }
        for entry in selection.files {
            guard QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots) else {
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
                errorMessage = L10n.format("删除失败：%@", UserFacingErrorText.localized(rejected.reason))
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
        guard QuickDeletePolicy.canDeleteDirectory(node, scanRoot: scan.root, groupRoots: scan.groupRoots) else {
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
        guard QuickDeletePolicy.canDeleteFile(entry, scanRoot: scan.root, groupRoots: scan.groupRoots) else {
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
                errorMessage = L10n.format("删除失败：%@", UserFacingErrorText.localized(rejected.reason))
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

    func exportDeletionReport(for container: InstalledContainer) async {
        guard !isBusy else { return }
        let records = deletionRecords(for: container)
        guard !records.isEmpty else {
            errorMessage = L10n.text("暂无删除记录")
            return
        }
        errorMessage = nil
        setBusy(true, status: L10n.text("正在导出删除记录..."))
        let data = await runOnWorkQueue {
            DeletionRuleDraftBuilder.makeData(records: records,
                                              bundleId: container.identifier)
        }
        guard let data else {
            errorMessage = L10n.text("暂无可导出的规则路径")
            setBusy(false, status: L10n.text("导出完成"))
            return
        }
        let writeResult = await runOnWorkQueue {
            Self.writeDeletionReport(data: data, bundleId: container.identifier)
        }
        switch writeResult {
        case .success(let url):
            shareItem = ShareItem(url: url)
            lastResultText = L10n.format("删除记录已导出：%@（%@）",
                                         url.path,
                                         Self.formatBytes(UInt64(data.count)))
        case .failure(let error):
            errorMessage = L10n.format("导出失败: %@", error.localizedDescription)
        }
        setBusy(false, status: L10n.text("导出完成"))
    }

    private static func writeDeletionReport(data: Data, bundleId: String) -> Result<URL, Error> {
        do {
            guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                throw NSError(domain: "SodaClean",
                              code: 1,
                              userInfo: [NSLocalizedDescriptionKey: L10n.text("无法访问应用 Documents 目录")])
            }
            let directory = documents.appendingPathComponent("Exports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let safeBundle = bundleId.isEmpty
                ? "app"
                : bundleId.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let timestamp = formatter.string(from: Date())
            let suffix = UUID().uuidString.prefix(8)
            let url = directory.appendingPathComponent("deletion-rules-\(safeBundle)-\(timestamp)-\(suffix).json")
            try data.write(to: url, options: .atomic)
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    func exportCandidate(_ node: DirectoryNode) async -> ShareItem? {
        guard !isBusy else { return nil }
        errorMessage = nil
        setBusy(true, status: L10n.format("正在导出 %@...", node.relativePath))
        let result = await runOnWorkQueue {
            ModelParser.asDict(HDCleanExportItem(node.path, node.relativePath))
        }
        let parsed = ModelParser.exportResult(result)
        var item: ShareItem?
        if parsed.ok, let path = parsed.path {
            item = ShareItem(url: URL(fileURLWithPath: path))
            lastResultText = L10n.format("已导出到应用 Documents：%@（%@）", path, Self.formatBytes(parsed.bytes))
        } else {
            errorMessage = L10n.format("导出失败: %@", parsed.error ?? L10n.text("未知错误"))
        }
        setBusy(false, status: L10n.text("导出完成"))
        return item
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
            "groupContainerPaths": container.groupContainerPaths,
        ]
    }

    private func ruleSourceDictionary(_ source: RuleSource) -> [String: Any] {
        var result: [String: Any] = [
            "id": source.id.uuidString,
            "name": source.name,
            "url": source.urlTemplate,
            "enabled": source.enabled,
            "lastFetchedAt": source.lastFetchedAt?.timeIntervalSince1970 ?? 0,
        ]
        if let error = source.lastError { result["lastError"] = error }
        return result
    }

    private func handleRuleSourcesCommand(_ params: [String: Any]) async -> [String: Any] {
        let action = BridgeProtocol.string(params, "action")
        switch action {
        case "get":
            return ["ok": true, "sources": ruleSourceStore.sources.map(ruleSourceDictionary)]
        case "validate":
            let url = BridgeProtocol.string(params, "url")
            let requestedBundle = BridgeProtocol.string(params, "bundleId")
            let bundleId = requestedBundle.isEmpty
                ? (selectedContainer?.identifier ?? "")
                : requestedBundle
            guard !bundleId.isEmpty else {
                return ["ok": false, "error": "missing bundle id"]
            }
            let result = await safetyRules.validateSource(urlTemplate: url, bundleId: bundleId)
            var response: [String: Any] = [
                "ok": result.isValid,
                "ruleCount": result.ruleCount,
                "bundleId": result.bundleId
            ]
            if let updatedAt = result.updatedAt { response["updatedAt"] = updatedAt }
            if let error = result.error { response["error"] = error }
            return response
        case "set":
            let incoming = params["sources"] as? [[String: Any]] ?? []
            var next: [RuleSource] = []
            var seenURLs = Set<String>()
            for dict in incoming {
                let name = (dict["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let url = (dict["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let enabled = (dict["enabled"] as? Bool) ??
                    (dict["enabled"] as? NSNumber)?.boolValue ?? true
                guard !name.isEmpty,
                      RuleSourceValidation.isValidURL(url),
                      url != RuleSourceDefaults.builtInTemplate,
                      seenURLs.insert(url).inserted else {
                    return ["ok": false, "error": "invalid or duplicate rule source"]
                }
                let incomingID = (dict["id"] as? String).flatMap(UUID.init(uuidString:))
                let existing = ruleSourceStore.sources.first { $0.id == incomingID } ??
                    ruleSourceStore.sources.first { $0.urlTemplate == url }
                var source = existing ?? RuleSource(id: incomingID ?? UUID(),
                                                    name: name,
                                                    urlTemplate: url,
                                                    enabled: enabled,
                                                    addedAt: Date(),
                                                    lastFetchedAt: nil,
                                                    lastError: nil)
                source.name = name
                source.urlTemplate = url
                source.enabled = enabled
                next.append(source)
            }
            ruleSourceStore.replaceAll(next)
            appendLog("rule sources updated: \(next.count)")
            return ["ok": true, "sources": next.map(ruleSourceDictionary)]
        default:
            return ["ok": false, "error": "unknown rulesources action"]
        }
    }

    func handleRemoteCommand(command: String, params: [String: Any]) async -> [String: Any] {
        appendLog("remote command: \(command)")
        switch command {
        case "ping":
            return [
                "ok": true,
                "app": "SodaClean",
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
            let normalized = Self.normalizedPath(path)
            let groupPaths = containers.first {
                Self.normalizedPath($0.path) == normalized
            }?.groupContainerPaths ?? []
            return await runOnWorkQueue {
                for group in groupPaths {
                    _ = hd_photos_grant(group)
                }
                return ModelParser.asDict(HDCleanDirectoryUsageForContainer(path, groupPaths))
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
            let denied = paths.filter { safetyAssessment(forPath: $0)?.decision == .deny }
            guard denied.isEmpty else {
                return ["ok": false,
                        "error": "delete rejected by safety rules: \(denied.joined(separator: ", "))",
                        "results": []]
            }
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

        case "rulesources":
            return await handleRuleSourcesCommand(params)

        default:
            return ["ok": false, "error": "unknown command: \(command)"]
        }
    }

    // MARK: - Directory tree

    private func resetTreeState() {
        treeLoadGeneration += 1
        treeRowGeneration += 1
        treeRootNodes = []
        directoryTreeRows = []
        expandedTreeDirectories.removeAll()
        selectedTreePaths.removeAll()
        treeEntriesByDirectory.removeAll()
        treeLoadingPaths.removeAll()
        treeErrors.removeAll()
        directoryByPath.removeAll()
        directoryPathSet.removeAll()
        fileByPath.removeAll()
        safetyByPath.removeAll()
        treeSelection = .empty
        isTreeBuilding = false
    }

    private func rebuildDirectoryTreeRows(showLoading: Bool = false) {
        treeRowGeneration += 1
        let generation = treeRowGeneration
        let nodes = treeRootNodes
        let expanded = expandedTreeDirectories
        let entries = treeEntriesByDirectory
        let loading = treeLoadingPaths
        let errors = treeErrors
        if showLoading { isTreeBuilding = true }
        Task { [weak self] in
            guard let self else { return }
            let rows = await self.runOnWorkQueue {
                DirectoryTreeBuilder.flattenedRows(nodes,
                                                   expanded: expanded,
                                                   entriesByDirectory: entries,
                                                   loadingPaths: loading,
                                                   errors: errors)
            }
            guard !Task.isCancelled, self.treeRowGeneration == generation else { return }
            self.directoryTreeRows = rows
            self.isTreeBuilding = false
        }
    }

    func toggleTreeDirectory(_ node: DirectoryNode) {
        if expandedTreeDirectories.contains(node.path) {
            expandedTreeDirectories.remove(node.path)
            rebuildDirectoryTreeRows(showLoading: false)
        } else {
            expandedTreeDirectories.insert(node.path)
            rebuildDirectoryTreeRows(showLoading: true)
            loadTreeEntriesIfNeeded(for: node.path)
        }
    }

    func loadTreeEntriesIfNeeded(for path: String) {
        guard treeEntriesByDirectory[path] == nil, !treeLoadingPaths.contains(path) else { return }
        let generation = treeLoadGeneration
        treeLoadingPaths.insert(path)
        treeErrors[path] = nil
        rebuildDirectoryTreeRows(showLoading: true)
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.loadTreeEntriesOnWorkQueue(path: path)
            guard self.treeLoadGeneration == generation else { return }
            self.treeLoadingPaths.remove(path)
            if let error = outcome.error {
                self.treeErrors[path] = error
            } else {
                self.treeEntriesByDirectory[path] = outcome.entries
                for entry in outcome.entries where !entry.isDirectory {
                    self.fileByPath[entry.path] = entry
                }
            }
            self.rebuildDirectoryTreeRows(showLoading: false)
            self.rebuildTreeSelection()
        }
    }

    private func ensureTreeEntriesLoaded(for path: String) async {
        if treeEntriesByDirectory[path] != nil { return }
        if treeLoadingPaths.contains(path) {
            for _ in 0..<100 {
                if treeEntriesByDirectory[path] != nil || !treeLoadingPaths.contains(path) { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return
        }
        let generation = treeLoadGeneration
        treeLoadingPaths.insert(path)
        treeErrors[path] = nil
        rebuildDirectoryTreeRows(showLoading: true)
        let outcome = await loadTreeEntriesOnWorkQueue(path: path)
        guard treeLoadGeneration == generation else { return }
        treeLoadingPaths.remove(path)
        if let error = outcome.error {
            treeErrors[path] = error
        } else {
            treeEntriesByDirectory[path] = outcome.entries
            for entry in outcome.entries where !entry.isDirectory {
                fileByPath[entry.path] = entry
            }
        }
        rebuildDirectoryTreeRows(showLoading: false)
        rebuildTreeSelection()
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
            errorMessage = L10n.format("预览失败：%@", UserFacingErrorText.localized(message))
            appendLog("preview failed: \(entry.path) error=\(message)")
        }
    }

    // MARK: - Formatting

    static func formatBytes(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
