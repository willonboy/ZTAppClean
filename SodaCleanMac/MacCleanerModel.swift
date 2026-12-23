//
//  MacCleanerModel.swift
//  SodaCleanMac
//
//  Created by zt on 2026/12/17.
//

import AppKit
import Combine
import CryptoKit
import Foundation
import Network
import UniformTypeIdentifiers

struct DiscoveredDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let serviceType: String
    let domain: String
    let interfaceName: String

    var displayName: String {
        let prefix = "SodaClean-"
        if name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }
}

struct DirectoryTreeNode: Identifiable, Hashable {
    let node: DirectoryNode
    let children: [DirectoryTreeNode]?

    var id: String { node.path }
}

struct RuleSourceSaveResult {
    let saved: Bool
    let notice: String?
    let error: String?
}

struct RemoteRuleSource: Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
    var enabled: Bool
    var lastFetchedAt: Date?
    var lastError: String?
}

struct RemoteEntry: Identifiable, Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let isSymlink: Bool
    let isRegular: Bool
    let bytes: UInt64
    let protected: Bool
    let cleanable: Bool
    let linkTarget: String
    let createdAt: Date?
    let modifiedAt: Date?

    var id: String { path }

    var timestampText: String {
        FileTimestamp.summary(createdAt: createdAt, modifiedAt: modifiedAt)
    }
}

enum TreeSelectionRange {
    /// Returns the inclusive range between the selection anchor and the
    /// shift-clicked target in visible order, excluding fixed directories
    /// because they are not part of `orderedPaths`.
    static func paths(anchor: String, target: String, orderedPaths: [String]) -> Set<String>? {
        guard anchor != target,
              let anchorIndex = orderedPaths.firstIndex(of: anchor),
              let targetIndex = orderedPaths.firstIndex(of: target) else { return nil }
        let lower = min(anchorIndex, targetIndex)
        let upper = max(anchorIndex, targetIndex)
        return Set(orderedPaths[lower...upper])
    }
}

enum PreviewKind: String, Equatable {
    case image
    case text
    case html
    case video
    case quickLook

    var displayName: String {
        switch self {
        case .image: return L10n.text("图片")
        case .text: return L10n.text("文本")
        case .html: return "HTML"
        case .video: return L10n.text("视频")
        case .quickLook: return "Quick Look"
        }
    }
}

enum PreviewContent {
    case image(NSImage)
    case text(String)
    case htmlString(String)
    case htmlFile(URL)
    case video(URL)
}

struct PreviewItem: Identifiable {
    let id: UUID
    let path: String
    let name: String
    let kind: PreviewKind
    let content: PreviewContent
    let byteCount: UInt64
    let temporaryURL: URL?
}

struct BackupFileEntry: Codable, Hashable {
    let relativePath: String
    let bytes: UInt64
    let isProtected: Bool
}

struct BackupSymlinkEntry: Codable, Hashable {
    let relativePath: String
    let target: String
}

struct DirectoryBackupManifest: Codable, Hashable {
    let version: Int
    let id: String
    let createdAt: Date
    let containerIdentifier: String
    let containerDisplayName: String
    let containerPath: String
    let rootPath: String?
    let relativePath: String
    let sourcePath: String
    let totalBytes: UInt64
    let fileCount: Int
    let directoryCount: Int
    let protectedFileCount: Int
    let skippedSymlinks: Int
    let skippedSpecial: Int
    let files: [BackupFileEntry]
    let directories: [String]?
    let symlinks: [BackupSymlinkEntry]?
}

struct DirectoryBackup: Identifiable, Hashable {
    let manifest: DirectoryBackupManifest
    let url: URL

    var id: String { manifest.id }
    var payloadURL: URL { url.appendingPathComponent("payload", isDirectory: true) }
}

struct DeletionStats: Codable, Equatable {
    var bytes: UInt64 = 0
    var files: Int = 0
    var directories: Int = 0
    var operations: Int = 0

    var isEmpty: Bool {
        bytes == 0 && files == 0 && directories == 0 && operations == 0
    }

    mutating func record(reclaimedBytes: UInt64, files: Int, directories: Int) {
        guard reclaimedBytes > 0 || files > 0 || directories > 0 else { return }
        bytes += reclaimedBytes
        self.files += files
        self.directories += directories
        operations += 1
    }

    static func + (lhs: DeletionStats, rhs: DeletionStats) -> DeletionStats {
        DeletionStats(bytes: lhs.bytes + rhs.bytes,
                      files: lhs.files + rhs.files,
                      directories: lhs.directories + rhs.directories,
                      operations: lhs.operations + rhs.operations)
    }
}

enum MacBackupError: LocalizedError {
    case invalidPath(String)
    case remote(String)
    case missingPayload(String)
    case payloadMismatch(String)
    case invalidManifest(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path):
            return L10n.format("备份路径无效：%@", path)
        case .remote(let message):
            return UserFacingErrorText.localized(message)
        case .missingPayload(let path):
            return L10n.format("备份数据缺失：%@", path)
        case .payloadMismatch(let path):
            return L10n.format("备份数据校验失败：%@", path)
        case .invalidManifest(let message):
            return L10n.format("备份清单无效：%@", message)
        }
    }
}

enum MacClientError: LocalizedError {
    case invalidPort
    case notConnected
    case timeout
    case connection(String)
    case server(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidPort: return L10n.text("端口无效")
        case .notConnected: return L10n.text("尚未连接到 iOS 采集端")
        case .timeout: return L10n.text("请求超时")
        case .connection(let message): return L10n.format("连接错误：%@", message)
        case .server(let message): return L10n.format("设备端错误：%@", UserFacingErrorText.localized(message))
        case .invalidResponse: return L10n.text("设备端返回格式无效")
        }
    }
}

@MainActor
final class MacCleanerModel: ObservableObject {
    // Connection
    @Published var host: String = ""
    @Published var portText: String = String(BridgeProtocol.defaultPort)
    @Published var connectionState: String = L10n.text("未连接")
    @Published var transportConnected: Bool = false
    @Published var deviceConnected: Bool = false
    @Published var deviceIdentity: String = ""
    @Published var serverInfo: String = ""
    @Published var discoveredDevices: [DiscoveredDevice] = []
    @Published var ruleSources: [RemoteRuleSource] = []
    @Published var connectedDeviceID: String?
    @Published var isBrowsing: Bool = false
    @Published var browseStatus: String = L10n.text("正在搜索局域网内的苏打清理...")
    @Published private(set) var canModify: Bool = false
    @Published private(set) var modifyAuthorized: Bool = false

    // Containers and scan
    @Published var containers: [InstalledContainer] = []
    @Published var containerSizes: [String: UInt64] = [:]
    @Published var selectedContainerID: String? {
        didSet {
            guard oldValue != selectedContainerID else { return }
            scan = nil
            scanRaw = nil
            directoryTree = []
            resetTreeEntryCache()
            selectedCandidates = []
            lastResultText = ""
            remotePath = ""
            currentListPath = ""
            entries = []
            selectedEntryID = nil
        }
    }
    @Published var scan: ScanSummary?
    @Published var directoryTree: [DirectoryTreeNode] = []
    @Published var treeEntriesByDirectory: [String: [RemoteEntry]] = [:]
    @Published var treeLoadingPaths: Set<String> = []
    @Published var treeListErrors: [String: String] = [:]
    @Published var selectedCandidates: Set<String> = []
    @Published var lastResultText: String = ""
    @Published var discoveryNote: String = ""

    // Remote file browser / read-write
    @Published var remotePath: String = ""
    @Published var currentListPath: String = ""
    @Published var entries: [RemoteEntry] = []
    @Published var selectedEntryIDs: Set<String> = []
    @Published var previewItem: PreviewItem?
    @Published var previewURL: URL?
    @Published private(set) var previewIndex: Int = 0
    @Published private(set) var previewCount: Int = 0

    var selectedEntryID: String? {
        get { selectedEntryIDs.count == 1 ? selectedEntryIDs.first : nil }
        set {
            if let newValue {
                selectedEntryIDs = [newValue]
            } else {
                selectedEntryIDs = []
            }
        }
    }

    // Local directory backups
    let backupRootURL: URL
    let previewRootURL: URL
    let deletionStatsURL: URL
    @Published var backups: [DirectoryBackup] = []
    @Published private(set) var deletionStatsByContainer: [String: DeletionStats] = [:]

    // UI state
    @Published var isBusy: Bool = false
    @Published private(set) var busyOperation: BusyOperation?

    enum BusyOperation {
        case scan
        case delete
        case other
    }

    var isScanning: Bool { busyOperation == .scan }
    var isDeleting: Bool { busyOperation == .delete }
    var authorizationLabel: String {
        guard transportConnected else { return "" }
        if modifyAuthorized { return L10n.text("可修改") }
        if canModify { return L10n.text("可修改") }
        return L10n.text("只读")
    }
    @Published var statusText: String = L10n.text("就绪")
    @Published var errorMessage: String?
    @Published var logs: String = ""

    static let maxTransferFileBytes: UInt64 = 32 * 1024 * 1024
    static let defaultPreviewMemoryLimitBytes: UInt64 = 16 * 1024 * 1024
    let transferChunkBytes: UInt64
    let previewMemoryLimitBytes: UInt64

    private let netQueue = DispatchQueue(label: "com.zt.appclean.mac.net")
    private let appNameRepository: SafetyRuleRepository
    private let identity: BridgeIdentity
    private let trustStore: BridgeTrustStore
    private var connection: NWConnection?
    private var browser: NWBrowser?
    private var browseResults: [String: NWBrowser.Result] = [:]
    private var receiveBuffer = Data()
    private var pending: [String: CheckedContinuation<[String: Any], Error>] = [:]
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var handshakeContinuation: CheckedContinuation<Void, Error>?
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var clientHello: BridgeHello?
    private var clientEphemeralKey: Curve25519.KeyAgreement.PrivateKey?
    private var bridgeSecureChannel: BridgeSecureChannel?
    private var bridgePhase: BridgeClientPhase = .idle
    private var pendingServerRecord: BridgePeerRecord?
    private var modifyAuthorizationTask: Task<Void, Error>?
    private var containerSizeTask: Task<Void, Never>?
    private var scanRaw: [String: Any]?
    private var pendingScanContainerID: String?
    private var treeCacheGeneration = 0
    private var previewSequence: [RemoteEntry] = []
    private var previewSequenceIndex = -1
    private var previewTemporaryDirectoryURL: URL?
    private var previewGeneration = 0

    private enum BridgeClientPhase {
        case idle
        case awaitingServerHello
        case awaitingServerFinished
        case ready
    }

    init(backupRootURL: URL? = nil,
         previewRootURL: URL? = nil,
         deletionStatsURL: URL? = nil,
         transferChunkBytes: UInt64 = 8 * 1024 * 1024,
         previewMemoryLimitBytes: UInt64? = nil,
         appNameRepository: SafetyRuleRepository = SafetyRuleRepository(),
         bridgeIdentity: BridgeIdentity? = nil,
         bridgeTrustStore: BridgeTrustStore? = nil) {
        let resolvedBackupRoot = backupRootURL ?? Self.defaultBackupRootURL()
        self.appNameRepository = appNameRepository
        self.backupRootURL = resolvedBackupRoot
        self.previewRootURL = previewRootURL ?? Self.defaultPreviewRootURL()
        self.deletionStatsURL = deletionStatsURL
            ?? resolvedBackupRoot.deletingLastPathComponent().appendingPathComponent("deletion-stats.json")
        self.transferChunkBytes = max(1, transferChunkBytes)
        self.previewMemoryLimitBytes = max(1, previewMemoryLimitBytes ?? Self.defaultPreviewMemoryLimitBytes)
        let service = Bundle.main.bundleIdentifier ?? "com.zt.sodaclean.mac"
        self.identity = bridgeIdentity
            ?? BridgeIdentityStore(service: service).loadOrCreate(name: Host.current().localizedName ?? "Mac")
            ?? BridgeIdentity.generate(name: Host.current().localizedName ?? "Mac")
        self.trustStore = bridgeTrustStore ?? BridgeTrustStore(service: service)
        try? FileManager.default.removeItem(at: self.previewRootURL)
        loadDeletionStats()
        reloadBackups()
    }

    static func defaultBackupRootURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("SodaCleanMac", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
    }

    static func defaultPreviewRootURL() -> URL {
        URL(fileURLWithPath: "/tmp/SodaCleanMac/Previews", isDirectory: true)
    }

    static func cleanupDefaultPreviewCache() {
        try? FileManager.default.removeItem(at: defaultPreviewRootURL())
    }

    // MARK: - Logging

    func appendLog(_ line: String) {
        logs += line + "\n"
        if logs.utf8.count > 80_000 {
            logs = String(logs.suffix(50_000))
        }
    }

    func clearLogs() {
        logs = ""
    }

    // MARK: - Bonjour discovery

    func startBrowsing() {
        guard browser == nil else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let newBrowser = NWBrowser(
            for: .bonjour(type: BridgeProtocol.bonjourServiceType, domain: nil),
            using: parameters
        )
        browser = newBrowser
        isBrowsing = true
        browseStatus = L10n.text("正在搜索局域网内的苏打清理...")
        appendLog("bonjour browse start: type=\(BridgeProtocol.bonjourServiceType)")

        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] state in
            Task { @MainActor in
                guard let self, self.browser === newBrowser else { return }
                switch state {
                case .ready:
                    self.isBrowsing = true
                    if self.discoveredDevices.isEmpty {
                        self.browseStatus = L10n.text("未发现设备：请让 iOS App 保持前台，并确认 iPhone 与 Mac 在同一网络")
                    }
                    self.appendLog("bonjour browse ready")
                case .waiting(let error):
                    self.browseStatus = L10n.format("搜索等待：%@", error.localizedDescription)
                    self.appendLog("bonjour browse waiting: \(error.localizedDescription)")
                case .failed(let error):
                    self.isBrowsing = false
                    self.browseStatus = L10n.format("搜索失败：%@", error.localizedDescription)
                    self.appendLog("bonjour browse failed: \(error.localizedDescription)")
                case .cancelled:
                    self.isBrowsing = false
                default:
                    break
                }
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                self?.updateBrowseResults(results)
            }
        }
        newBrowser.start(queue: netQueue)
    }

    func restartBrowsing() {
        browser?.cancel()
        browser = nil
        browseResults.removeAll()
        discoveredDevices = []
        isBrowsing = false
        startBrowsing()
    }

    private func updateBrowseResults(_ results: Set<NWBrowser.Result>) {
        var merged: [String: (result: NWBrowser.Result, name: String, type: String, domain: String, interfaces: Set<String>)] = [:]
        for result in results {
            guard case let .service(name, type, domain, interface) = result.endpoint else { continue }
            let id = "\(name)|\(type)|\(domain)"
            var interfaces = Set(result.interfaces.map(\.name))
            if let interface {
                interfaces.insert(interface.name)
            }
            if var existing = merged[id] {
                existing.interfaces.formUnion(interfaces)
                merged[id] = existing
            } else {
                merged[id] = (result, name, type, domain, interfaces)
            }
        }
        var newResults: [String: NWBrowser.Result] = [:]
        var devices: [DiscoveredDevice] = []
        for (id, entry) in merged {
            newResults[id] = entry.result
            devices.append(DiscoveredDevice(
                id: id,
                name: entry.name,
                serviceType: entry.type,
                domain: entry.domain,
                interfaceName: entry.interfaces.sorted().joined(separator: ",")
            ))
        }
        browseResults = newResults
        discoveredDevices = devices.sorted {
            if $0.name != $1.name { return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return $0.interfaceName < $1.interfaceName
        }
        if discoveredDevices.isEmpty {
            browseStatus = isBrowsing
                ? L10n.text("未发现设备：请让 iOS App 保持前台，并确认 iPhone 与 Mac 在同一网络")
                : L10n.text("搜索已停止")
            appendLog("bonjour no devices")
        } else {
            browseStatus = L10n.format("发现 %ld 台设备", discoveredDevices.count)
            let summary = discoveredDevices.map { "\($0.name)@\($0.interfaceName)" }.joined(separator: ", ")
            appendLog("bonjour devices: \(summary)")
        }
    }

    // MARK: - Connection

    func connectAll() async {
        await connectAll(endpoint: nil, label: nil)
    }

    func connect(to device: DiscoveredDevice) async {
        guard let result = browseResults[device.id] else {
            errorMessage = L10n.text("该设备已不在发现列表中，请点击“刷新发现”后重试")
            return
        }
        guard !isBusy else { return }
        let label = device.interfaceName.isEmpty
            ? "Bonjour \(device.name)"
            : "Bonjour \(device.name) (\(device.interfaceName))"
        connectedDeviceID = device.id
        await connectAll(endpoint: result.endpoint, label: label)
        if !transportConnected {
            connectedDeviceID = nil
        }
    }

    private func connectAll(endpoint: NWEndpoint?, label: String?) async {
        guard !isBusy else { return }
        errorMessage = nil
        isBusy = true
        statusText = L10n.text("正在连接 iOS 采集端...")

        do {
            try await openTransport(to: endpoint, label: label)
            try? await refreshPermissions()
            let ping = try await request(command: "ping", params: [:], timeout: 8)
            serverInfo = "app=\(BridgeProtocol.string(ping, "app")) port=\(BridgeProtocol.int(ping, "port"))"
            appendLog("transport connected: \(serverInfo)")

            let result = try await request(command: "connect", params: [:], timeout: 30)
            deviceConnected = BridgeProtocol.bool(result, "connected")
            deviceIdentity = BridgeProtocol.string(result, "identity")
            if deviceConnected {
                statusText = L10n.text("已连接设备")
                appendLog("device connected: \(deviceIdentity)")
            } else {
                let message = BridgeProtocol.string(result, "error")
                errorMessage = message.isEmpty ? L10n.text("设备 XPC 连接失败") : message
                statusText = L10n.text("采集端已连接，设备授权未连接")
                appendLog("device connect failed: \(message)")
            }
            isBusy = false
            if deviceConnected {
                appendLog("auto load containers after connect")
                await discoverContainers()
                await loadRuleSources()
            }
        } catch {
            let message = describeConnectionError(error)
            errorMessage = message
            statusText = L10n.text("连接失败")
            appendLog("connect failed: \(error.localizedDescription) | \(connectionState)")
            appendLog(message)
            isBusy = false
        }
    }

    func disconnect() {
        cancelContainerSizeLoading()
        pendingScanContainerID = nil
        failAllPending(error: MacClientError.connection("disconnected"))
        failClientHandshake(MacClientError.connection("disconnected"))
        if let cont = connectContinuation {
            connectContinuation = nil
            cont.resume(throwing: MacClientError.connection("disconnected"))
        }
        connection?.cancel()
        connection = nil
        transportConnected = false
        deviceConnected = false
        connectedDeviceID = nil
        connectionState = L10n.text("未连接")
        resetBridgeAuthorization()
        containers = []
        containerSizes = [:]
        ruleSources = []
        selectedContainerID = nil
        scan = nil
        scanRaw = nil
        directoryTree = []
        resetTreeEntryCache()
        selectedCandidates = []
        entries = []
        selectedEntryID = nil
        clearPreview()
        discoveryNote = ""
        lastResultText = ""
        deviceIdentity = ""
        serverInfo = ""
        statusText = L10n.text("就绪")
    }

    func loadRuleSources() async {
        guard transportConnected else { return }
        do {
            let raw = try await request(command: "rulesources",
                                        params: ["action": "get"],
                                        timeout: 10)
            let list = raw["sources"] as? [[String: Any]] ?? []
            ruleSources = list.compactMap { dict in
                let url = BridgeProtocol.string(dict, "url")
                guard !url.isEmpty else { return nil }
                let name = BridgeProtocol.string(dict, "name")
                let id = BridgeProtocol.string(dict, "id")
                let fetchedAt = BridgeProtocol.double(dict, "lastFetchedAt")
                let lastError = BridgeProtocol.string(dict, "lastError")
                return RemoteRuleSource(id: id.isEmpty ? url : id,
                                        name: name.isEmpty ? url : name,
                                        url: url,
                                        enabled: BridgeProtocol.bool(dict, "enabled"),
                                        lastFetchedAt: fetchedAt > 0
                                            ? Date(timeIntervalSince1970: fetchedAt)
                                            : nil,
                                        lastError: lastError.isEmpty ? nil : lastError)
            }
            appendLog("rule sources loaded: \(ruleSources.count)")
        } catch {
            appendLog("rule sources load failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func saveRuleSources() async -> String? {
        guard transportConnected else {
            let message = L10n.text("请先连接 iOS 采集端")
            errorMessage = message
            return message
        }
        let payload: [[String: Any]] = ruleSources.map { source in
            [
                "id": source.id,
                "name": source.name,
                "url": source.url,
                "enabled": source.enabled
            ]
        }
        do {
            let raw = try await request(command: "rulesources",
                                        params: ["action": "set", "sources": payload],
                                        timeout: 15)
            guard BridgeProtocol.bool(raw, "ok") else {
                let message = BridgeProtocol.string(raw, "error")
                let text = message.isEmpty ? L10n.text("规则源保存失败") : message
                errorMessage = text
                return text
            }
            await loadRuleSources()
            appendLog("rule sources saved: \(ruleSources.count)")
            if selectedContainer != nil {
                await scanSelectedContainer()
                await loadRuleSources()
            }
            return nil
        } catch {
            let message = error.localizedDescription
            errorMessage = message
            appendLog("rule sources save failed: \(message)")
            return message
        }
    }

    func validateRuleSource(url: String) async -> String? {
        guard transportConnected else { return L10n.text("请先连接 iOS 采集端") }
        guard let bundleId = selectedContainer?.identifier, !bundleId.isEmpty else {
            return L10n.text("请先选择应用容器")
        }
        do {
            let raw = try await request(command: "rulesources",
                                        params: [
                                            "action": "validate",
                                            "url": url,
                                            "bundleId": bundleId
                                        ],
                                        timeout: 20)
            guard BridgeProtocol.bool(raw, "ok") else {
                let message = BridgeProtocol.string(raw, "error")
                return message.isEmpty ? L10n.text("规则源校验失败") : message
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func addRuleSourceValidated(name: String, url: String) async -> RuleSourceSaveResult {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RuleSourceValidation.isValidURL(trimmedURL) else {
            return RuleSourceSaveResult(saved: false,
                                        notice: nil,
                                        error: L10n.text("请输入有效的 HTTPS 规则地址"))
        }
        guard trimmedURL != RuleSourceDefaults.builtInTemplate else {
            return RuleSourceSaveResult(saved: false,
                                        notice: nil,
                                        error: L10n.text("内置规则已启用，请直接替换为你的规则地址"))
        }
        guard !ruleSources.contains(where: { $0.url == trimmedURL }) else {
            return RuleSourceSaveResult(saved: false,
                                        notice: nil,
                                        error: L10n.text("该规则地址已存在"))
        }

        let displayName = trimmedName.isEmpty
            ? (URL(string: trimmedURL)?.host ?? trimmedURL)
            : trimmedName
        let validationError = await validateRuleSource(url: trimmedURL)
        let source = RemoteRuleSource(id: UUID().uuidString,
                                      name: displayName,
                                      url: trimmedURL,
                                      enabled: validationError == nil,
                                      lastFetchedAt: nil,
                                      lastError: validationError)
        ruleSources.append(source)
        if let error = await saveRuleSources() {
            ruleSources.removeAll { $0.id == source.id }
            return RuleSourceSaveResult(saved: false,
                                        notice: nil,
                                        error: L10n.format("规则源保存失败：%@", error))
        }
        if let validationError {
            await loadRuleSources()
            if let index = ruleSources.firstIndex(where: { $0.id == source.id }) {
                ruleSources[index].lastError = validationError
                ruleSources[index].enabled = false
            }
            return RuleSourceSaveResult(saved: true,
                                        notice: L10n.format("已保存但未启用：%@", validationError),
                                        error: nil)
        }
        return RuleSourceSaveResult(saved: true, notice: nil, error: nil)
    }

    func removeRuleSource(_ source: RemoteRuleSource) {
        ruleSources.removeAll { $0.id == source.id }
        Task {
            if await saveRuleSources() != nil {
                await loadRuleSources()
            }
        }
    }

    func setRuleSourceEnabled(_ enabled: Bool, for source: RemoteRuleSource) {
        guard let index = ruleSources.firstIndex(where: { $0.id == source.id }) else { return }
        ruleSources[index].enabled = enabled
        Task {
            if await saveRuleSources() != nil {
                await loadRuleSources()
            }
        }
    }

    private func openTransport(to endpoint: NWEndpoint?, label: String?) async throws {
        failAllPending(error: MacClientError.connection("reconnecting"))
        if let cont = connectContinuation {
            connectContinuation = nil
            cont.resume(throwing: MacClientError.connection("reconnecting"))
        }
        connection?.cancel()
        connection = nil
        receiveBuffer.removeAll()
        resetBridgeAuthorization()

        let targetEndpoint: NWEndpoint
        let targetLabel: String
        if let endpoint {
            targetEndpoint = endpoint
            targetLabel = label ?? "\(endpoint)"
        } else {
            guard let port = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let nwPort = NWEndpoint.Port(rawValue: port),
                  port > 0 else {
                throw MacClientError.invalidPort
            }
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty else {
                throw MacClientError.connection(L10n.text("未填写主机地址：请输入 iOS 页面显示的设备 IP，或直接点击上方“发现设备”中的设备"))
            }
            targetEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(trimmedHost), port: nwPort)
            targetLabel = "\(trimmedHost):\(port)"
        }

        connectionState = L10n.format("连接 %@...", targetLabel)
        appendLog("connecting: \(targetLabel)")
        let conn = NWConnection(to: targetEndpoint, using: .tcp)
        connection = conn

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectContinuation = continuation
            conn.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    self?.handleState(state, for: conn)
                }
            }
            conn.start(queue: netQueue)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, self.connection === conn, let cont = self.connectContinuation else { return }
                self.connectContinuation = nil
                cont.resume(throwing: MacClientError.timeout)
                conn.cancel()
            }
        }

        startReceive(on: conn)
        try await performClientHandshake(on: conn)
        transportConnected = true
        connectionState = L10n.format("已连接 %@", targetLabel)
    }

    private func performClientHandshake(on conn: NWConnection) async throws {
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let hello = BridgeHandshake.makeClientHello(identity: identity,
                                                    ephemeralKey: ephemeral,
                                                    nonce: BridgeHandshake.freshNonce())
        clientHello = hello
        clientEphemeralKey = ephemeral
        bridgePhase = .awaitingServerHello
        let frame = BridgeFrameCodec.encode(try BridgeHandshake.encode(hello))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            handshakeContinuation = continuation
            conn.send(content: frame, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    self?.failClientHandshake(MacClientError.connection(error.localizedDescription))
                }
            })
            handshakeTimeoutTask?.cancel()
            handshakeTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard !Task.isCancelled else { return }
                self?.failClientHandshake(MacClientError.timeout)
            }
        }
    }

    private func handleServerHello(_ frame: Data) throws {
        let hello = try BridgeHandshake.decodeHello(frame)
        guard hello.type == "serverHello" else { throw BridgeHandshakeError.invalidMessage }
        let known = trustStore.record(id: hello.peerId)
        if let known, known.publicKey != hello.publicKey {
            throw MacClientError.connection(L10n.text("设备身份已变化，请先在 iPhone 上撤销旧授权并重新配对"))
        }
        if known == nil {
            pendingServerRecord = BridgePeerRecord(id: hello.peerId,
                                                   name: hello.name,
                                                   publicKey: hello.publicKey,
                                                   canModify: false,
                                                   pairedAt: Date())
        } else {
            pendingServerRecord = nil
        }
        guard let clientHello, let clientEphemeralKey else {
            throw BridgeHandshakeError.invalidMessage
        }
        let result = try BridgeHandshake.deriveClientSession(clientHello: clientHello,
                                                             serverHello: hello,
                                                             clientStaticKey: try identity.privateKey(),
                                                             clientEphemeralKey: clientEphemeralKey)
        bridgeSecureChannel = BridgeSecureChannel(clientToServerKey: result.clientToServerKey,
                                                  serverToClientKey: result.serverToClientKey,
                                                  isClient: true)
        bridgePhase = .awaitingServerFinished
        try sendClientSecure(BridgeHandshake.finishedPayload)
    }

    private func handleServerFinished(_ payload: Data) throws {
        guard BridgeHandshake.isFinished(payload) else {
            throw BridgeHandshakeError.invalidMessage
        }
        try savePendingPairingIfNeeded()
        completeClientHandshake()
    }

    private func savePendingPairingIfNeeded() throws {
        guard let record = pendingServerRecord else { return }
        guard trustStore.upsert(record) else {
            throw MacClientError.connection(L10n.text("无法保存设备授权，请重试"))
        }
        pendingServerRecord = nil
    }

    private func completeClientHandshake() {
        guard let continuation = handshakeContinuation else { return }
        handshakeContinuation = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        bridgePhase = .ready
        pendingServerRecord = nil
        continuation.resume()
    }

    private func failClientHandshake(_ error: Error) {
        guard let continuation = handshakeContinuation else { return }
        handshakeContinuation = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        bridgePhase = .idle
        bridgeSecureChannel = nil
        receiveBuffer.removeAll()
        connection?.cancel()
        continuation.resume(throwing: error)
    }

    private func resetBridgeAuthorization() {
        bridgePhase = .idle
        clientHello = nil
        clientEphemeralKey = nil
        bridgeSecureChannel = nil
        pendingServerRecord = nil
        canModify = false
        modifyAuthorized = false
        modifyAuthorizationTask?.cancel()
        modifyAuthorizationTask = nil
    }

    private func sendClientSecure(_ payload: Data) throws {
        guard let secure = bridgeSecureChannel, let connection else {
            throw MacClientError.notConnected
        }
        let sealed = try secure.seal(payload)
        connection.send(content: BridgeFrameCodec.encode(sealed), completion: .contentProcessed { _ in })
    }

    private func handleSecureResponse(_ payload: Data) {
        guard let object = BridgeProtocol.decodeObject(payload) else { return }
        let id = BridgeProtocol.string(object, "id")
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if BridgeProtocol.bool(object, "ok") {
            continuation.resume(returning: object["result"] as? [String: Any] ?? [:])
        } else {
            let message = BridgeProtocol.string(object, "error")
            continuation.resume(throwing: MacClientError.server(message.isEmpty ? "unknown" : message))
        }
    }

    private func describeConnectionError(_ error: Error) -> String {
        let base = error.localizedDescription
        if case MacClientError.invalidPort = error { return base }
        let hints = L10n.text("""
        请检查：
        1. iPhone 上的苏打清理保持前台，并已显示“监听端口”；
        2. iPhone 与 Mac 连接同一 Wi-Fi，且 iOS 和 macOS 都允许“本地网络”权限；
        3. 优先点击顶部“刷新发现”后出现的 Bonjour 设备直接连接；
        4. 手动连接时填写 iOS 页面“设备地址”的 IP 和端口，真机不要使用 127.0.0.1（那是 Mac 本机/模拟器地址）。
        """)
        return base + "\n\n" + hints + "\n\n" + L10n.text("首次连接新 Mac 时，请解锁 iPhone 并保持苏打清理前台，在连接请求中点击允许。")
    }

    private func handleState(_ state: NWConnection.State, for conn: NWConnection) {
        guard connection === conn else { return }
        switch state {
        case .ready:
            if let cont = connectContinuation {
                connectContinuation = nil
                cont.resume()
            }
        case .waiting(let error):
            connectionState = L10n.format("等待网络：%@", error.localizedDescription)
        case .failed(let error):
            if let cont = connectContinuation {
                connectContinuation = nil
                cont.resume(throwing: MacClientError.connection(error.localizedDescription))
            }
            handleDisconnect(error: error)
        case .cancelled:
            if let cont = connectContinuation {
                connectContinuation = nil
                cont.resume(throwing: MacClientError.connection("cancelled"))
            }
            handleDisconnect(error: nil)
        default:
            break
        }
    }

    private func handleDisconnect(error: NWError?) {
        let wasConnected = transportConnected
        transportConnected = false
        deviceConnected = false
        connectionState = L10n.text("已断开")
        if let error {
            connectionState = L10n.format("已断开：%@", error.localizedDescription)
        }
        let message = error?.localizedDescription ?? L10n.text("连接已断开")
        failAllPending(error: MacClientError.connection(message))
        if handshakeContinuation != nil {
            failClientHandshake(MacClientError.connection(message))
        }
        resetBridgeAuthorization()
        if wasConnected {
            appendLog("disconnected: \(message)")
        }
    }

    private func startReceive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.connection === conn else { return }
                if let data, !data.isEmpty {
                    self.receiveBuffer.append(data)
                }
                if self.receiveBuffer.count > BridgeProtocol.maxFrameBytes + 4096 {
                    self.failAllPending(error: MacClientError.invalidResponse)
                    self.failClientHandshake(MacClientError.invalidResponse)
                    conn.cancel()
                    return
                }
                self.processReceiveBuffer()
                if isComplete || error != nil {
                    if let error {
                        self.handleDisconnect(error: error)
                    } else {
                        self.handleDisconnect(error: nil)
                    }
                    conn.cancel()
                    return
                }
                self.startReceive(on: conn)
            }
        }
    }

    private func processReceiveBuffer() {
        do {
            while true {
                switch bridgePhase {
                case .idle:
                    return
                case .awaitingServerHello:
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &receiveBuffer,
                                                                     maxBytes: BridgeFrameCodec.handshakeMaxBytes) else {
                        return
                    }
                    try handleServerHello(frame)
                case .awaitingServerFinished, .ready:
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &receiveBuffer,
                                                                     maxBytes: BridgeFrameCodec.secureMaxBytes) else {
                        return
                    }
                    guard let secure = bridgeSecureChannel else {
                        throw BridgeHandshakeError.invalidMessage
                    }
                    let payload = try secure.open(frame)
                    if bridgePhase == .ready {
                        handleSecureResponse(payload)
                    } else {
                        try handleServerFinished(payload)
                    }
                }
            }
        } catch {
            failAllPending(error: MacClientError.connection(error.localizedDescription))
            failClientHandshake(MacClientError.connection(error.localizedDescription))
            connection?.cancel()
        }
    }

    private func failAllPending(error: Error) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
    }

    private func failPending(id: String, error: Error) {
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(throwing: error)
        }
    }

    private func request(command: String, params: [String: Any] = [:], timeout: TimeInterval = 120) async throws -> [String: Any] {
        if BridgeCommandPolicy.capability(for: command, params: params) == .modify {
            try await ensureModifyAccess()
        }
        return try await sendRequest(command: command, params: params, timeout: timeout)
    }

    private func sendRequest(command: String, params: [String: Any] = [:], timeout: TimeInterval = 120) async throws -> [String: Any] {
        guard transportConnected, let conn = connection, let secure = bridgeSecureChannel else {
            throw MacClientError.notConnected
        }
        let id = UUID().uuidString
        guard let payload = BridgeProtocol.makeRequestPayload(id: id, command: command, params: params) else {
            throw MacClientError.invalidResponse
        }
        let sealed = try secure.seal(payload)
        let frame = BridgeFrameCodec.encode(sealed)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            Task { @MainActor [weak self] in
                let nanos = UInt64(max(1, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                self?.failPending(id: id, error: MacClientError.timeout)
            }
            conn.send(content: frame, completion: .contentProcessed { [weak self] error in
                guard let error else { return }
                Task { @MainActor in
                    self?.failPending(id: id, error: MacClientError.connection(error.localizedDescription))
                }
            })
        }
    }

    private func refreshPermissions() async throws {
        let result = try await sendRequest(command: "permissions",
                                           params: ["action": "status"],
                                           timeout: 10)
        canModify = BridgeProtocol.bool(result, "canModify")
        modifyAuthorized = BridgeProtocol.bool(result, "modifyApproved")
    }

    private func ensureModifyAccess() async throws {
        if modifyAuthorized { return }
        if let task = modifyAuthorizationTask {
            try await task.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { throw MacClientError.notConnected }
            try await self.refreshPermissions()
            guard self.canModify else {
                throw MacClientError.server("modify_permission_denied")
            }
            self.modifyAuthorized = true
        }
        modifyAuthorizationTask = task
        defer { modifyAuthorizationTask = nil }
        try await task.value
    }

    // MARK: - Device commands

    func refreshIdentity() async {
        guard await beginBusy(L10n.text("读取设备信息...")) else { return }
        defer { endBusy() }
        do {
            let result = try await request(command: "identity", params: [:])
            deviceIdentity = "os=\(BridgeProtocol.string(result, "os")) build=\(BridgeProtocol.string(result, "build")) uid=\(BridgeProtocol.int(result, "uid"))"
            appendLog("identity: \(deviceIdentity)")
            statusText = L10n.text("已刷新设备信息")
        } catch {
            report(error)
        }
    }

    func discoverContainers(forceRefreshAppNames: Bool = false) async {
        guard await beginBusy(L10n.text("正在加载应用列表...")) else { return }
        defer { endBusy() }
        do {
            cancelContainerSizeLoading()
            containerSizes = [:]
            async let namesResult = appNameRepository.loadAppNames(forceRefresh: forceRefreshAppNames)
            let result = try await request(command: "discover", params: [:], timeout: 180)
            let displayNames = await namesResult
            if displayNames.isEmpty {
                appendLog("app names unavailable, using device display names")
            } else {
                appendLog("app names loaded: \(displayNames.count)")
            }
            let rawContainers = result["containers"] as? [[String: Any]] ?? []
            containers = rawContainers.map { ModelParser.container($0) }
                .filter { $0.kind == "App" }
                .map { $0.applyingRemoteDisplayName(displayNames) }
            discoveryNote = BridgeProtocol.string(result, "note")
            if containers.isEmpty {
                let message = BridgeProtocol.string(result, "error")
                errorMessage = message.isEmpty ? L10n.text("未发现 App 容器") : message
                statusText = L10n.text("未发现 App 容器")
            } else {
                statusText = L10n.format("发现 %ld 个 App 容器", containers.count)
                if selectedContainerID == nil || !containers.contains(where: { $0.id == selectedContainerID }) {
                    let preferred = containers.first(where: { $0.identifier == "com.tencent.xin" })
                        ?? containers.first
                    selectedContainerID = preferred?.id
                }
                loadContainerSizes()
                if let selectedContainerID {
                    pendingScanContainerID = selectedContainerID
                }
            }
            appendLog("discover: \(discoveryNote), count=\(containers.count)")
        } catch {
            report(error)
        }
    }

    private func endBusy() {
        isBusy = false
        busyOperation = nil
        guard let pending = pendingScanContainerID else { return }
        pendingScanContainerID = nil
        guard transportConnected,
              selectedContainerID == pending,
              let container = selectedContainer else { return }
        if scan?.root == container.path, scanRaw != nil { return }
        Task { await self.scanSelectedContainer() }
    }

    private func loadContainerSizes() {
        cancelContainerSizeLoading()
        let targets = containers
        containerSizeTask = Task { [weak self] in
            for container in targets {
                if Task.isCancelled { return }
                guard let self, self.transportConnected else { return }
                if self.containerSizes[container.id] != nil { continue }
                do {
                    let result = try await self.request(
                        command: "size",
                        params: ["path": container.path],
                        timeout: 60
                    )
                    if Task.isCancelled { return }
                    if BridgeProtocol.bool(result, "ok") {
                        self.containerSizes[container.id] = BridgeProtocol.uint64(result, "bytes")
                    }
                } catch {
                    if Task.isCancelled { return }
                    if case MacClientError.notConnected = error { return }
                    if case MacClientError.connection = error { return }
                }
            }
        }
    }

    private func cancelContainerSizeLoading() {
        containerSizeTask?.cancel()
        containerSizeTask = nil
    }

    var selectedContainer: InstalledContainer? {
        guard let selectedContainerID else { return nil }
        return containers.first(where: { $0.id == selectedContainerID })
    }

    // MARK: - Deletion statistics

    var totalDeviceDeletionStats: DeletionStats {
        deletionStatsByContainer.values.reduce(DeletionStats(), +)
    }

    var selectedContainerDeletionStats: DeletionStats {
        guard let container = selectedContainer else { return DeletionStats() }
        return deletionStats(for: container)
    }

    func deletionStats(for container: InstalledContainer) -> DeletionStats {
        deletionStatsByContainer[container.path] ?? DeletionStats()
    }

    private func recordDeletionResult(_ result: CleanActionResult, containerPath: String) {
        guard result.ok || result.totalReclaimedBytes > 0 || result.totalFiles > 0 || result.totalDirs > 0 else { return }
        var stats = deletionStatsByContainer[containerPath] ?? DeletionStats()
        let before = stats
        stats.record(reclaimedBytes: result.totalReclaimedBytes,
                     files: result.totalFiles,
                     directories: result.totalDirs)
        guard stats != before else { return }
        deletionStatsByContainer[containerPath] = stats
        saveDeletionStats()
        appendLog(String(format: "deletion stats: appBytes=%llu deviceBytes=%llu bytes=%llu files=%d dirs=%d ops=%d",
                         stats.bytes, totalDeviceDeletionStats.bytes,
                         result.totalReclaimedBytes, result.totalFiles, result.totalDirs,
                         stats.operations))
    }

    private func loadDeletionStats() {
        guard let data = try? Data(contentsOf: deletionStatsURL),
              let decoded = try? JSONDecoder().decode([String: DeletionStats].self, from: data) else {
            deletionStatsByContainer = [:]
            return
        }
        deletionStatsByContainer = decoded
    }

    private func saveDeletionStats() {
        do {
            try FileManager.default.createDirectory(at: deletionStatsURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(deletionStatsByContainer)
            try data.write(to: deletionStatsURL, options: .atomic)
        } catch {
            appendLog("deletion stats save failed: \(error.localizedDescription)")
        }
    }

    func autoScanSelectedContainer() async {
        guard let container = selectedContainer else { return }
        if scan?.root == container.path, scanRaw != nil { return }
        await scanSelectedContainer()
    }

    func scanSelectedContainer() async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard await beginBusy(L10n.format("正在扫描 %@...", container.displayName), operation: .scan) else {
            if transportConnected {
                pendingScanContainerID = container.id
            }
            return
        }
        defer { endBusy() }
        await performScan(path: container.path)
    }

    var candidatePaths: Set<String> {
        Set(scan?.candidates.map(\.path) ?? [])
    }

    private func performScan(path: String) async {
        do {
            let raw = try await request(command: "scan", params: ["path": path], timeout: 300)
            guard let summary = ModelParser.scan(raw) else {
                let message = BridgeProtocol.string(raw, "error")
                errorMessage = L10n.format("扫描失败：%@", message.isEmpty ? L10n.text("未知错误") : UserFacingErrorText.localized(message))
                statusText = L10n.text("扫描失败")
                appendLog("scan failed: \(message)")
                return
            }
            scan = summary
            scanRaw = raw
            resetTreeEntryCache()
            directoryTree = Self.buildDirectoryTree(summary.directories)
            selectedCandidates = []
            remotePath = path
            if let index = containers.firstIndex(where: { $0.path == path }) {
                containerSizes[containers[index].id] = summary.totalBytes
            }
            lastResultText = ""
            statusText = L10n.text("扫描完成")
            appendLog(String(format: "scan done: %.2fs bytes=%llu files=%d dirs=%d candidates=%d cleanable=%llu",
                             summary.elapsed, summary.totalBytes, summary.fileCount,
                             summary.dirCount, summary.candidates.count, summary.cleanableBytes))
        } catch {
            report(error)
        }
    }

    static func buildDirectoryTree(_ directories: [DirectoryNode]) -> [DirectoryTreeNode] {
        guard !directories.isEmpty else { return [] }
        // Group by actual path so multiple roots (app container + App Group
        // containers) can coexist even when their relative paths collide.
        let paths = Set(directories.map(\.path))
        var childrenByParent: [String: [DirectoryNode]] = [:]
        var roots: [DirectoryNode] = []
        for node in directories {
            let parent = (node.path as NSString).deletingLastPathComponent
            if paths.contains(parent) && parent != node.path {
                childrenByParent[parent, default: []].append(node)
            } else {
                roots.append(node)
            }
        }
        func build(_ nodes: [DirectoryNode], depth: Int) -> [DirectoryTreeNode] {
            guard depth < 64 else { return [] }
            let sorted = nodes.sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return sorted.map { node in
                let children = build(childrenByParent[node.path] ?? [], depth: depth + 1)
                return DirectoryTreeNode(node: node, children: children.isEmpty ? nil : children)
            }
        }
        return build(roots, depth: 0)
    }

    // MARK: - Selection and cleanup

    var selectedCandidateNodes: [DirectoryNode] {
        guard let scan else { return [] }
        return scan.candidates.filter { selectedCandidates.contains($0.path) }
    }

    var selectedRuleMatchItems: [RuleMatchItem] {
        guard let scan else { return [] }
        return scan.ruleMatches.filter {
            selectedCandidates.contains($0.path) && $0.safety?.decision != .deny
        }
    }

    var selectedCandidateBytes: UInt64 {
        if let scan, !scan.ruleMatches.isEmpty {
            return selectedRuleMatchItems.reduce(0) { $0 + $1.bytes }
        }
        return selectedCandidateNodes.reduce(0) { $0 + $1.bytes }
    }

    private var defaultSelectableRuleMatches: [RuleMatchItem] {
        scan?.ruleMatches.filter { ($0.safety?.decision ?? .allow) == .allow } ?? []
    }

    private var defaultSelectableCandidates: [DirectoryNode] {
        scan?.candidates.filter { ($0.safety?.decision ?? .allow) != .review } ?? []
    }

    var allCandidatesSelected: Bool {
        if let scan, !scan.ruleMatches.isEmpty {
            let matches = defaultSelectableRuleMatches
            guard !matches.isEmpty else { return false }
            return matches.allSatisfy { selectedCandidates.contains($0.path) }
        }
        let candidates = defaultSelectableCandidates
        guard !candidates.isEmpty else { return false }
        return candidates.allSatisfy { selectedCandidates.contains($0.path) }
    }

    func toggleCandidate(_ node: DirectoryNode) {
        if selectedCandidates.contains(node.path) {
            selectedCandidates.remove(node.path)
        } else {
            selectedCandidates.insert(node.path)
        }
    }

    func toggleRuleMatch(_ item: RuleMatchItem) {
        if selectedCandidates.contains(item.path) {
            selectedCandidates.remove(item.path)
        } else {
            selectedCandidates.insert(item.path)
        }
    }

    func toggleSelectAllCandidates() {
        let paths: [String]
        if let scan, !scan.ruleMatches.isEmpty {
            paths = defaultSelectableRuleMatches.map(\.path)
        } else {
            paths = defaultSelectableCandidates.map(\.path)
        }
        guard !paths.isEmpty else { return }
        if allCandidatesSelected {
            selectedCandidates = []
        } else {
            selectedCandidates = Set(paths)
        }
    }

    /// Drops items already covered by a selected parent directory and removes
    /// duplicate paths so one batch delete never sends overlapping targets.
    static func nonOverlappingSelection(directories: [DirectoryNode],
                                        files: [RemoteEntry]) -> (directories: [DirectoryNode], files: [RemoteEntry]) {
        var seen = Set<String>()
        let uniqueDirectories = directories.filter { seen.insert($0.path).inserted }
        let uniqueFiles = files.filter { seen.insert($0.path).inserted }
        let directoryPaths = Set(uniqueDirectories.map(\.path))
        let topDirectories = uniqueDirectories.filter { node in
            !directoryPaths.contains { $0 != node.path && node.path.hasPrefix($0 + "/") }
        }
        let topPrefixes = topDirectories.map { $0.path + "/" }
        let topFiles = uniqueFiles.filter { entry in
            !topPrefixes.contains { entry.path.hasPrefix($0) }
        }
        return (topDirectories, topFiles)
    }

    func cleanSelected() async {
        await runDelete()
    }

    private func runDelete() async {
        var allowed = Set((scan?.ruleMatches ?? [])
            .filter { $0.safety?.decision != .deny }
            .map(\.path))
        if allowed.isEmpty {
            allowed = Set(scan?.candidates.map(\.path) ?? [])
        }
        let allPaths = selectedCandidates.filter { allowed.contains($0) }.sorted()
        let paths = allPaths.filter { path in
            !allPaths.contains { $0 != path && path.hasPrefix($0 + "/") }
        }
        guard !paths.isEmpty else {
            errorMessage = L10n.text("请先选择需要清理的候选目录")
            return
        }
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard await beginBusy(L10n.text("正在清理选中目录..."), operation: .delete) else { return }
        defer { endBusy() }
        do {
            let raw = try await request(command: "delete",
                                        params: ["paths": paths],
                                        timeout: 300)
            let result = ModelParser.cleanResult(raw)
            let summary = describe(result)
            appendLog(String(format: "delete done: bytes=%llu files=%d dirs=%d skippedProtected=%d errors=%d",
                             result.totalReclaimedBytes, result.totalFiles,
                             result.totalDirs, result.totalSkippedProtected, result.totalErrors))
            recordDeletionResult(result, containerPath: container.path)
            if result.ok || result.totalFiles > 0 || result.totalDirs > 0 {
                statusText = L10n.text("正在重新扫描...")
                await performScan(path: container.path)
            }
            lastResultText = summary
            if result.ok {
                statusText = L10n.text("清理完成")
            } else {
                statusText = L10n.text("清理未完成")
                if let rejected = result.results.first(where: { !$0.allowed }) {
                    errorMessage = L10n.format("删除失败：%@", UserFacingErrorText.localized(rejected.reason))
                } else if result.totalErrors > 0 {
                    errorMessage = L10n.format("删除未完成：存在 %ld 个错误", result.totalErrors)
                }
            }
        } catch {
            report(error)
        }
    }

    // MARK: - Directory tree quick actions

    func quickDeleteDirectory(_ node: DirectoryNode) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        if QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath) {
            errorMessage = L10n.text("沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除")
            return
        }
        guard QuickDeletePolicy.canDeleteDirectory(node,
                                                   scanRoot: container.path,
                                                   groupRoots: scan?.groupRoots ?? []) else {
            errorMessage = L10n.text("目标目录不在当前选中的应用容器内")
            return
        }
        await runQuickDelete(paths: [node.path],
                             label: node.relativePath,
                             logPrefix: "quick delete: path=\(node.relativePath)")
    }

    func quickDeleteFile(_ entry: RemoteEntry) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard QuickDeletePolicy.canDeleteFile(entry,
                                              scanRoot: container.path,
                                              groupRoots: scan?.groupRoots ?? []) else {
            errorMessage = L10n.text("目标文件不在当前选中的应用容器内")
            return
        }
        await runQuickDelete(paths: [entry.path],
                             label: entry.name,
                             logPrefix: "quick delete file: path=\(entry.path)")
    }

    private func runQuickDelete(paths: [String], label: String, logPrefix: String) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard await beginBusy(L10n.format("正在删除 %@...", label), operation: .delete) else { return }
        defer { endBusy() }
        do {
            let raw = try await request(command: "delete",
                                        params: ["paths": paths],
                                        timeout: 300)
            let result = ModelParser.cleanResult(raw)
            let summary = L10n.format("快速删除 %@：%@", label, describe(result))
            appendLog(String(format: "%@ bytes=%llu files=%d dirs=%d skippedProtected=%d errors=%d",
                             logPrefix, result.totalReclaimedBytes, result.totalFiles,
                             result.totalDirs, result.totalSkippedProtected, result.totalErrors))
            recordDeletionResult(result, containerPath: container.path)
            if result.ok || result.totalFiles > 0 || result.totalDirs > 0 {
                statusText = L10n.text("正在重新扫描...")
                await performScan(path: container.path)
            }
            lastResultText = summary
            if result.ok {
                statusText = L10n.text("快速删除完成")
            } else {
                statusText = L10n.text("快速删除未完成")
                if let rejected = result.results.first(where: { !$0.allowed }) {
                    errorMessage = L10n.format("删除失败：%@", UserFacingErrorText.localized(rejected.reason))
                } else {
                    errorMessage = L10n.format("删除未完成：存在 %ld 个错误", result.totalErrors)
                }
            }
        } catch {
            report(error)
        }
    }

    func deleteTreeDirectories(_ nodes: [DirectoryNode]) async {
        await deleteTreeSelection(directories: nodes, files: [])
    }

    func deleteTreeSelection(directories: [DirectoryNode], files: [RemoteEntry]) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        let selection = Self.nonOverlappingSelection(directories: directories, files: files)
        let uniqueDirectories = selection.directories
        let uniqueFiles = selection.files
        let totalCount = uniqueDirectories.count + uniqueFiles.count
        guard totalCount > 0 else {
            errorMessage = L10n.text("请先选择需要删除的目录或文件")
            return
        }
        for node in uniqueDirectories {
            guard !QuickDeletePolicy.isFixedSandboxDirectory(relativePath: node.relativePath) else {
                errorMessage = L10n.format("沙盒固定目录（Documents / Library / tmp / SystemData）本身不可删除：%@", node.relativePath)
                return
            }
            guard QuickDeletePolicy.canDeleteDirectory(node,
                                                       scanRoot: container.path,
                                                       groupRoots: scan?.groupRoots ?? []) else {
                errorMessage = L10n.format("目标目录不在当前选中的应用容器内：%@", node.relativePath)
                return
            }
        }
        for entry in uniqueFiles {
            guard QuickDeletePolicy.canDeleteFile(entry,
                                                  scanRoot: container.path,
                                                  groupRoots: scan?.groupRoots ?? []) else {
                errorMessage = L10n.format("目标文件不在当前选中的应用容器内：%@", entry.name)
                return
            }
        }
        guard await beginBusy(L10n.format("正在删除选中的 %ld 项...", totalCount), operation: .delete) else { return }
        defer { endBusy() }
        do {
            let paths = uniqueDirectories.map(\.path) + uniqueFiles.map(\.path)
            let raw = try await request(command: "delete",
                                        params: ["paths": paths],
                                        timeout: 300)
            let result = ModelParser.cleanResult(raw)
            let label: String
            if uniqueFiles.isEmpty {
                label = L10n.format("%ld 个目录", uniqueDirectories.count)
            } else if uniqueDirectories.isEmpty {
                label = L10n.format("%ld 个文件", uniqueFiles.count)
            } else {
                label = L10n.format("%ld 个目录和 %ld 个文件", uniqueDirectories.count, uniqueFiles.count)
            }
            let summary = L10n.format("批量删除 %@：%@", label, describe(result))
            appendLog(String(format: "batch delete: dirs=%d files=%d bytes=%llu files=%d dirs=%d skippedProtected=%d errors=%d",
                             uniqueDirectories.count, uniqueFiles.count, result.totalReclaimedBytes,
                             result.totalFiles, result.totalDirs, result.totalSkippedProtected, result.totalErrors))
            recordDeletionResult(result, containerPath: container.path)
            if result.ok || result.totalFiles > 0 || result.totalDirs > 0 {
                statusText = L10n.text("正在重新扫描...")
                await performScan(path: container.path)
            }
            lastResultText = summary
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
        } catch {
            report(error)
        }
    }

    func reloadBackups() {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: backupRootURL,
                                                includingPropertiesForKeys: nil,
                                                options: [.skipsHiddenFiles])) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var loaded: [DirectoryBackup] = []
        for url in urls {
            let manifestURL = url.appendingPathComponent("manifest.json")
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? decoder.decode(DirectoryBackupManifest.self, from: data) else {
                continue
            }
            loaded.append(DirectoryBackup(manifest: manifest, url: url))
        }
        backups = loaded.sorted { lhs, rhs in
            if lhs.manifest.createdAt != rhs.manifest.createdAt {
                return lhs.manifest.createdAt > rhs.manifest.createdAt
            }
            return lhs.id > rhs.id
        }
    }

    var backupsForSelectedContainer: [DirectoryBackup] {
        guard let container = selectedContainer else { return [] }
        return backups.filter { $0.manifest.containerPath == container.path }
    }

    private static func normalizedPath(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private func backupRootPath(for node: DirectoryNode, container: InstalledContainer) -> String? {
        let nodeRoot = Self.normalizedPath(node.rootPath.isEmpty ? container.path : node.rootPath)
        let containerRoot = Self.normalizedPath(container.path)
        let groupRoots = container.groupContainerPaths.map(Self.normalizedPath)
        guard nodeRoot == containerRoot || groupRoots.contains(nodeRoot) else { return nil }
        guard !node.relativePath.isEmpty,
              Self.normalizedPath(node.path) == nodeRoot + "/" + node.relativePath else { return nil }
        return nodeRoot
    }

    func backups(for node: DirectoryNode) -> [DirectoryBackup] {
        guard let container = selectedContainer else { return [] }
        let nodePath = Self.normalizedPath(node.path)
        return backups.filter {
            Self.normalizedPath($0.manifest.containerPath) == Self.normalizedPath(container.path)
                && Self.normalizedPath($0.manifest.sourcePath) == nodePath
        }
    }

    func latestBackup(for node: DirectoryNode) -> DirectoryBackup? {
        backups(for: node).first
    }

    private struct RemoteBackupPlan {
        var directories: [String] = []
        var files: [(relativePath: String, remotePath: String, bytes: UInt64, isProtected: Bool)] = []
        var symlinks: [(relativePath: String, target: String)] = []
        var skippedSymlinks = 0
        var skippedSpecial = 0
        var totalBytes: UInt64 = 0
    }

    func backupDirectory(_ node: DirectoryNode) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard backupRootPath(for: node, container: container) != nil else {
            errorMessage = L10n.text("目标目录不在当前选中的应用容器内")
            return
        }
        guard await beginBusy(L10n.format("正在备份 %@...", node.relativePath)) else { return }
        defer { endBusy() }
        do {
            let summary = try await performBackup(node, container: container)
            lastResultText = summary
            statusText = L10n.text("备份完成")
        } catch {
            report(error)
        }
    }

    func backupDirectories(_ nodes: [DirectoryNode]) async {
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        var seen = Set<String>()
        let unique = nodes.filter { node in
            seen.insert(node.path).inserted
        }
        guard !unique.isEmpty else {
            errorMessage = L10n.text("请先选择需要备份的目录")
            return
        }
        for node in unique {
            guard backupRootPath(for: node, container: container) != nil else {
                errorMessage = L10n.format("目标目录不在当前选中的应用容器内：%@", node.relativePath)
                return
            }
        }
        guard await beginBusy(L10n.format("正在批量备份 %ld 个目录...", unique.count)) else { return }
        defer { endBusy() }
        var summaries: [String] = []
        var failures: [String] = []
        for node in unique {
            do {
                let summary = try await performBackup(node, container: container)
                summaries.append(summary)
            } catch {
                let message = error.localizedDescription
                failures.append(L10n.format("%@：%@", node.relativePath, message))
                appendLog("batch backup failed: \(node.relativePath) | \(message)")
            }
        }
        var summary = L10n.format("批量备份完成：成功 %ld 个，失败 %ld 个", summaries.count, failures.count)
        if let first = failures.first {
            summary += L10n.format("；%@", first)
        }
        lastResultText = summary
        if summaries.isEmpty {
            statusText = L10n.text("批量备份失败")
            errorMessage = failures.first ?? L10n.text("批量备份失败")
        } else {
            statusText = failures.isEmpty ? L10n.text("批量备份完成") : L10n.text("批量备份部分完成")
            if failures.isEmpty {
                statusText = L10n.text("批量备份完成")
            }
        }
    }

    private func performBackup(_ node: DirectoryNode, container: InstalledContainer) async throws -> String {
        guard let rootPath = backupRootPath(for: node, container: container) else {
            throw MacBackupError.remote(L10n.text("目标目录不在当前选中的应用容器内"))
        }
        let backupID = Self.makeBackupID()
        let tempURL = backupRootURL.appendingPathComponent(".tmp-\(backupID)", isDirectory: true)
        let finalURL = backupRootURL.appendingPathComponent(backupID, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: backupRootURL, withIntermediateDirectories: true)
            var plan = RemoteBackupPlan()
            try await planBackupDirectory(remotePath: node.path, relativePath: "", plan: &plan)
            let manifest = try await downloadBackup(plan: plan,
                                                    backupID: backupID,
                                                    container: container,
                                                    node: node,
                                                    rootPath: rootPath,
                                                    tempURL: tempURL)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let manifestData = try encoder.encode(manifest)
            try manifestData.write(to: tempURL.appendingPathComponent("manifest.json"), options: .atomic)
            guard !FileManager.default.fileExists(atPath: finalURL.path) else {
                throw MacBackupError.remote(L10n.format("备份目录已存在：%@", finalURL.path))
            }
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
            reloadBackups()

            var summary = L10n.format("备份完成：%@ -> %@（%ld 个文件，%@）", node.relativePath, finalURL.path, manifest.fileCount, BridgeProtocol.formatBytes(manifest.totalBytes))
            if manifest.skippedSymlinks > 0 {
                summary += L10n.format("；跳过符号链接 %ld 个", manifest.skippedSymlinks)
            }
            if manifest.protectedFileCount > 0 {
                summary += L10n.format("；含数据库文件 %ld 个（已完整备份）", manifest.protectedFileCount)
            }
            appendLog("backup done: \(backupID) rel=\(node.relativePath) files=\(manifest.fileCount) bytes=\(manifest.totalBytes) skippedSymlinks=\(manifest.skippedSymlinks)")
            return summary
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    private func planBackupDirectory(remotePath: String,
                                     relativePath: String,
                                     plan: inout RemoteBackupPlan) async throws {
        let result = try await request(command: "list", params: ["path": remotePath], timeout: 120)
        guard BridgeProtocol.bool(result, "ok") else {
            let message = BridgeProtocol.string(result, "error")
            throw MacBackupError.remote(L10n.format("列目录失败 %@：%@", relativePath.isEmpty ? "/" : relativePath, message.isEmpty ? L10n.text("未知错误") : message))
        }
        let rawEntries = result["entries"] as? [[String: Any]] ?? []
        for dict in rawEntries {
            let name = BridgeProtocol.string(dict, "name")
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else {
                throw MacBackupError.invalidPath(name)
            }
            let childRelative = relativePath.isEmpty ? name : relativePath + "/" + name
            guard Self.isSafeRelativePath(childRelative) else {
                throw MacBackupError.invalidPath(childRelative)
            }
            if BridgeProtocol.bool(dict, "isSymlink") {
                let target = BridgeProtocol.string(dict, "linkTarget")
                if target.isEmpty || target.utf8.contains(0) {
                    plan.skippedSymlinks += 1
                } else {
                    plan.symlinks.append((relativePath: childRelative, target: target))
                }
                continue
            }
            if BridgeProtocol.bool(dict, "isDirectory") {
                plan.directories.append(childRelative)
                try await planBackupDirectory(remotePath: remotePath + "/" + name,
                                              relativePath: childRelative,
                                              plan: &plan)
            } else if BridgeProtocol.bool(dict, "isRegular") {
                let bytes = BridgeProtocol.uint64(dict, "bytes")
                plan.files.append((
                    relativePath: childRelative,
                    remotePath: remotePath + "/" + name,
                    bytes: bytes,
                    isProtected: BridgeProtocol.bool(dict, "protected")
                ))
                plan.totalBytes += bytes
            } else {
                plan.skippedSpecial += 1
            }
        }
    }

    private func downloadBackup(plan: RemoteBackupPlan,
                                backupID: String,
                                container: InstalledContainer,
                                node: DirectoryNode,
                                rootPath: String,
                                tempURL: URL) async throws -> DirectoryBackupManifest {
        let fm = FileManager.default
        let payloadURL = tempURL.appendingPathComponent("payload", isDirectory: true)
        try fm.createDirectory(at: payloadURL, withIntermediateDirectories: true)
        for directory in plan.directories {
            guard Self.isSafeRelativePath(directory) else { throw MacBackupError.invalidPath(directory) }
            try fm.createDirectory(at: payloadURL.appendingPathComponent(directory, isDirectory: true),
                                   withIntermediateDirectories: true)
        }

        var files: [BackupFileEntry] = []
        var completedBytes: UInt64 = 0
        var totalBytes: UInt64 = 0
        for (index, file) in plan.files.enumerated() {
            let progressPrefix = L10n.format("正在备份 %@：%ld/%ld 个文件", node.relativePath, index + 1, plan.files.count)
            let progress = L10n.format("%@（%@/%@）", progressPrefix, BridgeProtocol.formatBytes(completedBytes), BridgeProtocol.formatBytes(plan.totalBytes))
            lastResultText = progress
            statusText = progress
            let localURL = payloadURL.appendingPathComponent(file.relativePath)
            try fm.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let downloadedBytes = try await downloadRemoteFile(remotePath: file.remotePath,
                                                               relativePath: file.relativePath,
                                                               expectedBytes: file.bytes,
                                                               localURL: localURL,
                                                               baseCompletedBytes: completedBytes,
                                                               totalBytes: plan.totalBytes,
                                                               progressPrefix: progressPrefix)
            files.append(BackupFileEntry(relativePath: file.relativePath,
                                         bytes: downloadedBytes,
                                         isProtected: file.isProtected))
            completedBytes += downloadedBytes
            totalBytes += downloadedBytes
        }

        let manifest = DirectoryBackupManifest(
            version: 1,
            id: backupID,
            createdAt: Date(),
            containerIdentifier: container.identifier,
            containerDisplayName: container.displayName,
            containerPath: container.path,
            rootPath: rootPath,
            relativePath: node.relativePath,
            sourcePath: node.path,
            totalBytes: totalBytes,
            fileCount: files.count,
            directoryCount: plan.directories.count,
            protectedFileCount: files.filter(\.isProtected).count,
            skippedSymlinks: plan.skippedSymlinks,
            skippedSpecial: plan.skippedSpecial,
            files: files,
            directories: plan.directories,
            symlinks: plan.symlinks.map { BackupSymlinkEntry(relativePath: $0.relativePath, target: $0.target) }
        )
        return manifest
    }

    private func downloadRemoteFile(remotePath: String,
                                    relativePath: String,
                                    expectedBytes: UInt64,
                                    localURL: URL,
                                    baseCompletedBytes: UInt64,
                                    totalBytes: UInt64,
                                    progressPrefix: String) async throws -> UInt64 {
        let fm = FileManager.default
        guard fm.createFile(atPath: localURL.path, contents: nil) else {
            throw MacBackupError.remote(L10n.format("无法创建本地备份文件：%@", relativePath))
        }
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }

        var offset: UInt64 = 0
        var expected = expectedBytes
        var firstChunk = true
        while firstChunk || offset < expected {
            let want = offset < expected
                ? min(transferChunkBytes, expected - offset)
                : transferChunkBytes
            let result = try await request(command: "read",
                                           params: ["path": remotePath,
                                                    "offset": offset,
                                                    "maxBytes": Int(want)],
                                           timeout: 180)
            guard BridgeProtocol.bool(result, "ok") else {
                let message = BridgeProtocol.string(result, "error")
                throw MacBackupError.remote(L10n.format("读取文件失败 %@：%@", relativePath, message.isEmpty ? L10n.text("未知错误") : message))
            }
            let reportedSize = BridgeProtocol.uint64(result, "size")
            if firstChunk {
                expected = reportedSize
            }
            guard let data = Data(base64Encoded: BridgeProtocol.string(result, "data")) else {
                throw MacBackupError.remote(L10n.format("读取文件失败 %@：数据解码错误", relativePath))
            }
            if data.count > Int(transferChunkBytes) {
                throw MacBackupError.remote(L10n.format("读取文件返回了超出分块大小的数据：%@", relativePath))
            }
            if data.isEmpty {
                if offset < expected {
                    throw MacBackupError.remote(L10n.format("读取文件不完整：%@（%llu/%llu 字节）", relativePath, offset, expected))
                }
                break
            }
            try handle.write(contentsOf: data)
            offset += UInt64(data.count)
            firstChunk = false
            let progress = L10n.format("%@（%@/%@）", progressPrefix, BridgeProtocol.formatBytes(baseCompletedBytes + offset), BridgeProtocol.formatBytes(totalBytes))
            lastResultText = progress
            statusText = progress
            if offset >= expected { break }
        }
        if offset != expected {
            throw MacBackupError.remote(L10n.format("读取文件大小不一致：%@（%llu/%llu 字节）", relativePath, offset, expected))
        }
        return offset
    }

    func restoreBackup(_ backup: DirectoryBackup) async {
        let manifest = backup.manifest
        guard let container = selectedContainer else {
            errorMessage = L10n.text("请先选择容器")
            return
        }
        guard manifest.version == 1 else {
            errorMessage = L10n.format("备份版本不兼容：%ld", manifest.version)
            return
        }
        let containerRoot = Self.normalizedPath(container.path)
        let manifestRoot = Self.normalizedPath(manifest.rootPath ?? container.path)
        let allowedRoots = Set([containerRoot] + container.groupContainerPaths.map(Self.normalizedPath))
        guard Self.normalizedPath(manifest.containerPath) == containerRoot,
              !manifest.relativePath.isEmpty,
              allowedRoots.contains(manifestRoot),
              Self.normalizedPath(manifest.sourcePath) == manifestRoot + "/" + manifest.relativePath else {
            errorMessage = L10n.text("该备份不属于当前选中的应用容器，无法恢复")
            return
        }
        guard FileManager.default.fileExists(atPath: backup.payloadURL.path) else {
            errorMessage = MacBackupError.missingPayload(backup.payloadURL.path).localizedDescription
            return
        }
        guard await beginBusy(L10n.format("正在恢复 %@...", manifest.relativePath)) else { return }
        defer { endBusy() }

        let manifestDirectories = (manifest.directories ?? []).sorted { lhs, rhs in
            let lc = lhs.split(separator: "/").count
            let rc = rhs.split(separator: "/").count
            if lc != rc { return lc < rc }
            return lhs < rhs
        }
        let manifestSymlinks = manifest.symlinks ?? []

        var restoredDirs = 0
        var restoredFiles = 0
        var restoredBytes: UInt64 = 0
        var restoredSymlinks = 0
        do {
            for directory in manifestDirectories {
                guard Self.isSafeRelativePath(directory) else {
                    throw MacBackupError.invalidPath(directory)
                }
                let targetPath = manifest.sourcePath + "/" + directory
                let result = try await request(command: "mkdir",
                                               params: ["path": targetPath],
                                               timeout: 60)
                guard BridgeProtocol.bool(result, "ok") else {
                    let message = BridgeProtocol.string(result, "error")
                    throw MacBackupError.remote(L10n.format("创建目录失败 %@：%@", directory, message.isEmpty ? L10n.text("未知错误") : message))
                }
                restoredDirs += 1
            }

            for (index, file) in manifest.files.enumerated() {
                guard Self.isSafeRelativePath(file.relativePath) else {
                    throw MacBackupError.invalidPath(file.relativePath)
                }
                let localURL = backup.payloadURL.appendingPathComponent(file.relativePath)
                let payloadPrefix = backup.payloadURL.standardizedFileURL.path + "/"
                guard localURL.standardizedFileURL.path.hasPrefix(payloadPrefix) else {
                    throw MacBackupError.invalidPath(file.relativePath)
                }
                let progressPrefix = L10n.format("正在恢复 %@：%ld/%ld 个文件", manifest.relativePath, index + 1, manifest.files.count)
                let progress = L10n.format("%@（%@/%@）", progressPrefix, BridgeProtocol.formatBytes(restoredBytes), BridgeProtocol.formatBytes(manifest.totalBytes))
                lastResultText = progress
                statusText = progress
                guard let attributes = try? FileManager.default.attributesOfItem(atPath: localURL.path),
                      let sizeNumber = attributes[.size] as? NSNumber else {
                    throw MacBackupError.missingPayload(file.relativePath)
                }
                let fileSize = sizeNumber.uint64Value
                guard fileSize == file.bytes else {
                    throw MacBackupError.payloadMismatch(L10n.format("%@（清单 %llu 字节，实际 %llu 字节）", file.relativePath, file.bytes, fileSize))
                }
                let targetPath = manifest.sourcePath + "/" + file.relativePath
                if fileSize == 0 {
                    let result = try await request(command: "write",
                                                   params: ["path": targetPath,
                                                            "offset": 0,
                                                            "data": Data().base64EncodedString()],
                                                   timeout: 180)
                    guard BridgeProtocol.bool(result, "ok") else {
                        let message = BridgeProtocol.string(result, "error")
                        throw MacBackupError.remote(L10n.format("写入失败 %@：%@", file.relativePath, message.isEmpty ? L10n.text("未知错误") : message))
                    }
                } else {
                    let handle = try FileHandle(forReadingFrom: localURL)
                    defer { try? handle.close() }
                    var offset: UInt64 = 0
                    while offset < fileSize {
                        let remaining = fileSize - offset
                        let want = Int(min(transferChunkBytes, remaining))
                        guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                            throw MacBackupError.missingPayload(file.relativePath)
                        }
                        let result = try await request(command: "write",
                                                       params: ["path": targetPath,
                                                                "offset": offset,
                                                                "data": chunk.base64EncodedString()],
                                                       timeout: 180)
                        guard BridgeProtocol.bool(result, "ok") else {
                            let message = BridgeProtocol.string(result, "error")
                            throw MacBackupError.remote(L10n.format("写入失败 %@：%@", file.relativePath, message.isEmpty ? L10n.text("未知错误") : message))
                        }
                        offset += UInt64(chunk.count)
                        restoredBytes += UInt64(chunk.count)
                        let progress = L10n.format("%@（%@/%@）", progressPrefix, BridgeProtocol.formatBytes(restoredBytes), BridgeProtocol.formatBytes(manifest.totalBytes))
                        lastResultText = progress
                        statusText = progress
                    }
                }
                restoredFiles += 1
            }

            for symlinkEntry in manifestSymlinks {
                guard Self.isSafeRelativePath(symlinkEntry.relativePath) else {
                    throw MacBackupError.invalidPath(symlinkEntry.relativePath)
                }
                guard !symlinkEntry.target.isEmpty, !symlinkEntry.target.utf8.contains(0) else {
                    throw MacBackupError.invalidManifest(L10n.format("符号链接目标无效：%@", symlinkEntry.relativePath))
                }
                let targetPath = manifest.sourcePath + "/" + symlinkEntry.relativePath
                let result = try await request(command: "symlink",
                                               params: ["path": targetPath, "target": symlinkEntry.target],
                                               timeout: 60)
                guard BridgeProtocol.bool(result, "ok") else {
                    let message = BridgeProtocol.string(result, "error")
                    throw MacBackupError.remote(L10n.format("创建符号链接失败 %@：%@", symlinkEntry.relativePath, message.isEmpty ? L10n.text("未知错误") : message))
                }
                restoredSymlinks += 1
            }
        } catch {
            report(error)
            return
        }

        var summary = L10n.format("恢复完成：%@ 写回 %ld 个文件（%@）", manifest.relativePath, restoredFiles, BridgeProtocol.formatBytes(restoredBytes))
        if restoredDirs > 0 {
            summary += L10n.format("，创建/确认目录 %ld 个", restoredDirs)
        }
        if restoredSymlinks > 0 {
            summary += L10n.format("，恢复符号链接 %ld 个", restoredSymlinks)
        }
        await performScan(path: container.path)
        lastResultText = summary
        statusText = L10n.text("恢复完成")
        appendLog("restore done: \(backup.id) rel=\(manifest.relativePath) files=\(restoredFiles) bytes=\(restoredBytes) dirs=\(restoredDirs) symlinks=\(restoredSymlinks)")
    }

    private static func makeBackupID() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let stamp = formatter.string(from: Date())
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(stamp)-\(suffix)"
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        let components = path.components(separatedBy: "/")
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func describe(_ result: CleanActionResult) -> String {
        let bytes = BridgeProtocol.formatBytes(result.totalReclaimedBytes)
        var text = L10n.format("清理结果：已释放 %@，删除文件 %ld 个，目录 %ld 个", bytes, result.totalFiles, result.totalDirs)
        if result.totalErrors > 0 {
            text += L10n.format("；错误 %ld 个", result.totalErrors)
        }
        if let rejected = result.results.first(where: { !$0.allowed }) {
            text += L10n.format("；被拒绝: %@（%@）", rejected.path, rejected.reason)
        }
        return text
    }

    // MARK: - Directory tree file entries

    static func parseRemoteEntries(_ rawEntries: [[String: Any]]) -> [RemoteEntry] {
        rawEntries.map { dict in
            RemoteEntry(
                name: BridgeProtocol.string(dict, "name"),
                path: BridgeProtocol.string(dict, "path"),
                isDirectory: BridgeProtocol.bool(dict, "isDirectory"),
                isSymlink: BridgeProtocol.bool(dict, "isSymlink"),
                isRegular: BridgeProtocol.bool(dict, "isRegular"),
                bytes: BridgeProtocol.uint64(dict, "bytes"),
                protected: BridgeProtocol.bool(dict, "protected"),
                cleanable: BridgeProtocol.bool(dict, "cleanable"),
                linkTarget: BridgeProtocol.string(dict, "linkTarget"),
                createdAt: FileTimestamp.date(dict, "createdAt"),
                modifiedAt: FileTimestamp.date(dict, "modifiedAt")
            )
        }
    }

    func resetTreeEntryCache() {
        treeCacheGeneration += 1
        treeEntriesByDirectory = [:]
        treeLoadingPaths = []
        treeListErrors = [:]
    }

    /// Lazily lists a directory selected in the tree so its files can be shown
    /// inline without triggering a full container rescan.
    func loadTreeEntriesIfNeeded(path: String) async {
        guard transportConnected else { return }
        if treeEntriesByDirectory[path] != nil || treeLoadingPaths.contains(path) {
            return
        }
        let generation = treeCacheGeneration
        treeLoadingPaths.insert(path)
        treeListErrors.removeValue(forKey: path)
        defer {
            if treeCacheGeneration == generation {
                treeLoadingPaths.remove(path)
            }
        }
        do {
            let result = try await request(command: "list", params: ["path": path], timeout: 60)
            guard treeCacheGeneration == generation else { return }
            if BridgeProtocol.bool(result, "ok") {
                let rawEntries = result["entries"] as? [[String: Any]] ?? []
                treeEntriesByDirectory[path] = Self.parseRemoteEntries(rawEntries)
            } else {
                let message = BridgeProtocol.string(result, "error")
                treeListErrors[path] = message.isEmpty ? L10n.text("列目录失败") : message
            }
        } catch {
            guard treeCacheGeneration == generation else { return }
            treeListErrors[path] = error.localizedDescription
        }
    }

    // MARK: - Remote file list / read / write

    func listRemote(path: String? = nil) async {
        let target = (path ?? remotePath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            errorMessage = L10n.text("请输入要列出的真机路径")
            return
        }
        guard await beginBusy(L10n.text("正在读取真机目录...")) else { return }
        defer { endBusy() }
        do {
            let result = try await request(command: "list", params: ["path": target])
            if !BridgeProtocol.bool(result, "ok") {
                let message = BridgeProtocol.string(result, "error")
                errorMessage = message.isEmpty ? L10n.text("列目录失败") : message
                statusText = L10n.text("列目录失败")
                return
            }
            currentListPath = BridgeProtocol.string(result, "path")
            remotePath = currentListPath
            let rawEntries = result["entries"] as? [[String: Any]] ?? []
            entries = Self.parseRemoteEntries(rawEntries)
            selectedEntryIDs = []
            statusText = L10n.format("目录读取完成：%ld 项", entries.count)
            appendLog("list \(currentListPath): \(entries.count) entries")
        } catch {
            report(error)
        }
    }

    // MARK: - In-app preview and Quick Look fallback

    static func previewKind(forPath path: String) -> PreviewKind {
        let ext = (path as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return .quickLook }
        if ["html", "htm", "xhtml"].contains(ext) { return .html }
        let imageExts: Set<String> = [
            "png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff",
            "heic", "heif", "ico", "icns", "svg", "avif", "psd"
        ]
        if imageExts.contains(ext) { return .image }
        let videoExts: Set<String> = [
            "mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv",
            "mpg", "mpeg", "3gp", "ts", "m2ts"
        ]
        if videoExts.contains(ext) { return .video }
        let textExts: Set<String> = [
            "txt", "text", "md", "markdown", "json", "xml", "plist", "csv", "tsv",
            "yaml", "yml", "ini", "conf", "cfg", "log", "strings",
            "swift", "m", "mm", "h", "c", "cc", "cpp", "hpp", "js", "ts", "jsx", "tsx",
            "css", "scss", "less", "sh", "bash", "zsh", "py", "rb", "go", "rs",
            "java", "kt", "kts", "sql", "gitignore", "env", "properties", "toml"
        ]
        if textExts.contains(ext) { return .text }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
            if type.conforms(to: .text) || type.conforms(to: .sourceCode) ||
                type.conforms(to: .json) || type.conforms(to: .xml) ||
                type.conforms(to: .propertyList) {
                return .text
            }
        }
        return .quickLook
    }

    private enum PreviewPayload {
        case memory(Data)
        case file(URL)

        var byteCount: UInt64 {
            switch self {
            case .memory(let data): return UInt64(data.count)
            case .file(let url):
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
                return size ?? 0
            }
        }

        var temporaryURL: URL? {
            if case .file(let url) = self { return url }
            return nil
        }
    }

    func clearPreview() {
        previewGeneration += 1
        previewItem = nil
        previewURL = nil
        previewSequence = []
        previewSequenceIndex = -1
        updatePreviewSequencePosition()
        removeCurrentPreviewTemporaryDirectory()
        try? FileManager.default.removeItem(at: previewRootURL)
    }

    func cleanupPreviewCache() {
        clearPreview()
    }

    func setQuickLookPreviewURL(_ url: URL?) {
        guard let url else {
            previewURL = nil
            removeCurrentPreviewTemporaryDirectory()
            return
        }
        previewURL = url
    }

    private func updatePreviewSequencePosition() {
        previewCount = previewSequence.count
        previewIndex = previewSequenceIndex >= 0 ? previewSequenceIndex : 0
    }

    private func removeCurrentPreviewTemporaryDirectory() {
        if let directory = previewTemporaryDirectoryURL {
            try? FileManager.default.removeItem(at: directory)
        }
        previewTemporaryDirectoryURL = nil
    }

    private func commitInAppPreview(_ item: PreviewItem, temporaryDirectory: URL?) {
        removeCurrentPreviewTemporaryDirectory()
        previewURL = nil
        previewTemporaryDirectoryURL = temporaryDirectory
        previewItem = item
    }

    private func commitQuickLookPreview(url: URL) {
        removeCurrentPreviewTemporaryDirectory()
        previewItem = nil
        previewTemporaryDirectoryURL = url.deletingLastPathComponent()
        previewURL = url
    }

    private func fetchPreviewPayload(remotePath: String,
                                     fileName: String,
                                     expectedBytes: UInt64,
                                     forceFile: Bool,
                                     progressPrefix: String) async throws -> PreviewPayload {
        let fm = FileManager.default
        var expected = expectedBytes
        var offset: UInt64 = 0
        var firstChunk = true
        var useFile = forceFile || expectedBytes > previewMemoryLimitBytes
        var memory = Data()
        var fileHandle: FileHandle?
        var fileURL: URL?
        var tempDirectory: URL?

        func prepareFile() throws {
            let directory = previewRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            tempDirectory = directory
            let url = directory.appendingPathComponent(fileName, isDirectory: false)
            guard fm.createFile(atPath: url.path, contents: nil) else {
                throw MacBackupError.remote(L10n.format("无法创建临时预览文件：%@", fileName))
            }
            let handle = try FileHandle(forWritingTo: url)
            if !memory.isEmpty {
                try handle.write(contentsOf: memory)
                memory.removeAll(keepingCapacity: false)
            }
            fileHandle = handle
            fileURL = url
        }

        do {
            while firstChunk || offset < expected {
                let want = offset < expected
                    ? min(transferChunkBytes, expected - offset)
                    : transferChunkBytes
                let result = try await request(command: "read",
                                               params: ["path": remotePath,
                                                        "offset": offset,
                                                        "maxBytes": Int(want)],
                                               timeout: 180)
                guard BridgeProtocol.bool(result, "ok") else {
                    let message = BridgeProtocol.string(result, "error")
                    throw MacBackupError.remote(L10n.format("读取预览文件失败：%@", message.isEmpty ? L10n.text("未知错误") : message))
                }
                let reportedSize = BridgeProtocol.uint64(result, "size")
                if firstChunk {
                    expected = reportedSize
                    if expected > previewMemoryLimitBytes { useFile = true }
                }
                guard let data = Data(base64Encoded: BridgeProtocol.string(result, "data")) else {
                    throw MacBackupError.remote(L10n.text("读取预览文件失败：数据解码错误"))
                }
                if data.count > Int(transferChunkBytes) {
                    throw MacBackupError.remote(L10n.text("读取预览文件返回了超出分块大小的数据"))
                }
                if data.isEmpty {
                    if offset < expected {
                        throw MacBackupError.remote(L10n.format("读取预览文件不完整（%llu/%llu 字节）", offset, expected))
                    }
                    break
                }
                if useFile && fileHandle == nil {
                    try prepareFile()
                }
                if let handle = fileHandle {
                    try handle.write(contentsOf: data)
                } else {
                    memory.append(data)
                    if UInt64(memory.count) > previewMemoryLimitBytes {
                        try prepareFile()
                    }
                }
                offset += UInt64(data.count)
                firstChunk = false
                let totalForProgress = expected > 0 ? expected : offset
                let progress: String
                if expected > 0 {
                    progress = L10n.format("%@（%@/%@）", progressPrefix, BridgeProtocol.formatBytes(offset), BridgeProtocol.formatBytes(totalForProgress))
                } else {
                    progress = L10n.format("%@（%@）", progressPrefix, BridgeProtocol.formatBytes(offset))
                }
                lastResultText = progress
                statusText = progress
                if offset >= expected { break }
            }
            if let handle = fileHandle {
                try handle.close()
                fileHandle = nil
            }
            if let fileURL {
                return .file(fileURL)
            }
            return .memory(memory)
        } catch {
            try? fileHandle?.close()
            if let tempDirectory {
                try? fm.removeItem(at: tempDirectory)
            }
            throw error
        }
    }

    private func materializeTempPreviewFile(from payload: PreviewPayload, fileName: String) throws -> URL {
        switch payload {
        case .file(let url):
            return url
        case .memory(let data):
            let fm = FileManager.default
            let directory = previewRootURL.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(fileName, isDirectory: false)
            do {
                try data.write(to: url, options: .atomic)
                return url
            } catch {
                try? fm.removeItem(at: directory)
                throw error
            }
        }
    }

    private static func decodePreviewText(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func decodePreviewTextFile(_ url: URL) -> String? {
        if let data = try? Data(contentsOf: url) {
            return decodePreviewText(data)
        }
        return nil
    }

    private func previewFileName(for path: String) -> String {
        let rawName = (path as NSString).lastPathComponent
        return rawName.isEmpty || rawName == "." || rawName == ".." ? "preview" : rawName
    }

    private func loadPreview(for entry: RemoteEntry) async -> Bool {
        let target = entry.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            errorMessage = L10n.text("请输入要预览的真机文件路径")
            return false
        }
        guard await beginBusy(L10n.format("正在加载预览：%@...", entry.name)) else { return false }
        defer { endBusy() }

        let generation = previewGeneration
        let fileName = previewFileName(for: target)
        let kind = Self.previewKind(forPath: target)
        let fm = FileManager.default
        do {
            let forceFile = kind == .video || kind == .quickLook
            let payload = try await fetchPreviewPayload(remotePath: target,
                                                        fileName: fileName,
                                                        expectedBytes: entry.bytes,
                                                        forceFile: forceFile,
                                                        progressPrefix: L10n.text("正在加载预览"))
            guard generation == previewGeneration else {
                if let temporary = payload.temporaryURL {
                    try? fm.removeItem(at: temporary.deletingLastPathComponent())
                }
                return false
            }

            let byteCount = payload.byteCount > 0 ? payload.byteCount : entry.bytes
            var resolvedKind = kind
            var storage = "memory"

            switch kind {
            case .quickLook:
                let url = try materializeTempPreviewFile(from: payload, fileName: fileName)
                commitQuickLookPreview(url: url)
                storage = "temp"

            case .video:
                let url = try materializeTempPreviewFile(from: payload, fileName: fileName)
                let item = PreviewItem(id: UUID(), path: target, name: fileName, kind: .video,
                                       content: .video(url), byteCount: byteCount, temporaryURL: url)
                commitInAppPreview(item, temporaryDirectory: url.deletingLastPathComponent())
                storage = "temp"

            case .image:
                let image: NSImage?
                let tempURL = payload.temporaryURL
                switch payload {
                case .memory(let data):
                    image = NSImage(data: data)
                case .file(let url):
                    image = NSImage(contentsOf: url)
                }
                if let image {
                    let item = PreviewItem(id: UUID(), path: target, name: fileName, kind: .image,
                                           content: .image(image), byteCount: byteCount, temporaryURL: tempURL)
                    commitInAppPreview(item, temporaryDirectory: tempURL?.deletingLastPathComponent())
                    storage = tempURL == nil ? "memory" : "temp"
                } else {
                    let url = try materializeTempPreviewFile(from: payload, fileName: fileName)
                    commitQuickLookPreview(url: url)
                    resolvedKind = .quickLook
                    storage = "temp"
                }

            case .text:
                let text: String?
                let tempURL = payload.temporaryURL
                switch payload {
                case .memory(let data):
                    text = Self.decodePreviewText(data)
                case .file(let url):
                    text = Self.decodePreviewTextFile(url)
                }
                if let text {
                    let item = PreviewItem(id: UUID(), path: target, name: fileName, kind: .text,
                                           content: .text(text), byteCount: byteCount, temporaryURL: tempURL)
                    commitInAppPreview(item, temporaryDirectory: tempURL?.deletingLastPathComponent())
                    storage = tempURL == nil ? "memory" : "temp"
                } else {
                    let url = try materializeTempPreviewFile(from: payload, fileName: fileName)
                    commitQuickLookPreview(url: url)
                    resolvedKind = .quickLook
                    storage = "temp"
                }

            case .html:
                switch payload {
                case .memory(let data):
                    guard let html = Self.decodePreviewText(data) else {
                        let url = try materializeTempPreviewFile(from: payload, fileName: fileName)
                        commitQuickLookPreview(url: url)
                        resolvedKind = .quickLook
                        storage = "temp"
                        break
                    }
                    let item = PreviewItem(id: UUID(), path: target, name: fileName, kind: .html,
                                           content: .htmlString(html), byteCount: byteCount, temporaryURL: nil)
                    commitInAppPreview(item, temporaryDirectory: nil)
                case .file(let url):
                    let item = PreviewItem(id: UUID(), path: target, name: fileName, kind: .html,
                                           content: .htmlFile(url), byteCount: byteCount, temporaryURL: url)
                    commitInAppPreview(item, temporaryDirectory: url.deletingLastPathComponent())
                    storage = "temp"
                }
            }

            lastResultText = L10n.format("正在预览 %@（%@，%@，%@）", target, resolvedKind.displayName, storage == "memory" ? L10n.text("内存") : L10n.text("临时文件"), BridgeProtocol.formatBytes(byteCount))
            appendLog("preview \(target) kind=\(resolvedKind.rawValue) storage=\(storage) bytes=\(byteCount)")
            statusText = L10n.format("正在预览：%@", fileName)
            return true
        } catch {
            report(error)
            return false
        }
    }

    func previewEntry(_ entry: RemoteEntry, siblings: [RemoteEntry]? = nil) async {
        guard entry.isRegular else {
            errorMessage = L10n.text("仅支持预览普通文件")
            return
        }
        let pool = (siblings ?? entries).filter(\.isRegular)
        var sequence = pool
        if !sequence.contains(where: { $0.path == entry.path }) {
            sequence.insert(entry, at: 0)
        }
        guard let index = sequence.firstIndex(where: { $0.path == entry.path }) else { return }
        previewSequence = sequence
        previewSequenceIndex = index
        updatePreviewSequencePosition()
        _ = await loadPreview(for: entry)
    }

    func previewEntries(_ entries: [RemoteEntry]) async {
        let regular = entries.filter(\.isRegular)
        guard let first = regular.first else {
            errorMessage = L10n.text("请选择要预览的普通文件")
            return
        }
        previewSequence = regular
        previewSequenceIndex = 0
        updatePreviewSequencePosition()
        _ = await loadPreview(for: first)
    }

    func previewSelectedRemoteEntry() async {
        let selected = selectedRegularRemoteEntries
        guard let first = selected.first else {
            errorMessage = L10n.text("请先在目录内容中选择要预览的普通文件")
            return
        }
        if selected.count > 1 {
            await previewEntries(selected)
        } else {
            await previewEntry(first, siblings: entries)
        }
    }

    func previewRemoteFile(path: String, expectedBytes: UInt64) async {
        let target = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            errorMessage = L10n.text("请输入要预览的真机文件路径")
            return
        }
        let name = previewFileName(for: target)
        let entry = RemoteEntry(name: name, path: target, isDirectory: false,
                                isSymlink: false, isRegular: true, bytes: expectedBytes,
                                protected: false, cleanable: false, linkTarget: "",
                                createdAt: nil, modifiedAt: nil)
        previewSequence = [entry]
        previewSequenceIndex = 0
        updatePreviewSequencePosition()
        _ = await loadPreview(for: entry)
    }

    var canPreviewPrevious: Bool {
        previewSequenceIndex > 0
    }

    var canPreviewNext: Bool {
        previewSequenceIndex >= 0 && previewSequenceIndex + 1 < previewSequence.count
    }

    func previewPrevious() async {
        guard canPreviewPrevious else { return }
        let previousIndex = previewSequenceIndex
        previewSequenceIndex -= 1
        updatePreviewSequencePosition()
        let ok = await loadPreview(for: previewSequence[previewSequenceIndex])
        if !ok {
            previewSequenceIndex = previousIndex
            updatePreviewSequencePosition()
        }
    }

    func previewNext() async {
        guard canPreviewNext else { return }
        let previousIndex = previewSequenceIndex
        previewSequenceIndex += 1
        updatePreviewSequencePosition()
        let ok = await loadPreview(for: previewSequence[previewSequenceIndex])
        if !ok {
            previewSequenceIndex = previousIndex
            updatePreviewSequencePosition()
        }
    }

    // MARK: - Batch file download

    func readSelectedRemoteFiles() async {
        await readRemoteFilesToDirectory(selectedRegularRemoteEntries)
    }

    func readRemoteFilesToDirectory(_ entries: [RemoteEntry]) async {
        let regular = entries.filter(\.isRegular)
        guard !regular.isEmpty else {
            errorMessage = L10n.text("请先选择要读取的普通文件")
            return
        }
        if regular.count == 1 {
            await readRemoteFile(path: regular[0].path)
            return
        }
        let panel = NSOpenPanel()
        panel.title = L10n.text("选择批量读取文件的保存目录")
        panel.prompt = L10n.text("保存到此处")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        await downloadRemoteFiles(regular, to: directory)
    }

    func downloadRemoteFiles(_ entries: [RemoteEntry], to directory: URL) async {
        let regular = entries.filter(\.isRegular)
        guard !regular.isEmpty else {
            errorMessage = L10n.text("请先选择要读取的普通文件")
            return
        }
        guard await beginBusy(L10n.format("正在批量读取 %ld 个文件...", regular.count)) else { return }
        defer { endBusy() }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            report(error)
            return
        }
        let totalBytes = max(1, regular.reduce(UInt64(0)) { $0 + $1.bytes })
        var completedBytes: UInt64 = 0
        var saved: [String] = []
        var failures: [String] = []
        for entry in regular {
            let fileName = entry.name.isEmpty ? "file" : entry.name
            let destination = Self.uniqueDestinationURL(in: directory, fileName: fileName)
            let expected = entry.bytes
            let remaining = max(1, totalBytes - min(completedBytes, totalBytes))
            do {
                let bytes = try await downloadRemoteFile(remotePath: entry.path,
                                                         relativePath: entry.name,
                                                         expectedBytes: expected,
                                                         localURL: destination,
                                                         baseCompletedBytes: completedBytes,
                                                         totalBytes: max(totalBytes, completedBytes + max(expected, remaining)),
                                                         progressPrefix: L10n.text("正在批量读取文件"))
                completedBytes += bytes
                saved.append(destination.lastPathComponent)
            } catch {
                try? fm.removeItem(at: destination)
                let message = error.localizedDescription
                failures.append(L10n.format("%@：%@", entry.name, message))
                appendLog("batch read failed: \(entry.path) | \(message)")
            }
        }
        var summary = L10n.format("批量读取完成：已保存 %ld 个文件到 %@", saved.count, directory.path)
        if !failures.isEmpty {
            summary += L10n.format("；失败 %ld 个（%@）", failures.count, failures[0])
        }
        lastResultText = summary
        appendLog("batch read: saved=\(saved.count) failed=\(failures.count) dir=\(directory.path)")
        if saved.isEmpty {
            statusText = L10n.text("批量读取失败")
            errorMessage = failures.first ?? L10n.text("批量读取失败")
        } else {
            statusText = failures.isEmpty ? L10n.text("批量读取完成") : L10n.text("批量读取部分完成")
        }
    }

    private static func uniqueDestinationURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        var candidate = directory.appendingPathComponent(fileName, isDirectory: false)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let nsName = fileName as NSString
        let base = nsName.deletingPathExtension
        let ext = nsName.pathExtension
        var index = 2
        repeat {
            let name = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(name, isDirectory: false)
            index += 1
        } while fm.fileExists(atPath: candidate.path)
        return candidate
    }

    func readRemoteFile(path: String? = nil) async {
        let target = (path ?? selectedRemoteEntry?.path ?? remotePath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            errorMessage = L10n.text("请输入或选择要读取的真机文件")
            return
        }
        let savePanel = NSSavePanel()
        savePanel.title = L10n.text("保存真机文件到 Mac")
        savePanel.nameFieldStringValue = (target as NSString).lastPathComponent
        savePanel.canCreateDirectories = true
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }

        guard await beginBusy(L10n.text("正在读取真机文件...")) else { return }
        defer { endBusy() }
        do {
            let result = try await request(command: "read", params: ["path": target], timeout: 180)
            guard BridgeProtocol.bool(result, "ok") else {
                let message = BridgeProtocol.string(result, "error")
                errorMessage = message.isEmpty ? L10n.text("读取失败") : UserFacingErrorText.localized(message)
                appendLog("read failed: \(message)")
                return
            }
            let base64 = BridgeProtocol.string(result, "data")
            guard let data = Data(base64Encoded: base64) else {
                errorMessage = L10n.text("读取失败：数据解码错误")
                return
            }
            try data.write(to: url, options: .atomic)
            let size = BridgeProtocol.uint64(result, "size")
            lastResultText = L10n.format("已读取 %@ -> %@（%@）", target, url.path, BridgeProtocol.formatBytes(size))
            appendLog("read \(target) -> \(url.path) bytes=\(size)")
            statusText = L10n.text("文件读取完成")
        } catch {
            report(error)
        }
    }

    func writeLocalFileToRemote(path: String? = nil) async {
        let destination = (path ?? remotePath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty else {
            errorMessage = L10n.text("请输入真机目标文件路径")
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.title = L10n.text("选择要写入真机的本地文件")
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        guard openPanel.runModal() == .OK, let url = openPanel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            errorMessage = L10n.text("无法读取本地文件")
            return
        }
        guard data.count <= 32 * 1024 * 1024 else {
            errorMessage = L10n.text("本地文件超过 32 MB 限制")
            return
        }

        guard await beginBusy(L10n.text("正在写入真机文件...")) else { return }
        defer { endBusy() }
        do {
            let result = try await request(command: "write",
                                           params: ["path": destination, "data": data.base64EncodedString()],
                                           timeout: 180)
            if BridgeProtocol.bool(result, "ok") {
                let bytes = BridgeProtocol.uint64(result, "bytes")
                lastResultText = L10n.format("已写入 %@ -> %@（%@）", url.lastPathComponent, destination, BridgeProtocol.formatBytes(bytes))
                appendLog("write \(url.path) -> \(destination) bytes=\(bytes)")
                statusText = L10n.text("文件写入完成")
            } else {
                let message = BridgeProtocol.string(result, "error")
                errorMessage = L10n.format("写入失败：%@", message.isEmpty ? L10n.text("未知错误") : UserFacingErrorText.localized(message))
                appendLog("write failed: \(message)")
            }
        } catch {
            report(error)
        }
    }

    var selectedRemoteEntries: [RemoteEntry] {
        entries.filter { selectedEntryIDs.contains($0.id) }
    }

    var selectedRegularRemoteEntries: [RemoteEntry] {
        selectedRemoteEntries.filter(\.isRegular)
    }

    var selectedRemoteEntry: RemoteEntry? {
        let selected = selectedRemoteEntries
        if selected.count == 1 { return selected[0] }
        guard let selectedEntryID else { return nil }
        return entries.first(where: { $0.id == selectedEntryID })
    }

    func enterSelectedRemoteEntry() async {
        guard let entry = selectedRemoteEntry else { return }
        if entry.isDirectory && !entry.isSymlink {
            await listRemote(path: entry.path)
        } else if entry.isRegular {
            await readRemoteFile(path: entry.path)
        }
    }

    func navigateUpRemote() async {
        guard !currentListPath.isEmpty else { return }
        let parent = (currentListPath as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent != currentListPath else { return }
        await listRemote(path: parent)
    }

    // MARK: - Local report export

    func exportReportToMac() async {
        guard let scanRaw else {
            errorMessage = L10n.text("请先扫描容器")
            return
        }
        let savePanel = NSSavePanel()
        savePanel.title = L10n.text("保存扫描报告 JSON")
        savePanel.nameFieldStringValue = "sodaclean-report.json"
        savePanel.allowedContentTypes = [.json]
        savePanel.canCreateDirectories = true
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        do {
            let data = try JSONSerialization.data(withJSONObject: scanRaw,
                                                  options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            lastResultText = L10n.format("扫描报告已保存：%@（%@）", url.path, BridgeProtocol.formatBytes(UInt64(data.count)))
            appendLog("export report -> \(url.path)")
        } catch {
            errorMessage = L10n.format("保存报告失败：%@", error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private func beginBusy(_ status: String, operation: BusyOperation = .other) async -> Bool {
        guard !isBusy else { return false }
        errorMessage = nil
        isBusy = true
        busyOperation = operation
        statusText = status
        return true
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        errorMessage = message
        statusText = L10n.text("操作失败")
        appendLog("error: \(message)")
    }
}
