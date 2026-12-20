//
//  DeletionStatsTests.swift
//  ZTAppCleanTests
//
//  Created by zt on 2026/12/20.
//

import XCTest

final class DeletionStatsTests: XCTestCase {
    private func item(path: String,
                      allowed: Bool = true,
                      reclaimedBytes: UInt64,
                      files: Int,
                      dirs: Int) -> CleanActionItem {
        CleanActionItem(path: path,
                        allowed: allowed,
                        reason: allowed ? "ok" : "policy rejected path",
                        reclaimedBytes: reclaimedBytes,
                        files: files,
                        dirs: dirs,
                        skippedProtected: 0,
                        skippedProtectedBytes: 0,
                        errors: 0,
                        leftover: false)
    }

    private func result(_ items: [CleanActionItem]) -> CleanActionResult {
        CleanActionResult(ok: items.allSatisfy(\.allowed),
                          results: items,
                          totalReclaimedBytes: items.reduce(0) { $0 + $1.reclaimedBytes },
                          totalFiles: items.reduce(0) { $0 + $1.files },
                          totalDirs: items.reduce(0) { $0 + $1.dirs },
                          totalSkippedProtected: 0,
                          totalErrors: 0)
    }

    func testRecordAccumulatesAndIgnoresEmptyDeletion() {
        var stats = DeletionStats()
        stats.record(reclaimedBytes: 100, files: 2, directories: 1)
        stats.record(reclaimedBytes: 0, files: 0, directories: 0)
        stats.record(reclaimedBytes: 50, files: 1, directories: 0)

        XCTAssertEqual(stats, DeletionStats(bytes: 150, files: 3, directories: 1, operations: 2))
        XCTAssertFalse(stats.isEmpty)
        XCTAssertTrue(DeletionStats().isEmpty)
    }

    func testSumAggregatesContainers() {
        let total = [
            DeletionStats(bytes: 10, files: 1, directories: 0, operations: 1),
            DeletionStats(bytes: 20, files: 2, directories: 3, operations: 2),
        ].reduce(DeletionStats(), +)

        XCTAssertEqual(total, DeletionStats(bytes: 30, files: 3, directories: 3, operations: 3))
    }

    func testAggregatorGroupsItemsByContainerAndCountsOneOperationPerContainer() {
        let appA = "/private/var/mobile/Containers/Data/Application/AAAA"
        let appB = "/private/var/mobile/Containers/Data/Application/BBBB"
        let raw = result([
            item(path: appA + "/Library/Caches", reclaimedBytes: 100, files: 3, dirs: 1),
            item(path: appA + "/Library/Logs/a.log", reclaimedBytes: 20, files: 1, dirs: 0),
            item(path: appB + "/Documents/big.bin", reclaimedBytes: 400, files: 1, dirs: 0),
            item(path: appA + "/Documents", allowed: false, reclaimedBytes: 0, files: 0, dirs: 0),
            item(path: appB + "/Library", allowed: false, reclaimedBytes: 0, files: 0, dirs: 0),
        ])

        let deltas = DeletionStatsAggregator.deltas(from: raw) { path in
            if path.hasPrefix(appA + "/") { return appA }
            if path.hasPrefix(appB + "/") { return appB }
            return nil
        }

        XCTAssertEqual(deltas[appA], DeletionStats(bytes: 120, files: 4, directories: 1, operations: 1))
        XCTAssertEqual(deltas[appB], DeletionStats(bytes: 400, files: 1, directories: 0, operations: 1))
        XCTAssertEqual(deltas.count, 2)
    }

    func testAggregatorSkipsFailedItemsAndUnknownContainers() {
        let raw = result([
            item(path: "/private/var/mobile/Containers/Data/Application/AAAA/Documents", allowed: false, reclaimedBytes: 0, files: 0, dirs: 0),
            item(path: "/outside/path", reclaimedBytes: 99, files: 1, dirs: 0),
        ])

        let deltas = DeletionStatsAggregator.deltas(from: raw) { _ in nil }
        XCTAssertTrue(deltas.isEmpty)
    }

    func testStoreRoundTripAndFallbackOnMissingOrCorruptFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deletion-stats-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/deletion-stats.json")

        XCTAssertTrue(DeletionStatsStore.load(from: url).isEmpty)

        let expected = [
            "/private/var/mobile/Containers/Data/Application/AAAA": DeletionStats(bytes: 120,
                                                                                   files: 4,
                                                                                   directories: 1,
                                                                                   operations: 1),
        ]
        try DeletionStatsStore.save(expected, to: url)
        XCTAssertEqual(DeletionStatsStore.load(from: url), expected)

        try Data("not json".utf8).write(to: url, options: .atomic)
        XCTAssertTrue(DeletionStatsStore.load(from: url).isEmpty)
    }
}
