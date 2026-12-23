//
//  DirectoryTreeTests.swift
//  SodaCleanTests
//
//  Created by zt on 2026/12/17.
//

import XCTest

final class DirectoryTreeTests: XCTestCase {
    private func directory(_ path: String,
                           relativePath: String,
                           name: String,
                           bytes: UInt64,
                           fileCount: Int = 1,
                           cleanable: Bool = false) -> DirectoryNode {
        DirectoryNode(
            path: path,
            relativePath: relativePath,
            name: name,
            depth: relativePath.split(separator: "/").count,
            bytes: bytes,
            fileCount: fileCount,
            dirCount: 1,
            protectedFiles: 0,
            cleanable: cleanable,
            reason: "",
            unreadable: false,
            truncated: false
        )
    }

    private func file(_ name: String,
                      in directoryPath: String,
                      bytes: UInt64,
                      isDirectory: Bool = false) -> RemoteEntry {
        RemoteEntry(
            name: name,
            path: directoryPath + "/" + name,
            isDirectory: isDirectory,
            isSymlink: false,
            isRegular: !isDirectory,
            bytes: bytes,
            protected: false,
            cleanable: false,
            linkTarget: "",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_700_000_060)
        )
    }

    func testBuildTreeSortsBySizeAndNestsDirectories() {
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 300)
        let caches = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 200, cleanable: true)
        let logs = directory("/root/Library/Logs", relativePath: "Library/Logs", name: "Logs", bytes: 50)
        let documents = directory("/root/Documents", relativePath: "Documents", name: "Documents", bytes: 100)

        let nodes = DirectoryTreeBuilder.build([caches, documents, logs, library])

        XCTAssertEqual(nodes.map(\.node.relativePath), ["Library", "Documents"])
        XCTAssertEqual(nodes[0].children?.map(\.node.relativePath), ["Library/Caches", "Library/Logs"])
        XCTAssertNil(nodes[1].children)
    }

    func testFlattenedRowsExpandsLazilyAndListsDirectFilesSortedBySize() {
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 300)
        let caches = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 200, cleanable: true)
        let nodes = DirectoryTreeBuilder.build([library, caches])
        let entries = [
            file("small.txt", in: library.path, bytes: 10),
            file("nested", in: library.path, bytes: 0, isDirectory: true),
            file("big.log", in: library.path, bytes: 90),
        ]

        let collapsed = DirectoryTreeBuilder.flattenedRows(
            nodes,
            expanded: [],
            entriesByDirectory: [:],
            loadingPaths: [],
            errors: [:]
        )
        XCTAssertEqual(collapsed.count, 1)
        XCTAssertEqual(collapsed[0].id, library.path)

        let expanded = DirectoryTreeBuilder.flattenedRows(
            nodes,
            expanded: [library.path],
            entriesByDirectory: [library.path: entries],
            loadingPaths: [],
            errors: [:]
        )
        let ids = expanded.map(\.id)
        XCTAssertEqual(ids, [library.path, caches.path, library.path + "/big.log", library.path + "/small.txt"])
        XCTAssertEqual(expanded.map(\.depth), [0, 1, 1, 1])

        let cacheRows = DirectoryTreeBuilder.flattenedRows(
            nodes,
            expanded: [library.path, caches.path],
            entriesByDirectory: [library.path: entries, caches.path: []],
            loadingPaths: [],
            errors: [:]
        )
        XCTAssertTrue(cacheRows.contains { row in
            if case .status(let message) = row.content {
                return message == L10n.text("（空目录）")
            }
            return false
        })
    }

    func testBuildTreeSupportsAppGroupRootWithCollidingRelativePaths() {
        let appLibrary = DirectoryNode(path: "/root/Library",
                                       relativePath: "Library",
                                       name: "Library",
                                       depth: 1,
                                       bytes: 100,
                                       fileCount: 1,
                                       dirCount: 2,
                                       protectedFiles: 0,
                                       cleanable: false,
                                       reason: "fixed-sandbox-directory",
                                       unreadable: false,
                                       truncated: false,
                                       rootPath: "/root")
        let appCaches = DirectoryNode(path: "/root/Library/Caches",
                                      relativePath: "Library/Caches",
                                      name: "Caches",
                                      depth: 2,
                                      bytes: 100,
                                      fileCount: 1,
                                      dirCount: 1,
                                      protectedFiles: 0,
                                      cleanable: true,
                                      reason: "ok",
                                      unreadable: false,
                                      truncated: false,
                                      rootPath: "/root")
        let groupRoot = "/appgroup/group.atebits"
        let groupWrapper = DirectoryNode(path: groupRoot,
                                         relativePath: "",
                                         name: "App Group",
                                         depth: 0,
                                         bytes: 200,
                                         fileCount: 2,
                                         dirCount: 2,
                                         protectedFiles: 0,
                                         cleanable: false,
                                         reason: "app-group-root",
                                         unreadable: false,
                                         truncated: false,
                                         rootPath: groupRoot)
        let groupLibrary = DirectoryNode(path: groupRoot + "/Library",
                                         relativePath: "Library",
                                         name: "Library",
                                         depth: 1,
                                         bytes: 200,
                                         fileCount: 2,
                                         dirCount: 2,
                                         protectedFiles: 0,
                                         cleanable: false,
                                         reason: "fixed-sandbox-directory",
                                         unreadable: false,
                                         truncated: false,
                                         rootPath: groupRoot)
        let groupCaches = DirectoryNode(path: groupRoot + "/Library/Caches",
                                        relativePath: "Library/Caches",
                                        name: "Caches",
                                        depth: 2,
                                        bytes: 200,
                                        fileCount: 2,
                                        dirCount: 1,
                                        protectedFiles: 0,
                                        cleanable: true,
                                        reason: "ok",
                                        unreadable: false,
                                        truncated: false,
                                        rootPath: groupRoot)

        let nodes = DirectoryTreeBuilder.build([appLibrary, appCaches, groupWrapper, groupLibrary, groupCaches])

        XCTAssertEqual(nodes.map(\.node.path), [groupRoot, "/root/Library"])
        XCTAssertEqual(nodes[0].children?.map(\.node.path), [groupRoot + "/Library"])
        XCTAssertEqual(nodes[0].children?.first?.children?.map(\.node.path), [groupRoot + "/Library/Caches"])
        XCTAssertEqual(nodes[1].children?.map(\.node.path), ["/root/Library/Caches"])
    }

    func testQuickDeletePolicyAcceptsAppGroupChildrenButNotGroupRoot() {
        let groupRoot = "/private/var/mobile/Containers/Shared/AppGroup/UUID"
        let groupCaches = DirectoryNode(path: groupRoot + "/Library/Caches",
                                        relativePath: "Library/Caches",
                                        name: "Caches",
                                        depth: 2,
                                        bytes: 200,
                                        fileCount: 1,
                                        dirCount: 1,
                                        protectedFiles: 0,
                                        cleanable: true,
                                        reason: "ok",
                                        unreadable: false,
                                        truncated: false,
                                        rootPath: groupRoot)
        let wrapper = DirectoryNode(path: groupRoot,
                                    relativePath: "",
                                    name: "App Group",
                                    depth: 0,
                                    bytes: 200,
                                    fileCount: 1,
                                    dirCount: 1,
                                    protectedFiles: 0,
                                    cleanable: false,
                                    reason: "app-group-root",
                                    unreadable: false,
                                    truncated: false,
                                    rootPath: groupRoot)
        let entry = file("payload.bin", in: groupRoot + "/Library/Caches", bytes: 12)

        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(groupCaches, scanRoot: "/root"))
        XCTAssertTrue(QuickDeletePolicy.canDeleteDirectory(groupCaches, scanRoot: "/root", groupRoots: [groupRoot]))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(wrapper, scanRoot: "/root", groupRoots: [groupRoot]))
        XCTAssertFalse(QuickDeletePolicy.canDeleteFile(entry, scanRoot: "/root"))
        XCTAssertTrue(QuickDeletePolicy.canDeleteFile(entry, scanRoot: "/root", groupRoots: [groupRoot]))
    }

    func testParserReadsGroupContainerPathsAndScanRoots() {
        let container = ModelParser.container([
            "uuid": "u", "identifier": "com.atebits.Tweetie2", "displayName": "X",
            "kind": "App", "path": "/root",
            "groupContainerPaths": ["/appgroup/group.com.atebits.Tweetie2"]
        ])
        XCTAssertEqual(container.groupContainerPaths, ["/appgroup/group.com.atebits.Tweetie2"])

        let raw: [String: Any] = [
            "ok": true,
            "root": "/root",
            "groupRoots": ["/appgroup/group.com.atebits.Tweetie2"],
            "groupBytes": NSNumber(value: 200),
            "totalBytes": NSNumber(value: 300),
            "directories": [[
                "path": "/appgroup/group.com.atebits.Tweetie2",
                "rootPath": "/appgroup/group.com.atebits.Tweetie2",
                "relativePath": "",
                "name": "App Group",
                "depth": 0,
                "bytes": NSNumber(value: 200),
                "fileCount": 1,
                "dirCount": 1,
                "protectedFiles": 0,
                "cleanable": false,
                "reason": "app-group-root",
                "unreadable": false,
                "truncated": false
            ]]
        ]
        let summary = ModelParser.scan(raw)
        XCTAssertEqual(summary?.groupRoots, ["/appgroup/group.com.atebits.Tweetie2"])
        XCTAssertEqual(summary?.groupBytes, 200)
        XCTAssertEqual(summary?.directories.first?.rootPath, "/appgroup/group.com.atebits.Tweetie2")
    }

    func testFlattenedRowsShowsLoadingAndErrors() {
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 300)
        let nodes = DirectoryTreeBuilder.build([library])

        let loading = DirectoryTreeBuilder.flattenedRows(
            nodes,
            expanded: [library.path],
            entriesByDirectory: [:],
            loadingPaths: [library.path],
            errors: [:]
        )
        XCTAssertEqual(loading.count, 2)
        if case .status(let message) = loading[1].content {
            XCTAssertEqual(message, L10n.text("正在读取文件..."))
        } else {
            XCTFail("expected loading status")
        }

        let failed = DirectoryTreeBuilder.flattenedRows(
            nodes,
            expanded: [library.path],
            entriesByDirectory: [:],
            loadingPaths: [],
            errors: [library.path: "permission denied"]
        )
        if case .status(let message) = failed[1].content {
            XCTAssertTrue(message.contains("permission denied"))
        } else {
            XCTFail("expected error status")
        }
    }

    func testParseRemoteEntries() {
        let raw: [[String: Any]] = [[
            "name": "photo.jpg",
            "path": "/root/Documents/photo.jpg",
            "isDirectory": false,
            "isSymlink": false,
            "isRegular": true,
            "bytes": 1234,
            "protected": false,
            "cleanable": false,
            "linkTarget": "",
            "createdAt": 1_700_000_000.0,
            "modifiedAt": 1_700_000_060.0,
        ]]
        let entries = DirectoryTreeBuilder.parseRemoteEntries(raw)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "photo.jpg")
        XCTAssertEqual(entries[0].bytes, 1234)
        XCTAssertTrue(entries[0].isRegular)
        XCTAssertEqual(entries[0].createdAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(entries[0].modifiedAt, Date(timeIntervalSince1970: 1_700_000_060))
        XCTAssertTrue(entries[0].timestampText.contains(L10n.format("创建：%@", "")))
        XCTAssertTrue(entries[0].timestampText.contains(L10n.format("修改：%@", "")))
    }

    func testParseRemoteEntriesHandlesMissingTimestamps() {
        let raw: [[String: Any]] = [[
            "name": "legacy.txt",
            "path": "/root/Documents/legacy.txt",
            "isDirectory": false,
            "isSymlink": false,
            "isRegular": true,
            "bytes": 1,
            "protected": false,
            "cleanable": false,
            "linkTarget": "",
        ]]
        let entries = DirectoryTreeBuilder.parseRemoteEntries(raw)
        XCTAssertNil(entries[0].createdAt)
        XCTAssertNil(entries[0].modifiedAt)
        XCTAssertEqual(entries[0].timestampText, "")
    }

    func testQuickDeletePolicyAllowsNestedDirectoriesAndProtectsFixedTopLevel() {
        let root = "/root"
        let documents = directory("/root/Documents", relativePath: "Documents", name: "Documents", bytes: 100)
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 100)
        let tmp = directory("/root/tmp", relativePath: "tmp", name: "tmp", bytes: 10)
        let systemData = directory("/root/SystemData", relativePath: "SystemData", name: "SystemData", bytes: 10)
        let nested = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 50)
        let documentsNested = directory("/root/Documents/WeChatPrivate", relativePath: "Documents/WeChatPrivate", name: "WeChatPrivate", bytes: 20)
        let outside = directory("/other/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 50)

        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(documents, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(library, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(tmp, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(systemData, scanRoot: root))
        XCTAssertTrue(QuickDeletePolicy.canDeleteDirectory(nested, scanRoot: root))
        XCTAssertTrue(QuickDeletePolicy.canDeleteDirectory(documentsNested, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(outside, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteDirectory(nested, scanRoot: ""))
    }

    func testQuickDeletePolicyAllowsFilesInsideScanRootOnly() {
        let root = "/root"
        let regular = file("a.txt", in: "/root/Library/Caches", bytes: 5)
        let database = file("Chat.db", in: "/root/Documents", bytes: 6)
        let topLevel = file("meta.plist", in: "/root", bytes: 1)
        let outside = file("a.txt", in: "/root2/Library/Caches", bytes: 5)
        let traversal = RemoteEntry(
            name: "secret",
            path: "/root/Library/../../etc/passwd",
            isDirectory: false,
            isSymlink: false,
            isRegular: true,
            bytes: 1,
            protected: false,
            cleanable: false,
            linkTarget: "",
            createdAt: nil,
            modifiedAt: nil
        )

        XCTAssertTrue(QuickDeletePolicy.canDeleteFile(regular, scanRoot: root))
        XCTAssertTrue(QuickDeletePolicy.canDeleteFile(database, scanRoot: root))
        XCTAssertTrue(QuickDeletePolicy.canDeleteFile(topLevel, scanRoot: root))
        let fixedName = file("Library", in: "/root", bytes: 1)
        XCTAssertFalse(QuickDeletePolicy.canDeleteFile(fixedName, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteFile(outside, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteFile(traversal, scanRoot: root))
        XCTAssertFalse(QuickDeletePolicy.canDeleteFile(regular, scanRoot: ""))
    }

    func testAutomaticRetryPolicyStopsAfterThreeAttempts() {
        XCTAssertEqual(AutomaticRetryPolicy.maxAttempts, 3)
        XCTAssertTrue(AutomaticRetryPolicy.shouldRetry(afterAttempt: 1))
        XCTAssertTrue(AutomaticRetryPolicy.shouldRetry(afterAttempt: 2))
        XCTAssertFalse(AutomaticRetryPolicy.shouldRetry(afterAttempt: 3))
        XCTAssertGreaterThan(AutomaticRetryPolicy.delay(afterAttempt: 1), 0)
        XCTAssertGreaterThan(AutomaticRetryPolicy.delay(afterAttempt: 2), 0)
    }

    func testPreviewFileSupportSanitizesNamesAndKeepsExtension() {
        XCTAssertEqual(FilePreviewSupport.sanitizedFileName("photo.jpg"), "photo.jpg")
        XCTAssertEqual(FilePreviewSupport.sanitizedFileName("../secret.txt"), "secret.txt")
        XCTAssertEqual(FilePreviewSupport.sanitizedFileName(".."), "preview")
        XCTAssertEqual(FilePreviewSupport.sanitizedFileName("a:b.txt"), "a_b.txt")
        let longName = String(repeating: "a", count: 300) + ".txt"
        let sanitized = FilePreviewSupport.sanitizedFileName(longName)
        XCTAssertLessThanOrEqual(sanitized.utf8.count, 180)
        XCTAssertTrue(sanitized.hasSuffix(".txt"))
    }

    func testTreeSelectionToggleKeepsAncestorAndDescendantExclusive() {
        let root = "/root"
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 100)
        let caches = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 50)
        let preferences = directory("/root/Library/Preferences", relativePath: "Library/Preferences", name: "Preferences", bytes: 10)
        let log = file("a.log", in: caches.path, bytes: 5)
        let directoryPaths = Set([library.path, caches.path, preferences.path])

        var selected = TreeSelectionPolicy.toggle(path: caches.path, selected: [], directoryPaths: directoryPaths)
        XCTAssertEqual(selected, [caches.path])

        selected = TreeSelectionPolicy.toggle(path: log.path, selected: selected, directoryPaths: directoryPaths)
        XCTAssertEqual(selected, [log.path])

        selected = TreeSelectionPolicy.toggle(path: library.path, selected: selected, directoryPaths: directoryPaths)
        XCTAssertEqual(selected, [library.path])

        selected = TreeSelectionPolicy.toggle(path: preferences.path, selected: selected, directoryPaths: directoryPaths)
        XCTAssertEqual(selected, [preferences.path])

        selected = TreeSelectionPolicy.toggle(path: preferences.path, selected: selected, directoryPaths: directoryPaths)
        XCTAssertTrue(selected.isEmpty)

        selected = TreeSelectionPolicy.toggle(path: library.path, selected: [], directoryPaths: directoryPaths)
        selected = TreeSelectionPolicy.toggle(path: preferences.path, selected: selected, directoryPaths: directoryPaths)
        XCTAssertEqual(selected, [preferences.path])
    }

    func testTreeSelectionPolicyFiltersProtectedAndNestedTargets() {
        let root = "/root"
        let library = directory("/root/Library", relativePath: "Library", name: "Library", bytes: 100)
        let caches = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 50, cleanable: true)
        let nested = directory("/root/Library/Caches/Sub", relativePath: "Library/Caches/Sub", name: "Sub", bytes: 20, cleanable: true)
        let fixedDirectory = directory("/root/Documents", relativePath: "Documents", name: "Documents", bytes: 10)
        let outsideDirectory = directory("/other/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 10)
        let cachesLog = file("a.log", in: caches.path, bytes: 5)
        let nestedLog = file("b.log", in: nested.path, bytes: 2)
        let topFile = file("meta.plist", in: root, bytes: 3)
        let fixedFile = file("Library", in: root, bytes: 1)
        let outsideFile = file("outside.txt", in: "/root2/Library/Caches", bytes: 9)

        let selectedPaths: Set<String> = [
            library.path, caches.path, nested.path, fixedDirectory.path, outsideDirectory.path,
            cachesLog.path, nestedLog.path, topFile.path, fixedFile.path, outsideFile.path
        ]
        let selection = TreeSelectionPolicy.selection(
            directories: [fixedDirectory, outsideDirectory, library, nested, caches],
            files: [cachesLog, nestedLog, topFile, fixedFile, outsideFile],
            selectedPaths: selectedPaths,
            scanRoot: root
        )

        XCTAssertEqual(selection.directories.map(\.path), [caches.path])
        XCTAssertEqual(selection.files.map(\.path), [topFile.path])
        XCTAssertEqual(selection.count, 2)
        XCTAssertEqual(selection.totalBytes, 53)
        XCTAssertEqual(selection.paths, [caches.path, topFile.path])
        XCTAssertEqual(selection.names, ["Library/Caches", "meta.plist"])
        XCTAssertFalse(selection.hasFixedDirectory)
        XCTAssertTrue(selection.message.contains(L10n.format("%ld 个目录和 %ld 个文件", 1, 1)))
        XCTAssertTrue(selection.message.contains("Library/Caches"))
        XCTAssertTrue(selection.message.contains("meta.plist"))

        let fixedOnly = TreeSelectionPolicy.selection(
            directories: [fixedDirectory],
            files: [fixedFile],
            selectedPaths: [fixedDirectory.path, fixedFile.path],
            scanRoot: root
        )
        XCTAssertTrue(fixedOnly.isEmpty)
        XCTAssertTrue(TreeDeleteSelection(directories: [fixedDirectory], files: [], root: root).hasFixedDirectory)
    }

    func testTreeSelectionPolicyKeepsPartialChildSelections() {
        let root = "/root"
        let caches = directory("/root/Library/Caches", relativePath: "Library/Caches", name: "Caches", bytes: 50, cleanable: true)
        let sub = directory("/root/Library/Caches/sub", relativePath: "Library/Caches/sub", name: "sub", bytes: 20, cleanable: true)
        let a = file("a.tmp", in: caches.path, bytes: 5)
        let b = file("b.tmp", in: caches.path, bytes: 5)

        let selection = TreeSelectionPolicy.selection(
            directories: [caches, sub],
            files: [a, b],
            selectedPaths: [sub.path, a.path],
            scanRoot: root
        )

        XCTAssertEqual(selection.directories.map(\.path), [sub.path])
        XCTAssertEqual(selection.files.map(\.path), [a.path])
        XCTAssertEqual(selection.paths, [sub.path, a.path])
        XCTAssertFalse(selection.paths.contains(caches.path))
    }

    func testSystemAppPolicyAndQuickDeleteHighRiskWarning() {
        XCTAssertTrue(SystemAppPolicy.isSystemBundleIdentifier("com.apple.mobilesafari"))
        XCTAssertTrue(SystemAppPolicy.isSystemBundleIdentifier("COM.APPLE.Health"))
        XCTAssertTrue(SystemAppPolicy.isSystemBundleIdentifier(" com.apple "))
        XCTAssertFalse(SystemAppPolicy.isSystemBundleIdentifier("com.example.apple"))
        XCTAssertFalse(SystemAppPolicy.isSystemBundleIdentifier(""))

        let system = InstalledContainer(uuid: "u1",
                                        identifier: "com.apple.mobilesafari",
                                        displayName: "Safari",
                                        kind: "App",
                                        path: "/root/u1")
        let thirdParty = InstalledContainer(uuid: "u2",
                                            identifier: "com.tencent.xin",
                                            displayName: "WeChat",
                                            kind: "App",
                                            path: "/root/u2")
        XCTAssertTrue(system.isSystemApp)
        XCTAssertFalse(thirdParty.isSystemApp)

        let node = directory("/root/Library/Caches",
                             relativePath: "Library/Caches",
                             name: "Caches",
                             bytes: 10,
                             cleanable: true)
        let normalTarget = QuickDeleteTarget(directory: node)
        XCTAssertEqual(normalTarget.title, L10n.text("确认快速删除该目录？"))
        XCTAssertFalse(normalTarget.message.hasPrefix(L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。")))

        let highRiskTarget = QuickDeleteTarget(directory: node, isSystemApp: true)
        XCTAssertEqual(highRiskTarget.title, L10n.text("高风险操作：确认删除系统应用内容？"))
        XCTAssertTrue(highRiskTarget.message.hasPrefix(L10n.text("系统应用（Bundle ID 以 com.apple 开头）可能影响系统功能，清理或删除均不建议。")))
    }
}
