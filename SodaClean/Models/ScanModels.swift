//
//  ScanModels.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import Foundation

struct InstalledContainer: Identifiable, Hashable {
    let uuid: String
    let identifier: String
    let displayName: String
    let kind: String
    let path: String
    /// App Group containers attributed to this app by iOS Settings. Their
    /// bytes are included in the app's disk usage and scan totals.
    let groupContainerPaths: [String]

    init(uuid: String,
         identifier: String,
         displayName: String,
         kind: String,
         path: String,
         groupContainerPaths: [String] = []) {
        self.uuid = uuid
        self.identifier = identifier
        self.displayName = displayName
        self.kind = kind
        self.path = path
        self.groupContainerPaths = groupContainerPaths
    }

    var id: String { path + "|" + kind }
}


/// Classifies Apple system apps. Their bundle identifiers start with
/// "com.apple"; cleaning or deleting their sandbox files is treated as a
/// high-risk operation across both apps.
enum SystemAppPolicy {
    static let bundleIdentifierPrefix = "com.apple"

    static func isSystemBundleIdentifier(_ identifier: String) -> Bool {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .hasPrefix(bundleIdentifierPrefix)
    }

    static var riskWarning: String {
        L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。")
    }
}

extension InstalledContainer {
    var isSystemApp: Bool {
        SystemAppPolicy.isSystemBundleIdentifier(identifier)
    }
}

extension Array where Element == InstalledContainer {
    /// Filters containers by localized display name or bundle identifier.
    func filtered(matching query: String) -> [InstalledContainer] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return self }
        return filter { container in
            container.displayName.localizedCaseInsensitiveContains(trimmed)
                || container.identifier.localizedCaseInsensitiveContains(trimmed)
        }
    }

    /// Sorts containers by disk usage descending. Containers whose size has not
    /// been computed yet stay at the bottom, with a stable name tie-breaker.
    func sortedByDiskSize(_ sizes: [String: UInt64]) -> [InstalledContainer] {
        sorted { lhs, rhs in
            switch (sizes[lhs.id], sizes[rhs.id]) {
            case let (left?, right?):
                if left != right { return left > right }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }
}

struct DirectoryNode: Identifiable, Hashable {
    let path: String
    /// Root of the tree this directory belongs to: the app container path or
    /// an App Group container path. Empty means the scan root (legacy).
    let rootPath: String
    let relativePath: String
    let name: String
    let depth: Int
    let bytes: UInt64
    let fileCount: Int
    let dirCount: Int
    let protectedFiles: Int
    let cleanable: Bool
    let reason: String
    let unreadable: Bool
    let truncated: Bool
    let safety: SafetyAssessment?

    init(path: String,
         relativePath: String,
         name: String,
         depth: Int,
         bytes: UInt64,
         fileCount: Int,
         dirCount: Int,
         protectedFiles: Int,
         cleanable: Bool,
         reason: String,
         unreadable: Bool,
         truncated: Bool,
         safety: SafetyAssessment? = nil,
         rootPath: String = "") {
        self.path = path
        self.rootPath = rootPath
        self.relativePath = relativePath
        self.name = name
        self.depth = depth
        self.bytes = bytes
        self.fileCount = fileCount
        self.dirCount = dirCount
        self.protectedFiles = protectedFiles
        self.cleanable = cleanable
        self.reason = reason
        self.unreadable = unreadable
        self.truncated = truncated
        self.safety = safety
    }

    var id: String { path }
}

struct RuleMatchItem: Identifiable, Hashable {
    let path: String
    let relativePath: String
    let name: String
    let isDirectory: Bool
    let bytes: UInt64
    let fileCount: Int
    let dirCount: Int
    let protectedFiles: Int
    let safety: SafetyAssessment?

    var id: String { path }
}

enum QuickDeletePolicy {
    /// Fixed top-level sandbox directories whose directory entries themselves
    /// are never deleted. Their nested contents remain deletable.
    static let fixedSandboxDirectoryNames: Set<String> = ["documents", "library", "tmp", "systemdata"]

    static func isFixedSandboxDirectory(relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 1, let name = components.first else { return false }
        return fixedSandboxDirectoryNames.contains(String(name).lowercased())
    }

    static func canDeleteDirectory(_ node: DirectoryNode,
                                   scanRoot: String,
                                   groupRoots: [String] = []) -> Bool {
        var root = scanRoot
        while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
        guard !root.isEmpty else { return false }
        guard !isFixedSandboxDirectory(relativePath: node.relativePath) else { return false }
        // Empty relativePath is a tree root (app container or App Group root):
        // the root directory itself is never deletable, only its children.
        guard !node.relativePath.isEmpty else { return false }
        var nodeRoot = node.rootPath
        while nodeRoot.count > 1 && nodeRoot.hasSuffix("/") { nodeRoot.removeLast() }
        if nodeRoot.isEmpty { nodeRoot = root }
        guard nodeRoot == root || groupRoots.contains(nodeRoot) else { return false }
        return node.path == nodeRoot + "/" + node.relativePath
    }

    static func canDeleteFile(_ entry: RemoteEntry,
                              scanRoot: String,
                              groupRoots: [String] = []) -> Bool {
        var roots: [String] = [scanRoot]
        roots.append(contentsOf: groupRoots)
        for rawRoot in roots {
            var root = rawRoot
            while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
            guard !root.isEmpty else { continue }
            let prefix = root + "/"
            guard entry.path.hasPrefix(prefix) else { continue }
            let relative = String(entry.path.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            guard !isFixedSandboxDirectory(relativePath: relative) else { continue }
            return !relative.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
        }
        return false
    }
}

struct ScanSummary {
    let root: String
    let groupRoots: [String]
    let groupBytes: UInt64
    let totalBytes: UInt64
    let fileCount: Int
    let dirCount: Int
    let protectedFiles: Int
    let symlinkCount: Int
    let specialCount: Int
    let errorCount: Int
    let truncated: Bool
    let elapsed: Double
    let cleanableBytes: UInt64
    let directories: [DirectoryNode]
    let candidates: [DirectoryNode]
    let kept: [DirectoryNode]
    let ruleMatches: [RuleMatchItem]
    let ruleset: SafetyRulesetInfo?

    init(root: String,
         groupRoots: [String] = [],
         groupBytes: UInt64 = 0,
         totalBytes: UInt64,
         fileCount: Int,
         dirCount: Int,
         protectedFiles: Int,
         symlinkCount: Int,
         specialCount: Int,
         errorCount: Int,
         truncated: Bool,
         elapsed: Double,
         cleanableBytes: UInt64,
         directories: [DirectoryNode],
         candidates: [DirectoryNode],
         kept: [DirectoryNode] = [],
         ruleMatches: [RuleMatchItem] = [],
         ruleset: SafetyRulesetInfo? = nil) {
        self.root = root
        self.groupRoots = groupRoots
        self.groupBytes = groupBytes
        self.totalBytes = totalBytes
        self.fileCount = fileCount
        self.dirCount = dirCount
        self.protectedFiles = protectedFiles
        self.symlinkCount = symlinkCount
        self.specialCount = specialCount
        self.errorCount = errorCount
        self.truncated = truncated
        self.elapsed = elapsed
        self.cleanableBytes = cleanableBytes
        self.directories = directories
        self.candidates = candidates
        self.kept = kept
        self.ruleMatches = ruleMatches
        self.ruleset = ruleset
    }
}

struct CleanActionItem: Identifiable {
    let path: String
    let allowed: Bool
    let reason: String
    let reclaimedBytes: UInt64
    let files: Int
    let dirs: Int
    let skippedProtected: Int
    let skippedProtectedBytes: UInt64
    let isDirectory: Bool
    let isSymlink: Bool
    let errors: Int
    let leftover: Bool

    var id: String { path }
}

struct CleanActionResult {
    let ok: Bool
    let results: [CleanActionItem]
    let totalReclaimedBytes: UInt64
    let totalFiles: Int
    let totalDirs: Int
    let totalSkippedProtected: Int
    let totalErrors: Int
}

struct ExportResult {
    let ok: Bool
    let path: String?
    let bytes: UInt64
    let error: String?
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

enum FileTimestamp {
    static func date(_ dict: [String: Any], _ key: String) -> Date? {
        let seconds = ModelParser.double(dict, key)
        guard seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func format(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d",
                      components.year ?? 0,
                      components.month ?? 0,
                      components.day ?? 0,
                      components.hour ?? 0,
                      components.minute ?? 0)
    }

    static func summary(createdAt: Date?, modifiedAt: Date?) -> String {
        var parts: [String] = []
        if let createdAt { parts.append(L10n.format("创建：%@", format(createdAt))) }
        if let modifiedAt { parts.append(L10n.format("修改：%@", format(modifiedAt))) }
        return parts.joined(separator: "  ")
    }
}

enum ModelParser {
    static func asDict(_ value: Any?) -> [String: Any] {
        if let dict = value as? [String: Any] { return dict }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (key, val) in dict {
                if let keyString = key as? String { out[keyString] = val }
            }
            return out
        }
        return [:]
    }

    static func string(_ dict: [String: Any], _ key: String) -> String {
        if let value = dict[key] as? String { return value }
        if let value = dict[key] as? NSString { return value as String }
        return ""
    }

    static func int(_ dict: [String: Any], _ key: String) -> Int {
        if let number = dict[key] as? NSNumber { return number.intValue }
        if let value = dict[key] as? Int { return value }
        return 0
    }

    static func uint64(_ dict: [String: Any], _ key: String) -> UInt64 {
        if let number = dict[key] as? NSNumber { return number.uint64Value }
        return 0
    }

    static func double(_ dict: [String: Any], _ key: String) -> Double {
        if let number = dict[key] as? NSNumber { return number.doubleValue }
        return 0
    }

    static func bool(_ dict: [String: Any], _ key: String) -> Bool {
        if let number = dict[key] as? NSNumber { return number.boolValue }
        if let value = dict[key] as? Bool { return value }
        return false
    }

    static func container(_ dict: [String: Any]) -> InstalledContainer {
        InstalledContainer(
            uuid: string(dict, "uuid"),
            identifier: string(dict, "identifier"),
            displayName: string(dict, "displayName"),
            kind: string(dict, "kind"),
            path: string(dict, "path"),
            groupContainerPaths: stringArray(dict, "groupContainerPaths")
        )
    }

    static func stringArray(_ dict: [String: Any], _ key: String) -> [String] {
        if let values = dict[key] as? [String] { return values }
        if let values = dict[key] as? [NSString] { return values.map { $0 as String } }
        return []
    }

    static func directory(_ dict: [String: Any]) -> DirectoryNode {
        let safety = (dict["safety"] as? [String: Any]).flatMap(SafetyAssessment.init(dictionary:))
        return DirectoryNode(
            path: string(dict, "path"),
            relativePath: string(dict, "relativePath"),
            name: string(dict, "name"),
            depth: int(dict, "depth"),
            bytes: uint64(dict, "bytes"),
            fileCount: int(dict, "fileCount"),
            dirCount: int(dict, "dirCount"),
            protectedFiles: int(dict, "protectedFiles"),
            cleanable: bool(dict, "cleanable"),
            reason: string(dict, "reason"),
            unreadable: bool(dict, "unreadable"),
            truncated: bool(dict, "truncated"),
            safety: safety,
            rootPath: string(dict, "rootPath")
        )
    }

    static func ruleMatch(_ dict: [String: Any]) -> RuleMatchItem {
        let safety = (dict["safety"] as? [String: Any]).flatMap(SafetyAssessment.init(dictionary:))
        return RuleMatchItem(
            path: string(dict, "path"),
            relativePath: string(dict, "relativePath"),
            name: string(dict, "name"),
            isDirectory: bool(dict, "isDirectory"),
            bytes: uint64(dict, "bytes"),
            fileCount: int(dict, "fileCount"),
            dirCount: int(dict, "dirCount"),
            protectedFiles: int(dict, "protectedFiles"),
            safety: safety
        )
    }

    static func scan(_ raw: [String: Any]) -> ScanSummary? {
        guard bool(raw, "ok") else { return nil }
        let directories = (raw["directories"] as? [[String: Any]] ?? []).map(directory)
        let candidates = (raw["candidates"] as? [[String: Any]] ?? []).map(directory)
        let kept = (raw["kept"] as? [[String: Any]] ?? []).map(directory)
        let ruleMatches = (raw["ruleMatches"] as? [[String: Any]] ?? []).map(ruleMatch)
        let ruleset = (raw["ruleset"] as? [String: Any]).flatMap(SafetyRulesetInfo.init(dictionary:))
        return ScanSummary(
            root: string(raw, "root"),
            groupRoots: stringArray(raw, "groupRoots"),
            groupBytes: uint64(raw, "groupBytes"),
            totalBytes: uint64(raw, "totalBytes"),
            fileCount: int(raw, "fileCount"),
            dirCount: int(raw, "dirCount"),
            protectedFiles: int(raw, "protectedFiles"),
            symlinkCount: int(raw, "symlinkCount"),
            specialCount: int(raw, "specialCount"),
            errorCount: int(raw, "errorCount"),
            truncated: bool(raw, "truncated"),
            elapsed: double(raw, "elapsed"),
            cleanableBytes: uint64(raw, "cleanableBytes"),
            directories: directories,
            candidates: candidates,
            kept: kept,
            ruleMatches: ruleMatches,
            ruleset: ruleset
        )
    }

    static func cleanResult(_ raw: [String: Any]) -> CleanActionResult {
        let items = (raw["results"] as? [[String: Any]] ?? []).map { dict in
            CleanActionItem(
                path: string(dict, "path"),
                allowed: bool(dict, "allowed"),
                reason: string(dict, "reason"),
                reclaimedBytes: uint64(dict, "reclaimedBytes"),
                files: int(dict, "files"),
                dirs: int(dict, "dirs"),
                skippedProtected: int(dict, "skippedProtected"),
                skippedProtectedBytes: uint64(dict, "skippedProtectedBytes"),
                isDirectory: bool(dict, "isDirectory"),
                isSymlink: bool(dict, "isSymlink"),
                errors: int(dict, "errors"),
                leftover: bool(dict, "leftover")
            )
        }
        return CleanActionResult(
            ok: bool(raw, "ok"),
            results: items,
            totalReclaimedBytes: uint64(raw, "totalReclaimedBytes"),
            totalFiles: int(raw, "totalFiles"),
            totalDirs: int(raw, "totalDirs"),
            totalSkippedProtected: int(raw, "totalSkippedProtected"),
            totalErrors: int(raw, "totalErrors")
        )
    }

    static func exportResult(_ raw: [String: Any]) -> ExportResult {
        let path = string(raw, "path")
        return ExportResult(
            ok: bool(raw, "ok"),
            path: path.isEmpty ? nil : path,
            bytes: uint64(raw, "bytes"),
            error: string(raw, "error")
        )
    }
}
