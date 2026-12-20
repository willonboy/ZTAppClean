//
//  DeletionStats.swift
//  ZTAppClean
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
        return base.appendingPathComponent("ZTAppClean", isDirectory: true)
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
