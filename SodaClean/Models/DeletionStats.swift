//
//  DeletionStats.swift
//  SodaClean
//
//  Created by zt on 2026/12/20.
//

import Foundation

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

struct ContainerDeletionAttribution: Equatable {
    let containerPath: String
    let relativePath: String
}

/// Maps a deleted path (app container or one of its App Group containers)
/// back to the owning app container for stats, history and rule export.
enum ContainerDeletionAttributor {
    static func resolve(path: String,
                        containers: [InstalledContainer]) -> ContainerDeletionAttribution? {
        let target = normalize(path)
        guard !target.isEmpty else { return nil }
        for container in containers {
            let root = normalize(container.path)
            if let relative = relativePath(target, under: root) {
                return ContainerDeletionAttribution(containerPath: container.path,
                                                    relativePath: relative)
            }
            for group in container.groupContainerPaths {
                let groupRoot = normalize(group)
                if let relative = relativePath(target, under: groupRoot) {
                    return ContainerDeletionAttribution(containerPath: container.path,
                                                        relativePath: relative)
                }
            }
        }
        return nil
    }

    private static func normalize(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private static func relativePath(_ target: String, under root: String) -> String? {
        guard !root.isEmpty, target.hasPrefix(root + "/") else { return nil }
        let relative = String(target.dropFirst(root.count + 1))
        return relative.isEmpty ? nil : relative
    }
}

enum DeletionStatsAggregator {
    /// Groups one delete command's per-item results by container path. Each
    /// container that had at least one item removed counts as one operation.
    static func deltas(from result: CleanActionResult,
                       containerForPath: (String) -> String?) -> [String: DeletionStats] {
        var totals: [String: (bytes: UInt64, files: Int, directories: Int)] = [:]
        for item in result.results {
            guard item.reclaimedBytes > 0 || item.files > 0 || item.dirs > 0 else { continue }
            guard let container = containerForPath(item.path), !container.isEmpty else { continue }
            var entry = totals[container] ?? (0, 0, 0)
            entry.bytes += item.reclaimedBytes
            entry.files += item.files
            entry.directories += item.dirs
            totals[container] = entry
        }
        var deltas: [String: DeletionStats] = [:]
        for (container, entry) in totals {
            deltas[container] = DeletionStats(bytes: entry.bytes,
                                              files: entry.files,
                                              directories: entry.directories,
                                              operations: 1)
        }
        return deltas
    }
}

enum DeletionStatsStore {
    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SodaClean", isDirectory: true)
            .appendingPathComponent("deletion-stats.json")
    }

    static func load(from url: URL) -> [String: DeletionStats] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: DeletionStats].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func save(_ stats: [String: DeletionStats], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(stats)
        try data.write(to: url, options: .atomic)
    }
}

struct DeletionRecordedItem: Codable, Equatable {
    let path: String
    let relativePath: String
    let kind: String
    let reclaimedBytes: UInt64
    let files: Int
    let dirs: Int
    let skippedProtected: Int
    let errors: Int
    let leftover: Bool
}

struct DeletionRecord: Codable, Equatable {
    let id: UUID
    let date: Date
    let containerPath: String
    let bundleId: String
    let appName: String
    let items: [DeletionRecordedItem]
}

enum DeletionRecordStore {
    static let maxRecords = 200

    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SodaClean", isDirectory: true)
            .appendingPathComponent("deletion-records.json")
    }

    static func load(from url: URL) -> [DeletionRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder().decode([DeletionRecord].self, from: data) else {
            return []
        }
        return trimmed(decoded)
    }

    static func save(_ records: [DeletionRecord], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try encoder().encode(trimmed(records))
        try data.write(to: url, options: .atomic)
    }

    static func trimmed(_ records: [DeletionRecord]) -> [DeletionRecord] {
        let sorted = records.sorted { $0.date < $1.date }
        guard sorted.count > maxRecords else { return sorted }
        return Array(sorted.suffix(maxRecords))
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

enum DeletionRuleDraftBuilder {
    static func makeData(records: [DeletionRecord],
                         bundleId: String,
                         now: Date = Date()) -> Data? {
        var latestByPath: [String: DeletionRecordedItem] = [:]
        for record in records.sorted(by: { $0.date < $1.date }) {
            for item in record.items {
                latestByPath[item.relativePath] = item
            }
        }
        let items = latestByPath.values.sorted {
            $0.relativePath < $1.relativePath
        }

        var rules: [[String: Any]] = []
        var usedRuleIDs = Set<String>()
        for item in items {
            guard rules.count < 512,
                  let rule = makeRule(item: item,
                                      index: rules.count + 1,
                                      usedRuleIDs: &usedRuleIDs) else { continue }
            rules.append(rule)
        }
        guard !rules.isEmpty else { return nil }

        let payload: [String: Any] = [
            "schemaVersion": 1,
            "bundleId": bundleId,
            "updatedAt": exportDateFormatter().string(from: now),
            "source": "SodaClean deleted paths",
            "rules": rules
        ]

        return try? JSONSerialization.data(withJSONObject: payload,
                                           options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func makeRule(item: DeletionRecordedItem,
                                 index: Int,
                                 usedRuleIDs: inout Set<String>) -> [String: Any]? {
        guard item.errors == 0, !item.leftover else { return nil }
        let path = item.relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.contains("//"),
              !path.contains("\\"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains("..") else {
            return nil
        }
        if item.kind == "directory", isFixedSandboxRoot(path) {
            return nil
        }

        let match = item.kind == "directory" ? "prefix" : "exact"
        let ruleID = ruleIdentifier(index: index, path: path, used: &usedRuleIDs)
        return [
            "id": ruleID,
            "path": path,
            "match": match,
            "action": "review",
            "category": category(for: path)
        ]
    }

    private static func ruleIdentifier(index: Int, path: String, used: inout Set<String>) -> String {
        let prefix = "deleted-\(index)"
        let slug = path.lowercased()
            .replacingOccurrences(of: "[^a-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        let fallback = slug.isEmpty ? "item" : slug
        let available = max(1, 128 - prefix.count - 1)
        var candidate = "\(prefix)-\(String(fallback.prefix(available)))"
        var suffix = 2
        while used.contains(candidate) {
            let suffixText = "-\(suffix)"
            let maxBase = max(1, 128 - prefix.count - 1 - suffixText.count)
            candidate = "\(prefix)-\(String(fallback.prefix(maxBase)))\(suffixText)"
            suffix += 1
        }
        used.insert(candidate)
        return candidate
    }

    private static func category(for path: String) -> String {
        let lower = path.lowercased()
        if lower.hasPrefix("library/caches") || lower.contains("/caches/") {
            return "cache"
        }
        if lower.hasPrefix("tmp") || lower.hasPrefix("temp") || lower.contains("/tmp/") || lower.contains("/temp/") {
            return "temp"
        }
        if lower.hasPrefix("library/logs") || lower.contains("/logs/") || lower.hasSuffix(".log") {
            return "log"
        }
        if lower.contains("thumbnail") || lower.contains("thumb") {
            return "thumbnail"
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if ["mp4", "mov", "m4v", "avi", "mkv", "jpg", "jpeg", "png", "gif", "webp", "heic", "mp3", "wav", "aac", "flac"].contains(ext) {
            return "media"
        }
        if ["sqlite", "sqlite3", "db", "realm", "mmkv", "wal", "shm", "journal"].contains(ext) {
            return "database"
        }
        return "other"
    }

    private static func isFixedSandboxRoot(_ path: String) -> Bool {
        let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["Documents", "Library", "tmp", "SystemData"].contains(normalized)
    }

    private static func exportDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
