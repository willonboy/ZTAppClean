//
//  IOSDeviceSetup.swift
//  SodaCleanMac
//
//  Created by zt on 2026/12/22.
//

import AppKit
import Foundation

struct IOSDoctorCider: Decodable, Equatable {
    let available: Bool
    let path: String?
    let version: String?
    let error: String?
}

struct IOSDoctorDevice: Decodable, Equatable, Identifiable {
    let udid: String
    let name: String?

    var id: String { udid }

    var displayName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? udid : trimmed
    }
}

struct IOSDoctorReport: Decodable, Equatable {
    let schemaVersion: Int
    let cliVersion: String
    let platform: String
    let supportLevel: String
    let dataRoot: String
    let interactive: Bool
    let cider: IOSDoctorCider
    let devices: [IOSDoctorDevice]
    let deviceError: String?
    let loggedIn: Bool
    let appleId: String?
    let accountLines: [String]?
    let accountError: String?
    let driverHint: String?
    let notes: [String]?
}

struct IOSStatusReport: Decodable, Equatable {
    let schemaVersion: Int
    let recorded: Bool
    let udid: String?
    let bundleId: String?
    let teamId: String?
    let sourceIpa: String?
    let sourceUrl: String?
    let sourceSha256: String?
    let installedAtUnix: Int64?
    let expiresAtUnix: Int64?
    let refreshedAtUnix: Int64?
    let remainingSeconds: Int64?
    let expired: Bool?
    let ciderVersion: String?
    let installState: String?
    let detectionMethod: String?
}

enum IOSInstallState {
    static let installed = "installed"
    static let notInstalled = "not-installed"
    static let unknown = "unknown"

    static func normalize(_ raw: String?) -> String {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines) {
        case installed:
            return installed
        case notInstalled:
            return notInstalled
        default:
            return unknown
        }
    }
}

struct IOSInstallRecord: Codable, Equatable, Identifiable {
    var udid: String
    var name: String
    var bundleId: String
    var source: String
    var sha256: String?
    var teamId: String?
    var installedAt: Date
    var expiresAt: Date
    var refreshedAt: Date?
    var lastStatus: String?

    var id: String { udid }

    var isExpired: Bool {
        expiresAt <= Date()
    }

    var remainingDays: Int {
        max(0, Int(expiresAt.timeIntervalSince(Date()) / 86_400))
    }

    static func from(status: IOSStatusReport, name: String, now: Date = Date()) -> IOSInstallRecord? {
        guard status.recorded,
              let udid = status.udid?.trimmingCharacters(in: .whitespacesAndNewlines),
              !udid.isEmpty else {
            return nil
        }
        let installedAt: Date
        if let unix = status.installedAtUnix, unix > 0 {
            installedAt = Date(timeIntervalSince1970: TimeInterval(unix))
        } else {
            installedAt = now
        }
        let expiresAt: Date
        if let unix = status.expiresAtUnix, unix > 0 {
            expiresAt = Date(timeIntervalSince1970: TimeInterval(unix))
        } else {
            expiresAt = installedAt.addingTimeInterval(7 * 86_400)
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return IOSInstallRecord(udid: udid,
                                name: trimmedName.isEmpty ? udid : trimmedName,
                                bundleId: status.bundleId ?? "",
                                source: status.sourceIpa ?? status.sourceUrl ?? "",
                                sha256: status.sourceSha256,
                                teamId: status.teamId,
                                installedAt: installedAt,
                                expiresAt: expiresAt,
                                refreshedAt: status.refreshedAtUnix.map {
                                    Date(timeIntervalSince1970: TimeInterval($0))
                                },
                                lastStatus: status.refreshedAtUnix == nil ? "installed" : "refreshed")
    }

    static func merged(status: IOSStatusReport,
                       into existing: IOSInstallRecord?,
                       name: String,
                       now: Date = Date()) -> IOSInstallRecord? {
        guard var imported = from(status: status, name: name, now: now) else {
            return nil
        }
        guard let existing else {
            return imported
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || imported.name == imported.udid {
            imported.name = existing.name
        }
        if status.installedAtUnix == nil || (status.installedAtUnix ?? 0) <= 0 {
            imported.installedAt = existing.installedAt
        }
        if imported.bundleId.isEmpty {
            imported.bundleId = existing.bundleId
        }
        if imported.source.isEmpty {
            imported.source = existing.source
        }
        if imported.sha256 == nil || imported.sha256?.isEmpty == true {
            imported.sha256 = existing.sha256
        }
        if imported.teamId == nil || imported.teamId?.isEmpty == true {
            imported.teamId = existing.teamId
        }
        return imported
    }

    static func preferredName(recordName: String?,
                              udid: String,
                              connectedName: String?) -> String {
        let trimmedRecord = (recordName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRecord.isEmpty, trimmedRecord != udid {
            return trimmedRecord
        }
        let trimmedConnected = (connectedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedConnected.isEmpty {
            return trimmedConnected
        }
        return trimmedRecord.isEmpty ? udid : trimmedRecord
    }
}

struct IOSDeviceRow: Identifiable, Equatable {
    let udid: String
    let name: String
    let connected: Bool
    let installState: String
    let record: IOSInstallRecord?

    var id: String { udid }
}

enum IOSBundleIdentifier {
    static let legacyDefault = "com.zt.appclean"

    static func generate() -> String {
        let compact = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "com.sodaclean.app.a" + compact.prefix(12)
    }

    static func ensure(_ stored: String?) -> String {
        let trimmed = (stored ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != legacyDefault {
            return trimmed
        }
        return generate()
    }

    static func loadOrGenerate(defaults: UserDefaults, key: String) -> String {
        let value = ensure(defaults.string(forKey: key))
        defaults.set(value, forKey: key)
        return value
    }
}

enum IOSAppleID {
    private static let pattern = try? NSRegularExpression(
        pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"
    )

    static func extract(from lines: [String]) -> String? {
        extract(from: lines, activeOnly: true) ?? extract(from: lines, activeOnly: false)
    }

    private static func extract(from lines: [String], activeOnly: Bool) -> String? {
        guard let pattern else { return nil }
        for line in lines {
            if activeOnly && !line.contains("●") {
                continue
            }
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = pattern.firstMatch(in: line, range: range),
                  let swiftRange = Range(match.range, in: line) else { continue }
            return String(line[swiftRange])
        }
        return nil
    }
}

enum IOSVisibleText {
    private static let hiddenMarkers = [
        "bundle id", "bundle-id", "bundleid",
        "team id", "team-id", "teamid",
    ]

    static func sanitize(_ text: String, hiddenIDs: [String]) -> String {
        guard !text.isEmpty else { return text }
        let hidden = hiddenIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var kept: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let cut = hiddenMarkers
                .compactMap({ line.range(of: $0, options: .caseInsensitive)?.lowerBound })
                .min() {
                line = String(line[..<cut])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t,;:，；：-—").union(.whitespaces))
            }
            guard !line.isEmpty else { continue }
            if hidden.contains(where: { line.contains($0) }) {
                continue
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }
}

enum IOSInstallerArguments {
    static func install(udid: String,
                        bundleID: String,
                        source: String,
                        sha256: String) -> [String] {
        var args = ["install", "--udid", udid]
        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundle.isEmpty {
            args += ["--bundle-id", trimmedBundle]
        }
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSource.isEmpty {
            if trimmedSource.lowercased().hasPrefix("https://") || trimmedSource.lowercased().hasPrefix("http://") {
                args += ["--ipa-url", trimmedSource]
            } else {
                args += ["--ipa", (trimmedSource as NSString).expandingTildeInPath]
            }
        }
        let trimmedSHA = sha256.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSHA.isEmpty {
            args += ["--sha256", trimmedSHA]
        }
        return args
    }

    static let logout = ["logout"]

    static func refresh(udid: String, bundleID: String) -> [String] {
        var args = ["refresh", "--udid", udid]
        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBundle.isEmpty {
            args += ["--bundle-id", trimmedBundle]
        }
        return args
    }

    static func loginCommand(cliPath: String, email: String) -> String {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let emailArgument = trimmedEmail.isEmpty ? "" : " --apple-id \(shellQuote(trimmedEmail))"
        return "\(shellQuote(cliPath)) login\(emailArgument)"
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

enum IOSInstallRecordStore {
    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SodaCleanMac", isDirectory: true)
            .appendingPathComponent("ios-device-installs.json")
    }

    static func load(from url: URL = defaultURL()) -> [String: IOSInstallRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder().decode([IOSInstallRecord].self, from: data) else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.udid, $0) })
    }

    static func save(_ records: [String: IOSInstallRecord], to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let sorted = records.values.sorted { $0.udid < $1.udid }
        let data = try encoder().encode(sorted)
        try data.write(to: url, options: .atomic)
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum SodaCleanInstallerCLI {
    static let environmentKey = "SODACLEAN_INSTALL_CLI"

    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                       bundle: Bundle = .main) -> URL? {
        var candidates: [String] = []
        if let env = environment[environmentKey], !env.isEmpty {
            candidates.append(env)
        }
        if let bundled = bundle.url(forResource: "sodaclean-install", withExtension: nil) {
            candidates.append(bundled.path)
        }
        if let bundled = bundle.url(forResource: "sodaclean-install-darwin-arm64", withExtension: nil) {
            candidates.append(bundled.path)
        }
        candidates.append(contentsOf: [
            "~/.local/bin/sodaclean-install",
            "/opt/homebrew/bin/sodaclean-install",
            "/usr/local/bin/sodaclean-install",
            "/usr/bin/sodaclean-install",
        ])
        let path = environment["PATH"] ?? ""
        for directory in path.split(separator: ":", omittingEmptySubsequences: true) {
            candidates.append(String(directory) + "/sodaclean-install")
        }

        var seen = Set<String>()
        for candidate in candidates {
            let expanded = (candidate as NSString).expandingTildeInPath
            guard !expanded.isEmpty, seen.insert(expanded).inserted else { continue }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
                  !isDirectory.boolValue,
                  FileManager.default.isExecutableFile(atPath: expanded) else { continue }
            return URL(fileURLWithPath: expanded)
        }
        return nil
    }
}

struct CLIProcessResult: Sendable {
    let status: Int32
    let output: String
}

enum CLIProcessRunner {
    static func run(executable: URL, arguments: [String]) async -> CLIProcessResult {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return CLIProcessResult(status: -1, output: error.localizedDescription)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CLIProcessResult(status: process.terminationStatus,
                                    output: String(decoding: data, as: UTF8.self))
        }.value
    }
}

@MainActor
final class IOSDeviceSetupModel: ObservableObject {
    @Published private(set) var doctor: IOSDoctorReport?
    @Published private(set) var cliURL: URL?
    @Published private(set) var records: [String: IOSInstallRecord]
    @Published private(set) var installStates: [String: String] = [:]
    @Published var selectedUDID: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var isPreparingCider = false
    @Published private(set) var isInstalling = false
    @Published private(set) var isRefreshingSignature = false
    @Published private(set) var isLoggingOut = false
    @Published var statusText: String = L10n.text("准备就绪")
    @Published var errorMessage: String?
    private var bundleID: String
    @Published var appleID: String
    @Published private(set) var loginPending = false

    private enum Keys {
        static let bundleID = "SodaCleanMac.installerBundleID"
        static let appleID = "SodaCleanMac.installerAppleID"
    }

    init() {
        let defaults = UserDefaults.standard
        let loadedRecords = IOSInstallRecordStore.load()
        records = loadedRecords
        selectedUDID = loadedRecords.keys.sorted().first
        cliURL = SodaCleanInstallerCLI.locate()
        bundleID = IOSBundleIdentifier.loadOrGenerate(defaults: defaults, key: Keys.bundleID)
        appleID = defaults.string(forKey: Keys.appleID) ?? ""
    }

    var isBusy: Bool {
        isRefreshing || isPreparingCider || isInstalling || isRefreshingSignature || isLoggingOut
    }

    var isLoggedIn: Bool {
        doctor?.loggedIn == true
    }

    var ciderAvailable: Bool {
        doctor?.cider.available == true
    }

    var loggedInAppleID: String? {
        guard isLoggedIn, let doctor else { return nil }
        if let id = doctor.appleId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        return IOSAppleID.extract(from: doctor.accountLines ?? [])
    }

    var deviceRows: [IOSDeviceRow] {
        let connected = doctor?.devices ?? []
        var seen = Set<String>()
        var rows: [IOSDeviceRow] = []
        for device in connected {
            seen.insert(device.udid)
            let record = records[device.udid]
            rows.append(IOSDeviceRow(udid: device.udid,
                                     name: IOSInstallRecord.preferredName(recordName: record?.name,
                                                                          udid: device.udid,
                                                                          connectedName: device.displayName),
                                     connected: true,
                                     installState: IOSInstallState.normalize(installStates[device.udid]),
                                     record: record))
        }
        for record in records.values.sorted(by: { $0.udid < $1.udid }) where !seen.contains(record.udid) {
            rows.append(IOSDeviceRow(udid: record.udid,
                                     name: IOSInstallRecord.preferredName(recordName: record.name,
                                                                          udid: record.udid,
                                                                          connectedName: nil),
                                     connected: false,
                                     installState: "",
                                     record: record))
        }
        return rows
    }

    var selectedRow: IOSDeviceRow? {
        guard let selectedUDID else { return nil }
        return deviceRows.first { $0.udid == selectedUDID }
    }

    var hasExpiredRecord: Bool {
        records.values.contains { $0.isExpired }
    }

    var reminderText: String? {
        guard let nearest = records.values.min(by: { $0.expiresAt < $1.expiresAt }) else {
            return nil
        }
        if nearest.isExpired {
            return L10n.text("有设备签名已过期")
        }
        if nearest.remainingDays <= 2 {
            return L10n.text("有设备签名即将到期")
        }
        return nil
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        let result = await CLIProcessRunner.run(executable: cli, arguments: ["doctor", "--json"])
        guard result.status == 0 else {
            errorMessage = failureText(result)
            return
        }
        guard let data = result.output.data(using: .utf8),
              let report = try? JSONDecoder().decode(IOSDoctorReport.self, from: data) else {
            errorMessage = L10n.text("安装组件返回的数据无法解析。")
            return
        }
        doctor = report
        syncConnectedDeviceNames(report.devices)
        await refreshStatuses(cli: cli, devices: report.devices)
        if report.loggedIn {
            loginPending = false
        }
        if let selectedUDID,
           deviceRows.contains(where: { $0.udid == selectedUDID }) {
            // Keep the explicit selection.
        } else {
            selectedUDID = report.devices.first?.udid ?? records.keys.sorted().first
        }
        if !report.cider.available {
            statusText = L10n.text("需要先下载签名组件")
        } else if !report.loggedIn {
            statusText = L10n.text("需要登录 Apple ID")
        } else {
            statusText = L10n.text("已登录 Apple ID")
        }
    }

    func persistSettings() {
        let defaults = UserDefaults.standard
        defaults.set(bundleID, forKey: Keys.bundleID)
        defaults.set(appleID, forKey: Keys.appleID)
    }

    func prepareCider() async {
        guard !isPreparingCider else { return }
        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        isPreparingCider = true
        defer { isPreparingCider = false }
        statusText = L10n.text("正在下载并校验签名组件...")
        let result = await CLIProcessRunner.run(executable: cli, arguments: ["setup"])
        guard result.status == 0 else {
            errorMessage = failureText(result)
            return
        }
        await refresh()
    }

    func openLoginTerminal() {
        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        persistSettings()
        guard let scriptURL = makeLoginScript(cli: cli, email: appleID) else {
            errorMessage = L10n.text("无法创建登录脚本。")
            return
        }
        if NSWorkspace.shared.open(scriptURL) {
            loginPending = true
            statusText = L10n.text("请在终端完成 Apple ID 登录")
        } else {
            errorMessage = L10n.text("无法打开终端。")
        }
    }

    func logout() async {
        guard !isLoggingOut else { return }
        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        isLoggingOut = true
        defer { isLoggingOut = false }
        statusText = L10n.text("正在退出 Apple ID 登录...")
        let result = await CLIProcessRunner.run(executable: cli, arguments: IOSInstallerArguments.logout)
        guard result.status == 0 else {
            errorMessage = failureText(result)
            statusText = L10n.text("退出登录未完成")
            return
        }
        loginPending = false
        appleID = ""
        persistSettings()
        await refresh()
        statusText = L10n.text("已退出 Apple ID 登录")
    }

    func checkLogin() async {
        await refresh()
        if isLoggedIn {
            loginPending = false
            statusText = L10n.text("已登录 Apple ID")
        }
    }

    func installSelected() async {
        guard !isInstalling else { return }
        guard let row = selectedRow else {
            errorMessage = L10n.text("请先选择一台设备")
            return
        }
        guard row.connected else {
            errorMessage = L10n.text("设备未连接，请先用数据线连接并解锁。")
            return
        }
        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        persistSettings()
        isInstalling = true
        defer { isInstalling = false }
        statusText = L10n.text("正在安装到设备...")

        let args = IOSInstallerArguments.install(udid: row.udid,
                                                 bundleID: bundleID,
                                                 source: "",
                                                 sha256: "")
        let result = await CLIProcessRunner.run(executable: cli, arguments: args)
        guard result.status == 0 else {
            errorMessage = failureText(result)
            statusText = L10n.text("安装未完成")
            return
        }
        await updateRecordAfterInstall(cli: cli, row: row, source: "", sha: nil)
        await refresh()
        statusText = L10n.text("安装完成")
    }

    func refreshSignature(for udid: String) async {
        guard !isRefreshingSignature else { return }
        guard let record = records[udid] else {
            errorMessage = L10n.text("该设备没有安装记录。")
            return
        }
        guard let cli = resolveCLI() else {
            errorMessage = L10n.text("未找到安装组件。请重新安装苏打清理 Mac。")
            return
        }
        isRefreshingSignature = true
        defer { isRefreshingSignature = false }
        statusText = L10n.text("正在续签...")
        let result = await CLIProcessRunner.run(
            executable: cli,
            arguments: IOSInstallerArguments.refresh(udid: udid, bundleID: record.bundleId)
        )
        guard result.status == 0 else {
            errorMessage = failureText(result)
            statusText = L10n.text("续签未完成")
            return
        }
        await updateRecordAfterRefresh(cli: cli, udid: udid)
        await refresh()
        statusText = L10n.text("续签完成")
    }

    func selectDevice(_ udid: String) {
        selectedUDID = udid
    }

    private func resolveCLI() -> URL? {
        if let cliURL {
            return cliURL
        }
        cliURL = SodaCleanInstallerCLI.locate()
        return cliURL
    }

    private func updateRecordAfterInstall(cli: URL,
                                          row: IOSDeviceRow,
                                          source: String,
                                          sha: String?) async {
        let status = await loadStatus(cli: cli, udid: row.udid)
        let now = Date()
        let matching = status?.udid == nil || status?.udid == row.udid
        let installedAt = matching ? status?.installedAtUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? now : now
        let expiresAt = matching ? status?.expiresAtUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? now.addingTimeInterval(7 * 86_400) : now.addingTimeInterval(7 * 86_400)
        let record = IOSInstallRecord(udid: row.udid,
                                      name: row.name,
                                      bundleId: (matching ? status?.bundleId : nil) ?? bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
                                      source: (matching ? status?.sourceIpa : nil) ?? source,
                                      sha256: (matching ? status?.sourceSha256 : nil) ?? sha,
                                      teamId: matching ? status?.teamId : nil,
                                      installedAt: installedAt,
                                      expiresAt: expiresAt,
                                      refreshedAt: nil,
                                      lastStatus: "installed")
        records[row.udid] = record
        installStates[row.udid] = IOSInstallState.installed
        saveRecords()
    }

    private func updateRecordAfterRefresh(cli: URL, udid: String) async {
        let status = await loadStatus(cli: cli, udid: udid)
        guard var record = records[udid] else { return }
        let now = Date()
        if status?.udid == nil || status?.udid == udid {
            if let expires = status?.expiresAtUnix {
                record.expiresAt = Date(timeIntervalSince1970: TimeInterval(expires))
            } else {
                record.expiresAt = now.addingTimeInterval(7 * 86_400)
            }
            record.refreshedAt = now
            if let bundle = status?.bundleId, !bundle.isEmpty {
                record.bundleId = bundle
            }
        } else {
            record.expiresAt = now.addingTimeInterval(7 * 86_400)
            record.refreshedAt = now
        }
        record.lastStatus = "refreshed"
        records[udid] = record
        installStates[udid] = IOSInstallState.installed
        saveRecords()
    }

    private func loadStatus(cli: URL,
                            udid: String? = nil,
                            bundleID: String? = nil) async -> IOSStatusReport? {
        var arguments = ["status", "--json"]
        if let udid, !udid.isEmpty {
            arguments += ["--udid", udid]
        }
        if let bundleID, !bundleID.isEmpty {
            arguments += ["--bundle-id", bundleID]
        }
        let result = await CLIProcessRunner.run(executable: cli, arguments: arguments)
        guard result.status == 0,
              let data = result.output.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(IOSStatusReport.self, from: data)
    }

    private func syncConnectedDeviceNames(_ devices: [IOSDoctorDevice]) {
        var changed = false
        for device in devices {
            guard var record = records[device.udid] else { continue }
            let name = IOSInstallRecord.preferredName(recordName: record.name,
                                                      udid: record.udid,
                                                      connectedName: device.displayName)
            if record.name != name {
                record.name = name
                records[record.udid] = record
                changed = true
            }
        }
        if changed {
            saveRecords()
        }
    }

    private func refreshStatuses(cli: URL, devices: [IOSDoctorDevice]) async {
        var statuses: [IOSStatusReport] = []
        var seen = Set<String>()
        if let active = await loadStatus(cli: cli) {
            statuses.append(active)
            if active.recorded, let udid = active.udid, !udid.isEmpty {
                seen.insert(udid)
            }
        }
        for device in devices where !seen.contains(device.udid) {
            seen.insert(device.udid)
            if let status = await loadStatus(cli: cli, udid: device.udid, bundleID: bundleID) {
                statuses.append(status)
            }
        }
        var states: [String: String] = [:]
        for device in devices {
            states[device.udid] = IOSInstallState.unknown
        }
        var changed = false
        for status in statuses {
            if let udid = status.udid, !udid.isEmpty, states[udid] != nil {
                states[udid] = IOSInstallState.normalize(status.installState)
            }
            if mergeStatusRecord(status: status, devices: devices) {
                changed = true
            }
        }
        installStates = states
        if changed {
            saveRecords()
        }
    }

    private func mergeStatusRecord(status: IOSStatusReport, devices: [IOSDoctorDevice]) -> Bool {
        guard let imported = IOSInstallRecord.from(status: status, name: "") else {
            return false
        }
        let existing = records[imported.udid]
        if let existing {
            let existingStamp = existing.refreshedAt ?? existing.installedAt
            let importedStamp = imported.refreshedAt ?? imported.installedAt
            guard importedStamp > existingStamp else { return false }
        }
        let deviceName = devices.first { $0.udid == imported.udid }?.displayName
        let name = IOSInstallRecord.preferredName(recordName: existing?.name,
                                                  udid: imported.udid,
                                                  connectedName: deviceName)
        guard let merged = IOSInstallRecord.merged(status: status,
                                                   into: existing,
                                                   name: name) else {
            return false
        }
        records[merged.udid] = merged
        return true
    }

    private func saveRecords() {
        try? IOSInstallRecordStore.save(records)
    }

    private func sanitizeVisible(_ text: String) -> String {
        var hidden = [bundleID]
        for record in records.values {
            hidden.append(record.bundleId)
            if let team = record.teamId {
                hidden.append(team)
            }
        }
        return IOSVisibleText.sanitize(text, hiddenIDs: hidden)
    }

    private func failureText(_ result: CLIProcessResult) -> String {
        let base: String
        switch result.status {
        case 10:
            base = L10n.text("需要先登录 Apple ID")
        case 11:
            base = L10n.text("设备连接、信任或开发者模式异常")
        case 12:
            base = L10n.text("签名组件未就绪，请先下载或修复签名组件")
        case 13:
            base = L10n.text("IPA 下载或 SHA256 校验失败")
        default:
            base = L10n.text("安装组件执行失败")
        }
        let tail = result.output
            .split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(6)
            .joined(separator: "\n")
        let visibleTail = sanitizeVisible(tail)
        return visibleTail.isEmpty ? base : "\(base)\n\(visibleTail)"
    }

    private func makeLoginScript(cli: URL, email: String) -> URL? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SodaCleanMac/Login", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        if let stale = try? FileManager.default.contentsOfDirectory(at: directory,
                                                                   includingPropertiesForKeys: nil) {
            for file in stale where file.lastPathComponent.hasPrefix("login-") {
                try? FileManager.default.removeItem(at: file)
            }
        }
        let url = directory.appendingPathComponent("login-\(UUID().uuidString).command")
        let command = IOSInstallerArguments.loginCommand(cliPath: cli.path, email: email)
        let doneMessage = IOSInstallerArguments.shellQuote(
            L10n.text("登录流程结束后，回到苏打清理点击“检查登录状态”。")
        )
        let closePrompt = IOSInstallerArguments.shellQuote(
            L10n.text("按任意键关闭此窗口...")
        )
        let script = """
        #!/bin/zsh
        \(command)
        echo
        echo \(doneMessage)
        printf '%s' \(closePrompt)
        read -k 1
        echo
        """
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        } catch {
            return nil
        }
    }
}
