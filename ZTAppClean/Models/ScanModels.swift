//
//  ScanModels.swift
//  ZTAppClean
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
}

extension InstalledContainer {
    var isSystemApp: Bool {
        SystemAppPolicy.isSystemBundleIdentifier(identifier)
    }
}

extension Array where Element == InstalledContainer {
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

    static func canDeleteDirectory(_ node: DirectoryNode, scanRoot: String) -> Bool {
        var root = scanRoot
        while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
        guard !root.isEmpty else { return false }
        guard !isFixedSandboxDirectory(relativePath: node.relativePath) else { return false }
        return node.path == root + "/" + node.relativePath
    }

    static func canDeleteFile(_ entry: RemoteEntry, scanRoot: String) -> Bool {
        var root = scanRoot
        while root.count > 1 && root.hasSuffix("/") { root.removeLast() }
        guard !root.isEmpty else { return false }
        let prefix = root + "/"
        guard entry.path.hasPrefix(prefix) else { return false }
        let relative = String(entry.path.dropFirst(prefix.count))
        guard !relative.isEmpty else { return false }
        guard !isFixedSandboxDirectory(relativePath: relative) else { return false }
        return !relative.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }
}

struct ScanSummary {
    let root: String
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
            path: string(dict, "path")
        )
    }

    static func directory(_ dict: [String: Any]) -> DirectoryNode {
        DirectoryNode(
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
            truncated: bool(dict, "truncated")
        )
    }

    static func scan(_ raw: [String: Any]) -> ScanSummary? {
        guard bool(raw, "ok") else { return nil }
        let directories = (raw["directories"] as? [[String: Any]] ?? []).map(directory)
        let candidates = (raw["candidates"] as? [[String: Any]] ?? []).map(directory)
        return ScanSummary(
            root: string(raw, "root"),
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
            candidates: candidates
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
