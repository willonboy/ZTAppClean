//
//  DeletionStatsTests.swift
//  SodaCleanTests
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
                        isDirectory: false,
                        isSymlink: false,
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

    func testAttributorMapsAppGroupPathsToOwningAppContainer() {
        let app = "/private/var/mobile/Containers/Data/Application/AAAA"
        let group = "/private/var/mobile/Containers/Shared/AppGroup/GGGG"
        let container = InstalledContainer(uuid: "u",
                                           identifier: "com.example.app",
                                           displayName: "Example",
                                           kind: "App",
                                           path: app,
                                           groupContainerPaths: [group])

        let appDeleted = ContainerDeletionAttributor.resolve(path: app + "/Library/Caches/x",
                                                             containers: [container])
        XCTAssertEqual(appDeleted, ContainerDeletionAttribution(containerPath: app,
                                                                relativePath: "Library/Caches/x"))

        let groupDeleted = ContainerDeletionAttributor.resolve(path: group + "/Library/Caches/y",
                                                               containers: [container])
        XCTAssertEqual(groupDeleted, ContainerDeletionAttribution(containerPath: app,
                                                                  relativePath: "Library/Caches/y"))
        XCTAssertNil(ContainerDeletionAttributor.resolve(path: group, containers: [container]))
        XCTAssertNil(ContainerDeletionAttributor.resolve(path: "/elsewhere/file",
                                                         containers: [container]))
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

    func testDeletionRecordStoreRoundTripsAndKeepsNewestRecords() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deletion-record-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/deletion-records.json")

        XCTAssertTrue(DeletionRecordStore.load(from: url).isEmpty)

        let base = Date(timeIntervalSince1970: 1_767_000_000)
        let records = (0..<(DeletionRecordStore.maxRecords + 2)).map { index in
            DeletionRecord(id: UUID(),
                           date: base.addingTimeInterval(TimeInterval(index)),
                           containerPath: "/app/AAAA",
                           bundleId: "com.example.demo",
                           appName: "Demo",
                           items: [DeletionRecordedItem(path: "/app/AAAA/Library/Caches/\(index)",
                                                        relativePath: "Library/Caches/\(index)",
                                                        kind: "file",
                                                        reclaimedBytes: 10,
                                                        files: 1,
                                                        dirs: 0,
                                                        skippedProtected: 0,
                                                        errors: 0,
                                                        leftover: false)])
        }
        try DeletionRecordStore.save(records, to: url)

        let loaded = DeletionRecordStore.load(from: url)
        XCTAssertEqual(loaded.count, DeletionRecordStore.maxRecords)
        XCTAssertEqual(loaded.first?.id, records[2].id)
        XCTAssertEqual(loaded.last?.id, records.last?.id)

        try Data("not json".utf8).write(to: url, options: .atomic)
        XCTAssertTrue(DeletionRecordStore.load(from: url).isEmpty)
    }

    func testDeletionRuleDraftDeduplicatesPathsAndValidates() throws {
        let base = Date(timeIntervalSince1970: 1_767_000_000)
        let path = "/app/AAAA/Library/Caches/foo"
        let records = [
            DeletionRecord(id: UUID(),
                           date: base,
                           containerPath: "/app/AAAA",
                           bundleId: "com.example.demo",
                           appName: "Demo",
                           items: [
                            DeletionRecordedItem(path: path,
                                                 relativePath: "Library/Caches/foo",
                                                 kind: "directory",
                                                 reclaimedBytes: 1024,
                                                 files: 3,
                                                 dirs: 1,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                            DeletionRecordedItem(path: "/app/AAAA/Library/Caches/bar.tmp",
                                                 relativePath: "Library/Caches/bar.tmp",
                                                 kind: "file",
                                                 reclaimedBytes: 10,
                                                 files: 1,
                                                 dirs: 0,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                           ]),
            DeletionRecord(id: UUID(),
                           date: base.addingTimeInterval(20),
                           containerPath: "/app/AAAA",
                           bundleId: "com.example.demo",
                           appName: "Demo",
                           items: [
                            DeletionRecordedItem(path: path,
                                                 relativePath: "Library/Caches/foo",
                                                 kind: "directory",
                                                 reclaimedBytes: 0,
                                                 files: 2,
                                                 dirs: 1,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                            DeletionRecordedItem(path: "/app/AAAA/Documents",
                                                 relativePath: "Documents",
                                                 kind: "directory",
                                                 reclaimedBytes: 0,
                                                 files: 1,
                                                 dirs: 0,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                           ]),
        ]

        let data = try XCTUnwrap(DeletionRuleDraftBuilder.makeData(records: records,
                                                                   bundleId: "com.example.demo",
                                                                   now: base.addingTimeInterval(60)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["bundleId"] as? String, "com.example.demo")
        XCTAssertEqual(object["source"] as? String, "SodaClean deleted paths")
        XCTAssertNil(object["deletedItems"])
        XCTAssertNil(object["summary"])

        let rules = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.count, 2)
        XCTAssertEqual(rules[0]["path"] as? String, "Library/Caches/bar.tmp")
        XCTAssertEqual(rules[0]["match"] as? String, "exact")
        XCTAssertEqual(rules[0]["action"] as? String, "review")
        XCTAssertEqual(rules[1]["path"] as? String, "Library/Caches/foo")
        XCTAssertEqual(rules[1]["match"] as? String, "prefix")
        XCTAssertNil(rules[1]["deletedAt"])
        XCTAssertNil(rules[1]["files"])
        XCTAssertEqual(Set(rules.compactMap { $0["id"] as? String }).count, rules.count)

        let ruleData = try JSONSerialization.data(withJSONObject: object)
        let file = try JSONDecoder().decode(SafetyRuleFile.self, from: ruleData)
        XCTAssertNil(SafetyRuleValidation.validate(file: file, expectedBundleId: "com.example.demo"))

        let fixedOnly = [
            DeletionRecord(id: UUID(),
                           date: base,
                           containerPath: "/app/AAAA",
                           bundleId: "com.example.demo",
                           appName: "Demo",
                           items: [
                            DeletionRecordedItem(path: "/app/AAAA/Documents",
                                                 relativePath: "Documents",
                                                 kind: "directory",
                                                 reclaimedBytes: 0,
                                                 files: 1,
                                                 dirs: 0,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                           ]),
        ]
        XCTAssertNil(DeletionRuleDraftBuilder.makeData(records: fixedOnly,
                                                       bundleId: "com.example.demo"))
    }

    func testDeletionRuleDraftKeepsPartialChildrenAndSkipsIncompleteDeletes() throws {
        let base = Date(timeIntervalSince1970: 1_767_000_000)
        let records = [
            DeletionRecord(id: UUID(),
                           date: base,
                           containerPath: "/app/AAAA",
                           bundleId: "com.example.demo",
                           appName: "Demo",
                           items: [
                            DeletionRecordedItem(path: "/app/AAAA/Library/Caches/parent/a.tmp",
                                                 relativePath: "Library/Caches/parent/a.tmp",
                                                 kind: "file",
                                                 reclaimedBytes: 10,
                                                 files: 1,
                                                 dirs: 0,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                            DeletionRecordedItem(path: "/app/AAAA/Library/Caches/parent/sub",
                                                 relativePath: "Library/Caches/parent/sub",
                                                 kind: "directory",
                                                 reclaimedBytes: 20,
                                                 files: 2,
                                                 dirs: 1,
                                                 skippedProtected: 0,
                                                 errors: 0,
                                                 leftover: false),
                            DeletionRecordedItem(path: "/app/AAAA/Library/Caches/parent/incomplete",
                                                 relativePath: "Library/Caches/parent/incomplete",
                                                 kind: "directory",
                                                 reclaimedBytes: 5,
                                                 files: 1,
                                                 dirs: 0,
                                                 skippedProtected: 0,
                                                 errors: 1,
                                                 leftover: true),
                           ]),
        ]

        let data = try XCTUnwrap(DeletionRuleDraftBuilder.makeData(records: records,
                                                                   bundleId: "com.example.demo",
                                                                   now: base))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rules = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(rules.compactMap { $0["path"] as? String },
                       ["Library/Caches/parent/a.tmp", "Library/Caches/parent/sub"])
        XCTAssertEqual(rules[0]["match"] as? String, "exact")
        XCTAssertEqual(rules[1]["match"] as? String, "prefix")
        XCTAssertFalse(rules.compactMap { $0["path"] as? String }.contains("Library/Caches/parent"))
    }
}
