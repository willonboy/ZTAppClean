//
//  MacClientTests.swift
//  SodaCleanMacTests
//
//  Created by zt on 2026/12/17.
//

import CryptoKit
import Network
import XCTest

final class MockBridgeServer {
    private let queue = DispatchQueue(label: "com.zt.appclean.mockbridge")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var resumed = false
    private let lock = NSLock()
    private var writes: [String: Data] = [:]
    private var deletes: [[String]] = []
    private var scans: [String] = []
    private var mkdirs: [String] = []
    private var symlinks: [[String: String]] = []
    let identity = BridgeIdentity.generate(name: "Mock iPhone")
    private var secureChannel: BridgeSecureChannel?
    private var clientFinished = false
    private var buffer = Data()
    var largeFileBytes = 0
    var extraFiles: [(name: String, bytes: Int)] = []
    var payloads: [String: Data] = [:]
    var deleteFailureReason: String?
    var deleteDelayNanoseconds: UInt64 = 0
    var additionalAppContainerUUIDs: [String] = []
    var remoteNamedAppIdentifier: String?

    var trustRecord: BridgePeerRecord {
        BridgePeerRecord(id: identity.deviceId,
                         name: identity.name,
                         publicKey: identity.publicKeyData,
                         canModify: true,
                         pairedAt: Date())
    }

    func recordedWrites() -> [String: Data] {
        lock.lock(); defer { lock.unlock() }
        return writes
    }

    func recordedDeletes() -> [[String]] {
        lock.lock(); defer { lock.unlock() }
        return deletes
    }

    func recordedScans() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return scans
    }

    func recordedMkdirs() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return mkdirs
    }

    func recordedSymlinks() -> [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        return symlinks
    }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let newListener = try NWListener(using: parameters, on: .any)
        listener = newListener
        return try await withCheckedThrowingContinuation { continuation in
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if self.resumed { return }
                switch state {
                case .ready:
                    self.resumed = true
                    self.port = newListener.port?.rawValue ?? 0
                    continuation.resume(returning: self.port)
                case .failed(let error):
                    self.resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            newListener.start(queue: self.queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        secureChannel = nil
        clientFinished = false
        buffer.removeAll()
        connection.start(queue: queue)
        receive(connection)
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            self.processBuffer(connection: connection)
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.receive(connection)
        }
    }

    private func processBuffer(connection: NWConnection) {
        do {
            while true {
                if secureChannel == nil {
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &buffer,
                                                                     maxBytes: BridgeFrameCodec.handshakeMaxBytes) else {
                        return
                    }
                    try processClientHello(frame, connection: connection)
                } else {
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &buffer,
                                                                     maxBytes: BridgeFrameCodec.secureMaxBytes) else {
                        return
                    }
                    let payload = try secureChannel?.open(frame) ?? Data()
                    if !clientFinished {
                        clientFinished = true
                        try sendSecure(BridgeHandshake.finishedPayload, connection: connection)
                    } else {
                        processRequest(payload, connection: connection)
                    }
                }
            }
        } catch {
            connection.cancel()
        }
    }

    private func processClientHello(_ frame: Data, connection: NWConnection) throws {
        let clientHello = try BridgeHandshake.decodeHello(frame)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let serverHello = BridgeHandshake.makeServerHello(identity: identity,
                                                          ephemeralKey: ephemeral,
                                                          nonce: BridgeHandshake.freshNonce())
        let serverStatic = try identity.privateKey()
        let result = try BridgeHandshake.deriveServerSession(clientHello: clientHello,
                                                             serverHello: serverHello,
                                                             serverStaticKey: serverStatic,
                                                             serverEphemeralKey: ephemeral)
        secureChannel = BridgeSecureChannel(clientToServerKey: result.clientToServerKey,
                                            serverToClientKey: result.serverToClientKey,
                                            isClient: false)
        connection.send(content: BridgeFrameCodec.encode(try BridgeHandshake.encode(serverHello)),
                        completion: .contentProcessed { _ in })
    }

    private func sendSecure(_ payload: Data, connection: NWConnection) throws {
        guard let secureChannel else { return }
        let sealed = try secureChannel.seal(payload)
        connection.send(content: BridgeFrameCodec.encode(sealed),
                        completion: .contentProcessed { _ in })
    }

    private func processRequest(_ payload: Data, connection: NWConnection) {
        guard let request = BridgeProtocol.decodeObject(payload) else { return }
        let id = BridgeProtocol.string(request, "id")
        let command = BridgeProtocol.string(request, "command")
        let params = request["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch command {
        case "permissions":
            let action = BridgeProtocol.string(params, "action")
            result = action == "request_modify"
                ? ["ok": true, "modifyApproved": true]
                : ["ok": true, "canModify": true, "modifyApproved": true]
        case "ping":
            result = ["ok": true, "app": "Mock", "port": Int(port), "clients": 1]
        case "connect":
            result = ["ok": true, "connected": true, "identity": "mock-device"]
        case "status":
            result = ["ok": true, "connected": true]
        case "discover":
            var containers: [[String: Any]] = [
                ["uuid": "uuid-app", "identifier": "com.example.app", "displayName": "示例应用", "kind": "App", "path": "/private/var/mobile/Containers/Data/Application/uuid-app"],
                ["uuid": "uuid-ext", "identifier": "com.example.app.ext", "displayName": "示例扩展", "kind": "Extension", "path": "/private/var/mobile/Containers/Data/PluginKitPlugin/uuid-ext"],
            ]
            for uuid in additionalAppContainerUUIDs {
                containers.append([
                    "uuid": uuid,
                    "identifier": "com.example.\(uuid)",
                    "displayName": "应用 \(uuid)",
                    "kind": "App",
                    "path": "/private/var/mobile/Containers/Data/Application/\(uuid)",
                ])
            }
            if let identifier = remoteNamedAppIdentifier {
                containers.append([
                    "uuid": "uuid-remote",
                    "identifier": identifier,
                    "displayName": identifier,
                    "kind": "App",
                    "path": "/private/var/mobile/Containers/Data/Application/uuid-remote",
                ])
            }
            result = [
                "ok": true,
                "note": "mock containers",
                "containers": containers,
            ]
        case "size":
            result = ["ok": true, "bytes": 2048]
        case "scan":
            let params = request["params"] as? [String: Any] ?? [:]
            let root = params["path"] as? String ?? ""
            lock.lock()
            scans.append(root)
            lock.unlock()
            let caches: [String: Any] = [
                "path": root + "/Library/Caches",
                "relativePath": "Library/Caches",
                "name": "Caches",
                "depth": 2,
                "bytes": 1024,
                "fileCount": 1,
                "dirCount": 1,
                "protectedFiles": 0,
                "cleanable": true,
                "reason": "caches",
                "unreadable": false,
                "truncated": false,
            ]
            result = [
                "ok": true,
                "root": root,
                "totalBytes": 2048,
                "fileCount": 2,
                "dirCount": 2,
                "protectedFiles": 0,
                "symlinkCount": 0,
                "specialCount": 0,
                "errorCount": 0,
                "truncated": false,
                "elapsed": 0.01,
                "cleanableBytes": 1024,
                "directories": [
                    [
                        "path": root + "/Library",
                        "relativePath": "Library",
                        "name": "Library",
                        "depth": 1,
                        "bytes": 2048,
                        "fileCount": 2,
                        "dirCount": 2,
                        "protectedFiles": 0,
                        "cleanable": false,
                        "reason": "root",
                        "unreadable": false,
                        "truncated": false,
                    ],
                    caches,
                ],
                "candidates": [caches],
            ]
        case "list":
            let params = request["params"] as? [String: Any] ?? [:]
            let path = params["path"] as? String ?? ""
            let root = "/private/var/mobile/Containers/Data/Application/uuid-app"
            if path == root + "/Library/Caches" {
                var entries: [[String: Any]] = [
                    ["name": "a.txt", "path": path + "/a.txt", "isDirectory": false, "isSymlink": false, "isRegular": true, "bytes": 5, "protected": false, "cleanable": false, "linkTarget": "", "createdAt": 1700000000.0, "modifiedAt": 1700000060.0],
                    ["name": "Chat.db", "path": path + "/Chat.db", "isDirectory": false, "isSymlink": false, "isRegular": true, "bytes": 6, "protected": true, "cleanable": false, "linkTarget": ""],
                    ["name": "link", "path": path + "/link", "isDirectory": false, "isSymlink": true, "isRegular": false, "bytes": 0, "protected": false, "cleanable": false, "linkTarget": "a.txt"],
                    ["name": "sub", "path": path + "/sub", "isDirectory": true, "isSymlink": false, "isRegular": false, "bytes": 0, "protected": false, "cleanable": false, "linkTarget": ""],
                ]
                if largeFileBytes > 0 {
                    entries.append(["name": "large.bin", "path": path + "/large.bin", "isDirectory": false, "isSymlink": false, "isRegular": true, "bytes": largeFileBytes, "protected": false, "cleanable": false, "linkTarget": ""])
                }
                for file in extraFiles {
                    entries.append(["name": file.name, "path": path + "/" + file.name, "isDirectory": false, "isSymlink": false, "isRegular": true, "bytes": file.bytes, "protected": false, "cleanable": false, "linkTarget": ""])
                }
                result = ["ok": true, "entries": entries]
            } else if path == root + "/Library/Caches/sub" {
                result = [
                    "ok": true,
                    "entries": [
                        ["name": "nested.txt", "path": path + "/nested.txt", "isDirectory": false, "isSymlink": false, "isRegular": true, "bytes": 3, "protected": false, "cleanable": false],
                    ],
                ]
            } else {
                result = ["ok": true, "entries": []]
            }
        case "read":
            let params = request["params"] as? [String: Any] ?? [:]
            let path = params["path"] as? String ?? ""
            let filename = (path as NSString).lastPathComponent
            let standardPayloads = ["a.txt": "hello", "Chat.db": "secret", "nested.txt": "abc"]
            var fullData: Data? = payloads[filename]
            if fullData == nil, filename == "large.bin", largeFileBytes > 0 {
                var bytes = Data()
                for i in 0..<largeFileBytes { bytes.append(UInt8(i % 251)) }
                fullData = bytes
            } else if fullData == nil, let text = standardPayloads[filename] {
                fullData = Data(text.utf8)
            }
            if let full = fullData {
                if let offsetNumber = params["offset"] as? NSNumber {
                    let offset = Int(offsetNumber.uint64Value)
                    if offset > full.count {
                        result = ["ok": false, "error": "offset beyond file size"]
                    } else {
                        let maxBytes = max(1, (params["maxBytes"] as? NSNumber)?.intValue ?? 8 * 1024 * 1024)
                        let end = min(full.count, offset + maxBytes)
                        let chunk = full.subdata(in: offset..<end)
                        result = ["ok": true, "offset": offset, "size": full.count, "length": chunk.count,
                                  "data": chunk.base64EncodedString()]
                    }
                } else {
                    result = ["ok": true, "data": full.base64EncodedString(), "bytes": full.count, "size": full.count]
                }
            } else {
                result = ["ok": false, "error": "not found"]
            }
        case "write":
            let params = request["params"] as? [String: Any] ?? [:]
            let path = params["path"] as? String ?? ""
            let base64 = params["data"] as? String ?? ""
            let data = Data(base64Encoded: base64) ?? Data()
            let offset = (params["offset"] as? NSNumber)?.intValue ?? 0
            lock.lock()
            if offset == 0 {
                writes[path] = data
            } else {
                var existing = writes[path] ?? Data()
                if existing.count < offset {
                    existing.append(Data(count: offset - existing.count))
                }
                let end = offset + data.count
                if existing.count < end {
                    existing.append(Data(count: end - existing.count))
                }
                existing.replaceSubrange(offset..<end, with: data)
                writes[path] = existing
            }
            lock.unlock()
            result = ["ok": true, "bytes": data.count, "offset": offset]
        case "mkdir":
            let params = request["params"] as? [String: Any] ?? [:]
            let path = params["path"] as? String ?? ""
            lock.lock()
            mkdirs.append(path)
            lock.unlock()
            result = ["ok": true, "path": path, "created": true]
        case "symlink":
            let params = request["params"] as? [String: Any] ?? [:]
            let path = params["path"] as? String ?? ""
            let target = params["target"] as? String ?? ""
            lock.lock()
            symlinks.append(["path": path, "target": target])
            lock.unlock()
            result = ["ok": true, "path": path, "target": target, "created": true]
        case "delete":
            let params = request["params"] as? [String: Any] ?? [:]
            let paths = params["paths"] as? [String] ?? []
            lock.lock()
            deletes.append(paths)
            lock.unlock()
            if let reason = deleteFailureReason {
                let items = paths.map { path -> [String: Any] in
                    ["path": path, "allowed": false, "reason": reason, "reclaimedBytes": 0,
                     "files": 0, "dirs": 0, "skippedProtected": 0, "skippedProtectedBytes": 0,
                     "errors": 0, "leftover": false]
                }
                result = [
                    "ok": false,
                    "results": items,
                    "totalReclaimedBytes": 0,
                    "totalFiles": 0,
                    "totalDirs": 0,
                    "totalSkippedProtected": 0,
                    "totalErrors": 0,
                ]
            } else {
                let items = paths.map { path -> [String: Any] in
                    ["path": path, "allowed": true, "reason": "", "reclaimedBytes": 1024,
                     "files": 1, "dirs": 1, "skippedProtected": 0, "skippedProtectedBytes": 0,
                     "errors": 0, "leftover": false]
                }
                result = [
                    "ok": true,
                    "results": items,
                    "totalReclaimedBytes": 1024,
                    "totalFiles": 1,
                    "totalDirs": 1,
                    "totalSkippedProtected": 0,
                    "totalErrors": 0,
                ]
            }
        default:
            result = ["ok": true, "echo": command]
        }
        guard let response = BridgeProtocol.makeResponsePayload(id: id, ok: true, result: result) else { return }
        let delay = command == "delete" ? deleteDelayNanoseconds : 0
        if delay > 0 {
            queue.asyncAfter(deadline: .now() + .nanoseconds(Int(delay))) { [weak self] in
                try? self?.sendSecure(response, connection: connection)
            }
        } else {
            try? sendSecure(response, connection: connection)
        }
    }
}

@MainActor
final class MacClientTests: XCTestCase {
    func testConnectAllAgainstMockServer() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }

        let model = makeModel(server: server)
        model.host = "127.0.0.1"
        model.portText = String(port)

        await model.connectAll()

        XCTAssertTrue(model.transportConnected)
        XCTAssertTrue(model.deviceConnected)
        XCTAssertEqual(model.deviceIdentity, "mock-device")
        for _ in 0..<100 {
            if model.scan != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.logs.contains("transport connected"))
        XCTAssertTrue(model.logs.contains("device connected"))

        model.disconnect()
        XCTAssertFalse(model.transportConnected)
        XCTAssertFalse(model.deviceConnected)
    }

    func testDiscoverAppliesRemoteAppNamesAndCachesConfig() async throws {
        let cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-mac-appnames-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacAppNameURLProtocol.self]
        let payload = """
        {"schemaVersion":1,"updatedAt":"2026-12-21","names":{"com.example.remote":"Remote Named App"}}
        """.data(using: .utf8)!
        MacAppNameURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            guard url.host == "raw.githubusercontent.com" else {
                let response = HTTPURLResponse(url: url,
                                               statusCode: 404,
                                               httpVersion: nil,
                                               headerFields: nil)!
                return (response, Data())
            }
            let response = HTTPURLResponse(url: url,
                                           statusCode: 200,
                                           httpVersion: nil,
                                           headerFields: nil)!
            return (response, payload)
        }

        let repository = SafetyRuleRepository(session: URLSession(configuration: configuration),
                                              cacheDirectory: cacheDirectory)
        let server = MockBridgeServer()
        server.remoteNamedAppIdentifier = "com.example.remote"
        let port = try await server.start()
        defer { server.stop() }

        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-mac-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = makeModel(server: server,
                              backupRootURL: backupRoot,
                              appNameRepository: repository)
        model.host = "127.0.0.1"
        model.portText = String(port)
        await model.connectAll()

        for _ in 0..<100 {
            if model.containers.contains(where: { $0.identifier == "com.example.remote" }) {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let remote = try XCTUnwrap(model.containers.first(where: { $0.identifier == "com.example.remote" }))
        XCTAssertEqual(remote.displayName, "Remote Named App")
        XCTAssertTrue(model.logs.contains("app names loaded: 1"))

        let cacheFile = cacheDirectory
            .appendingPathComponent("AppNames", isDirectory: true)
            .appendingPathComponent("app-names.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile.path))
        model.disconnect()
    }

    func testDiscoverFiltersAppContainersAndLoadsSizes() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }

        let model = makeModel(server: server)
        model.host = "127.0.0.1"
        model.portText = String(port)
        await model.connectAll()
        XCTAssertTrue(model.transportConnected)
        for _ in 0..<100 {
            if model.scan != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        await model.discoverContainers()
        XCTAssertEqual(model.containers.map(\.kind), ["App"])
        XCTAssertEqual(model.containers.first?.displayName, "示例应用")

        let sizeKey = "/private/var/mobile/Containers/Data/Application/uuid-app|App"
        for _ in 0..<50 {
            if model.containerSizes[sizeKey] != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.containerSizes[sizeKey], 2048)

        model.disconnect()
        XCTAssertTrue(model.containerSizes.isEmpty)
    }

    func testConnectAutoLoadsContainersAndScansDirectoryTree() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }

        let model = makeModel(server: server)
        model.host = "127.0.0.1"
        model.portText = String(port)
        await model.connectAll()

        for _ in 0..<100 {
            if model.scan != nil && !model.directoryTree.isEmpty {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertEqual(model.containers.map(\.displayName), ["示例应用"])
        XCTAssertEqual(model.selectedContainerID, model.containers.first?.id)
        XCTAssertNotNil(model.scan)
        XCTAssertEqual(model.directoryTree.count, 1)
        XCTAssertEqual(model.directoryTree.first?.node.relativePath, "Library")
        XCTAssertEqual(model.directoryTree.first?.children?.first?.node.relativePath, "Library/Caches")
        XCTAssertEqual(model.scan?.candidates.first?.relativePath, "Library/Caches")
        XCTAssertNil(model.errorMessage)

        model.disconnect()
        XCTAssertNil(model.scan)
        XCTAssertTrue(model.directoryTree.isEmpty)
    }

    func testTreeDirectoryEntriesLoadLazilyAndResetOnDisconnect() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-tree-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let root = try XCTUnwrap(model.scan?.root)
        let library = root + "/Library"
        let caches = library + "/Caches"

        await model.loadTreeEntriesIfNeeded(path: library)
        XCTAssertEqual(model.treeEntriesByDirectory[library]?.isEmpty, true)
        XCTAssertNil(model.treeListErrors[library])

        await model.loadTreeEntriesIfNeeded(path: caches)
        XCTAssertNil(model.treeListErrors[caches])
        let entries = try XCTUnwrap(model.treeEntriesByDirectory[caches])
        XCTAssertEqual(entries.map(\.name), ["a.txt", "Chat.db", "link", "sub"])
        XCTAssertEqual(entries.first(where: { $0.name == "Chat.db" })?.protected, true)
        XCTAssertEqual(entries.first(where: { $0.name == "link" })?.linkTarget, "a.txt")
        let timed = try XCTUnwrap(entries.first(where: { $0.name == "a.txt" }))
        XCTAssertEqual(timed.createdAt, Date(timeIntervalSince1970: 1700000000))
        XCTAssertEqual(timed.modifiedAt, Date(timeIntervalSince1970: 1700000060))
        XCTAssertTrue(timed.timestampText.contains(L10n.format("创建：%@", "")))
        XCTAssertTrue(timed.timestampText.contains(L10n.format("修改：%@", "")))
        XCTAssertEqual(entries.first(where: { $0.name == "Chat.db" })?.timestampText, "")

        model.disconnect()
        XCTAssertTrue(model.treeEntriesByDirectory.isEmpty)
        XCTAssertTrue(model.treeListErrors.isEmpty)
    }

    func testBuildDirectoryTreeGroupsNestedDirectories() {
        let nodes = [
            DirectoryNode(path: "/r/Library/Caches", relativePath: "Library/Caches", name: "Caches", depth: 2, bytes: 100, fileCount: 1, dirCount: 1, protectedFiles: 0, cleanable: true, reason: "caches", unreadable: false, truncated: false),
            DirectoryNode(path: "/r/Documents", relativePath: "Documents", name: "Documents", depth: 1, bytes: 500, fileCount: 2, dirCount: 1, protectedFiles: 0, cleanable: false, reason: "root", unreadable: false, truncated: false),
            DirectoryNode(path: "/r/Library", relativePath: "Library", name: "Library", depth: 1, bytes: 300, fileCount: 3, dirCount: 2, protectedFiles: 0, cleanable: false, reason: "root", unreadable: false, truncated: false),
        ]
        let tree = MacCleanerModel.buildDirectoryTree(nodes)
        XCTAssertEqual(tree.map(\.node.relativePath), ["Documents", "Library"])
        XCTAssertEqual(tree.first?.children, nil)
        XCTAssertEqual(tree.last?.children?.map(\.node.relativePath), ["Library/Caches"])
    }

    func testContainersSortByDiskSizeDescending() {
        let containers = [
            InstalledContainer(uuid: "u1", identifier: "com.example.unknown", displayName: "Unknown", kind: "App", path: "/p/u1"),
            InstalledContainer(uuid: "u2", identifier: "com.example.small", displayName: "Small", kind: "App", path: "/p/u2"),
            InstalledContainer(uuid: "u3", identifier: "com.example.big", displayName: "Big", kind: "App", path: "/p/u3"),
            InstalledContainer(uuid: "u4", identifier: "com.example.pending", displayName: "Pending", kind: "App", path: "/p/u4"),
        ]
        let sizes: [String: UInt64] = [
            "/p/u2|App": 100,
            "/p/u3|App": 9_600_000_000,
        ]
        let sorted = containers.sortedByDiskSize(sizes)
        XCTAssertEqual(sorted.map(\.displayName), ["Big", "Small", "Pending", "Unknown"])
    }

    func testSystemAppPolicyMarksComAppleContainersAsHighRisk() {
        let system = InstalledContainer(uuid: "u1",
                                        identifier: "com.apple.Health",
                                        displayName: "Health",
                                        kind: "App",
                                        path: "/p/u1")
        let thirdParty = InstalledContainer(uuid: "u2",
                                            identifier: "com.example.health",
                                            displayName: "Example Health",
                                            kind: "App",
                                            path: "/p/u2")
        XCTAssertTrue(system.isSystemApp)
        XCTAssertFalse(thirdParty.isSystemApp)
        XCTAssertTrue(SystemAppPolicy.isSystemBundleIdentifier("com.apple"))
        XCTAssertFalse(SystemAppPolicy.isSystemBundleIdentifier("org.apple.example"))
    }

    private func makeModel(server: MockBridgeServer,
                           backupRootURL: URL? = nil,
                           previewRootURL: URL? = nil,
                           previewMemoryLimitBytes: UInt64? = nil,
                           transferChunkBytes: UInt64 = 8 * 1024 * 1024,
                           appNameRepository: SafetyRuleRepository = SafetyRuleRepository()) -> MacCleanerModel {
        MacCleanerModel(backupRootURL: backupRootURL,
                        previewRootURL: previewRootURL,
                        deletionStatsURL: backupRootURL?.appendingPathComponent(".deletion-stats.json"),
                        transferChunkBytes: transferChunkBytes,
                        previewMemoryLimitBytes: previewMemoryLimitBytes,
                        appNameRepository: appNameRepository,
                        bridgeIdentity: BridgeIdentity.generate(name: "Test Mac"),
                        bridgeTrustStore: BridgeTrustStore(initialRecords: [server.trustRecord]))
    }

    private func connectedModel(backupRoot: URL,
                                previewRoot: URL? = nil,
                                previewMemoryLimitBytes: UInt64? = nil,
                                server: MockBridgeServer,
                                port: UInt16,
                                transferChunkBytes: UInt64 = 8 * 1024 * 1024) async throws -> MacCleanerModel {
        let model = makeModel(server: server,
                              backupRootURL: backupRoot,
                              previewRootURL: previewRoot,
                              previewMemoryLimitBytes: previewMemoryLimitBytes,
                              transferChunkBytes: transferChunkBytes)
        model.host = "127.0.0.1"
        model.portText = String(port)
        await model.connectAll()
        for _ in 0..<100 {
            if model.scan != nil, model.selectedContainer != nil {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertNotNil(model.scan)
        return model
    }

    func testBackupDirectoryWritesManifestPayloadAndSymlinkMetadata() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        XCTAssertTrue(model.backups(for: caches).isEmpty)

        await model.backupDirectory(caches)

        XCTAssertNil(model.errorMessage)
        let backups = model.backups(for: caches)
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        let manifest = backup.manifest
        XCTAssertEqual(manifest.relativePath, "Library/Caches")
        XCTAssertEqual(manifest.sourcePath, caches.path)
        XCTAssertEqual(manifest.containerPath, model.selectedContainer?.path)
        XCTAssertEqual(manifest.rootPath, model.selectedContainer?.path)
        XCTAssertEqual(manifest.fileCount, 3)
        XCTAssertEqual(manifest.directoryCount, 1)
        XCTAssertEqual(manifest.protectedFileCount, 1)
        XCTAssertEqual(manifest.skippedSymlinks, 0)
        XCTAssertEqual(manifest.symlinks, [BackupSymlinkEntry(relativePath: "link", target: "a.txt")])
        XCTAssertEqual(manifest.directories, ["sub"])
        XCTAssertEqual(manifest.totalBytes, 14)
        XCTAssertEqual(model.latestBackup(for: caches)?.id, backup.id)

        let payload = backup.payloadURL
        XCTAssertEqual(try String(contentsOf: payload.appendingPathComponent("a.txt"), encoding: .utf8), "hello")
        XCTAssertEqual(try String(contentsOf: payload.appendingPathComponent("Chat.db"), encoding: .utf8), "secret")
        XCTAssertEqual(try String(contentsOf: payload.appendingPathComponent("sub/nested.txt"), encoding: .utf8), "abc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: payload.appendingPathComponent("sub").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: payload.appendingPathComponent("link").path))

        // Reloading from disk restores the same manifest list.
        let reloaded = MacCleanerModel(backupRootURL: backupRoot)
        XCTAssertEqual(reloaded.backups.map(\.id), [backup.id])

        model.disconnect()
    }

    func testRestoreBackupWritesAllFilesDirectoriesAndSymlinks() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        await model.backupDirectory(caches)
        let backup = try XCTUnwrap(model.latestBackup(for: caches))
        XCTAssertTrue(server.recordedWrites().isEmpty)

        await model.restoreBackup(backup)

        XCTAssertNil(model.errorMessage)
        let writes = server.recordedWrites()
        XCTAssertEqual(writes.count, 3)
        let aPath = caches.path + "/a.txt"
        let nestedPath = caches.path + "/sub/nested.txt"
        let databasePath = caches.path + "/Chat.db"
        XCTAssertEqual(writes[aPath], Data("hello".utf8))
        XCTAssertEqual(writes[nestedPath], Data("abc".utf8))
        XCTAssertEqual(writes[databasePath], Data("secret".utf8))
        XCTAssertEqual(server.recordedMkdirs(), [caches.path + "/sub"])
        XCTAssertEqual(server.recordedSymlinks(), [["path": caches.path + "/link", "target": "a.txt"]])
        XCTAssertTrue(model.lastResultText.contains(L10n.text("恢复完成")))
        XCTAssertTrue(model.lastResultText.contains(L10n.text("恢复完成：%@ 写回 %ld 个文件（%@）").components(separatedBy: "%").first ?? ""))
        XCTAssertTrue(model.lastResultText.contains("3"))
        XCTAssertTrue(model.lastResultText.contains(L10n.format("，创建/确认目录 %ld 个", 1)))
        XCTAssertTrue(model.lastResultText.contains(L10n.format("，恢复符号链接 %ld 个", 1)))

        model.disconnect()
    }

    func testBackupRestoreChunksLargeFile() async throws {
        let server = MockBridgeServer()
        server.largeFileBytes = 20
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-chunk-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port, transferChunkBytes: 4)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        await model.backupDirectory(caches)

        XCTAssertNil(model.errorMessage)
        let backup = try XCTUnwrap(model.latestBackup(for: caches))
        XCTAssertEqual(backup.manifest.fileCount, 4)
        XCTAssertEqual(backup.manifest.totalBytes, 34)
        let largeEntry = try XCTUnwrap(backup.manifest.files.first(where: { $0.relativePath == "large.bin" }))
        XCTAssertEqual(largeEntry.bytes, 20)
        let expected = Data((0..<20).map { UInt8($0 % 251) })
        XCTAssertEqual(try Data(contentsOf: backup.payloadURL.appendingPathComponent("large.bin")), expected)

        await model.restoreBackup(backup)

        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedWrites()[caches.path + "/large.bin"], expected)
        XCTAssertTrue(model.lastResultText.contains(L10n.text("恢复完成")))

        model.disconnect()
    }

    func testPreviewRemoteFileDownloadsChunksToTempAndCleansUp() async throws {
        let server = MockBridgeServer()
        server.largeFileBytes = 20
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-preview-backup-\(UUID().uuidString)", isDirectory: true)
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-preview-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: backupRoot)
            try? FileManager.default.removeItem(at: previewRoot)
        }

        let model = try await connectedModel(backupRoot: backupRoot,
                                             previewRoot: previewRoot,
                                             server: server,
                                             port: port,
                                             transferChunkBytes: 4)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))

        await model.previewRemoteFile(path: caches.path + "/large.bin", expectedBytes: 20)
        XCTAssertNil(model.errorMessage)
        let firstURL = try XCTUnwrap(model.previewURL)
        XCTAssertEqual(firstURL.lastPathComponent, "large.bin")
        XCTAssertTrue(firstURL.standardizedFileURL.path.hasPrefix(previewRoot.standardizedFileURL.path))
        let expected = Data((0..<20).map { UInt8($0 % 251) })
        XCTAssertEqual(try Data(contentsOf: firstURL), expected)

        // Unknown size falls back to the size reported by the first chunk.
        await model.previewRemoteFile(path: caches.path + "/large.bin", expectedBytes: 0)
        XCTAssertNil(model.errorMessage)
        let secondURL = try XCTUnwrap(model.previewURL)
        XCTAssertEqual(try Data(contentsOf: secondURL), expected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))

        model.disconnect()
        XCTAssertNil(model.previewURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondURL.path))
    }

    func testRestoreBackupRejectsPayloadSizeMismatch() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-corrupt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        await model.backupDirectory(caches)
        let backup = try XCTUnwrap(model.latestBackup(for: caches))
        let payloadFile = backup.payloadURL.appendingPathComponent("a.txt")
        var corrupted = try Data(contentsOf: payloadFile)
        corrupted.append(0x21)
        try corrupted.write(to: payloadFile)

        await model.restoreBackup(backup)

        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.errorMessage?.contains(L10n.text("备份数据校验失败：%@").replacingOccurrences(of: "%@", with: "")) ?? false)
        XCTAssertNil(server.recordedWrites()[caches.path + "/a.txt"])

        model.disconnect()
    }

    func testQuickDeleteSupportsNestedDirectoriesFilesAndSymlinks() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-delete-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let root = try XCTUnwrap(model.scan?.root)
        let library = try XCTUnwrap(model.scan?.directories.first(where: { $0.relativePath == "Library" }))
        XCTAssertFalse(library.cleanable)

        // Fixed top-level sandbox directory itself is rejected.
        await model.quickDeleteDirectory(library)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(server.recordedDeletes().isEmpty)

        // Any non-fixed nested directory can be deleted even when its name is not whitelisted.
        model.errorMessage = nil
        let preferences = DirectoryNode(path: root + "/Library/Preferences",
                                        relativePath: "Library/Preferences",
                                        name: "Preferences",
                                        depth: 2,
                                        bytes: 20,
                                        fileCount: 1,
                                        dirCount: 1,
                                        protectedFiles: 0,
                                        cleanable: false,
                                        reason: "",
                                        unreadable: false,
                                        truncated: false)
        await model.quickDeleteDirectory(preferences)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes(), [[preferences.path]])
        XCTAssertTrue(model.lastResultText.contains(L10n.format("快速删除 %@：%@", "Library/Preferences", "")))
        XCTAssertEqual(model.statusText, L10n.text("快速删除完成"))

        // Files and symlink entries are deleted through the same delete command.
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        await model.loadTreeEntriesIfNeeded(path: caches.path)
        let entries = try XCTUnwrap(model.treeEntriesByDirectory[caches.path])
        let regular = try XCTUnwrap(entries.first(where: { $0.name == "a.txt" }))
        await model.quickDeleteFile(regular)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes().last, [regular.path])
        XCTAssertTrue(model.lastResultText.contains(L10n.format("快速删除 %@：%@", "a.txt", "")))
        XCTAssertEqual(model.statusText, L10n.text("快速删除完成"))

        await model.loadTreeEntriesIfNeeded(path: caches.path)
        let reloaded = try XCTUnwrap(model.treeEntriesByDirectory[caches.path])
        let symlink = try XCTUnwrap(reloaded.first(where: { $0.name == "link" }))
        XCTAssertTrue(symlink.isSymlink)
        await model.quickDeleteFile(symlink)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes().last, [symlink.path])
        XCTAssertEqual(server.recordedDeletes().count, 3)

        // Files outside the selected container are rejected before sending a request.
        model.errorMessage = nil
        let outside = RemoteEntry(name: "evil", path: "/tmp/evil", isDirectory: false, isSymlink: false,
                                  isRegular: true, bytes: 1, protected: false, cleanable: false,
                                  linkTarget: "", createdAt: nil, modifiedAt: nil)
        await model.quickDeleteFile(outside)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes().count, 3)

        model.disconnect()
    }
    func testPreviewKindClassification() {
        for path in ["/a/photo.png", "/a/photo.JPG", "/a/anim.gif", "/a/icon.svg", "/a/pic.webp", "/a/pic.heic"] {
            XCTAssertEqual(MacCleanerModel.previewKind(forPath: path), .image, path)
        }
        for path in ["/a/note.txt", "/a/data.json", "/a/app.log", "/a/readme.md", "/a/code.swift", "/a/config.plist"] {
            XCTAssertEqual(MacCleanerModel.previewKind(forPath: path), .text, path)
        }
        for path in ["/a/index.html", "/a/page.HTM", "/a/doc.xhtml"] {
            XCTAssertEqual(MacCleanerModel.previewKind(forPath: path), .html, path)
        }
        for path in ["/a/clip.mp4", "/a/clip.MOV", "/a/video.m4v", "/a/clip.mkv"] {
            XCTAssertEqual(MacCleanerModel.previewKind(forPath: path), .video, path)
        }
        for path in ["/a/report.pdf", "/a/archive.zip", "/a/Chat.db", "/a/blob.bin", "/a/noext"] {
            XCTAssertEqual(MacCleanerModel.previewKind(forPath: path), .quickLook, path)
        }
    }

    func testInAppPreviewUsesMemoryForSmallFilesTempForVideoAndArrowNavigation() async throws {
        let server = MockBridgeServer()
        let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        server.extraFiles = [
            ("note.txt", 10), ("page.html", 20), ("pic.png", pngData.count),
            ("movie.mp4", 3), ("archive.zip", 4),
        ]
        server.payloads = [
            "note.txt": Data("hello text".utf8),
            "page.html": Data("<html><body><h1>Hi</h1></body></html>".utf8),
            "pic.png": pngData,
            "movie.mp4": Data([0, 1, 2]),
            "archive.zip": Data([3, 4, 5, 6]),
        ]
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-inapp-backup-\(UUID().uuidString)", isDirectory: true)
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-inapp-preview-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: backupRoot)
            try? FileManager.default.removeItem(at: previewRoot)
        }
        let model = try await connectedModel(backupRoot: backupRoot,
                                             previewRoot: previewRoot,
                                             server: server,
                                             port: port,
                                             transferChunkBytes: 8)
        let root = try XCTUnwrap(model.scan?.root)
        let caches = root + "/Library/Caches"
        await model.listRemote(path: caches)
        let entries = model.entries
        let note = try XCTUnwrap(entries.first(where: { $0.name == "note.txt" }))
        let page = try XCTUnwrap(entries.first(where: { $0.name == "page.html" }))
        let pic = try XCTUnwrap(entries.first(where: { $0.name == "pic.png" }))
        let movie = try XCTUnwrap(entries.first(where: { $0.name == "movie.mp4" }))
        let archive = try XCTUnwrap(entries.first(where: { $0.name == "archive.zip" }))

        let sequence = [note, page, pic, movie, archive]
        await model.previewEntry(note, siblings: sequence)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.previewItem?.kind, .text)
        XCTAssertNil(model.previewItem?.temporaryURL)
        if case .text(let text) = model.previewItem?.content {
            XCTAssertEqual(text, "hello text")
        } else {
            XCTFail("expected text preview")
        }
        XCTAssertEqual(model.previewIndex, 0)
        XCTAssertEqual(model.previewCount, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previewRoot.path))

        await model.previewNext()
        XCTAssertEqual(model.previewItem?.kind, .html)
        XCTAssertNil(model.previewItem?.temporaryURL)
        if case .htmlString(let html) = model.previewItem?.content {
            XCTAssertTrue(html.contains("<h1>Hi</h1>"))
        } else {
            XCTFail("expected in-app html preview")
        }
        XCTAssertNil(model.previewURL)

        await model.previewNext()
        XCTAssertEqual(model.previewItem?.kind, .image)
        XCTAssertNil(model.previewItem?.temporaryURL)
        if case .image(let image) = model.previewItem?.content {
            XCTAssertGreaterThan(image.size.width, 0)
        } else {
            XCTFail("expected image preview")
        }
        XCTAssertNil(model.previewURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previewRoot.path))

        await model.previewNext()
        XCTAssertEqual(model.previewItem?.kind, .video)
        let movieURL = try XCTUnwrap(model.previewItem?.temporaryURL)
        XCTAssertTrue(movieURL.standardizedFileURL.path.hasPrefix(previewRoot.standardizedFileURL.path))
        XCTAssertEqual(try Data(contentsOf: movieURL), Data([0, 1, 2]))
        XCTAssertNil(model.previewURL)

        await model.previewNext()
        XCTAssertNil(model.previewItem)
        let quickLookURL = try XCTUnwrap(model.previewURL)
        XCTAssertEqual(quickLookURL.lastPathComponent, "archive.zip")
        XCTAssertEqual(try Data(contentsOf: quickLookURL), Data([3, 4, 5, 6]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: movieURL.path))

        await model.previewPrevious()
        XCTAssertNil(model.previewURL)
        XCTAssertEqual(model.previewItem?.kind, .video)
        let secondMovieURL = try XCTUnwrap(model.previewItem?.temporaryURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondMovieURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: quickLookURL.path))

        await model.previewPrevious()
        await model.previewPrevious()
        await model.previewPrevious()
        XCTAssertEqual(model.previewIndex, 0)
        XCTAssertEqual(model.previewItem?.kind, .text)
        XCTAssertFalse(model.canPreviewPrevious)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondMovieURL.path))

        model.cleanupPreviewCache()
        XCTAssertNil(model.previewItem)
        XCTAssertNil(model.previewURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: previewRoot.path))
        model.disconnect()
    }

    func testPreviewSelectedMultipleFilesAndLargeFileSpillsToTemp() async throws {
        let server = MockBridgeServer()
        let largeText = Data(repeating: 0x41, count: 40)
        server.extraFiles = [
            ("small.txt", 3), ("big.txt", largeText.count), ("bad.png", 4),
        ]
        server.payloads = [
            "big.txt": largeText,
            "small.txt": Data("abc".utf8),
            "bad.png": Data([1, 2, 3, 4]),
        ]
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-spill-backup-\(UUID().uuidString)", isDirectory: true)
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-spill-preview-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: backupRoot)
            try? FileManager.default.removeItem(at: previewRoot)
        }
        let model = try await connectedModel(backupRoot: backupRoot,
                                             previewRoot: previewRoot,
                                             previewMemoryLimitBytes: 8,
                                             server: server,
                                             port: port,
                                             transferChunkBytes: 4)
        let root = try XCTUnwrap(model.scan?.root)
        let caches = root + "/Library/Caches"
        await model.listRemote(path: caches)
        let entries = model.entries
        let big = try XCTUnwrap(entries.first(where: { $0.name == "big.txt" }))
        let small = try XCTUnwrap(entries.first(where: { $0.name == "small.txt" }))
        let bad = try XCTUnwrap(entries.first(where: { $0.name == "bad.png" }))

        // Multi-selection previews the selected files as one navigation sequence.
        model.selectedEntryIDs = [small.id, big.id]
        await model.previewSelectedRemoteEntry()
        XCTAssertEqual(model.previewItem?.kind, .text)
        XCTAssertEqual(model.previewCount, 2)
        if case .text(let text) = model.previewItem?.content {
            XCTAssertEqual(text, "abc")
        } else {
            XCTFail("expected selected small text")
        }
        XCTAssertNil(model.previewItem?.temporaryURL)

        await model.previewNext()
        let tempURL = try XCTUnwrap(model.previewItem?.temporaryURL)
        XCTAssertTrue(tempURL.standardizedFileURL.path.hasPrefix(previewRoot.standardizedFileURL.path))
        XCTAssertEqual(try Data(contentsOf: tempURL), largeText)
        if case .text(let text) = model.previewItem?.content {
            XCTAssertEqual(text, String(repeating: "A", count: 40))
        } else {
            XCTFail("expected large text")
        }

        // Unknown size still spills once the first chunk reports more than the memory limit.
        await model.previewRemoteFile(path: big.path, expectedBytes: 0)
        let unknownURL = try XCTUnwrap(model.previewItem?.temporaryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path))
        XCTAssertEqual(try Data(contentsOf: unknownURL), largeText)

        // Invalid image data falls back to Quick Look with a temporary file.
        await model.previewEntry(bad, siblings: entries)
        XCTAssertNil(model.previewItem)
        let badURL = try XCTUnwrap(model.previewURL)
        XCTAssertEqual(try Data(contentsOf: badURL), Data([1, 2, 3, 4]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unknownURL.path))

        model.setQuickLookPreviewURL(nil)
        XCTAssertNil(model.previewURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: badURL.path))
        model.disconnect()
    }

    func testBatchDownloadFilesToDirectoryKeepsExistingFilesAndRenamesCollisions() async throws {
        let server = MockBridgeServer()
        server.extraFiles = [("note.txt", 4)]
        server.payloads = ["note.txt": Data("note".utf8)]
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-batch-backup-\(UUID().uuidString)", isDirectory: true)
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-batch-dest-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: backupRoot)
            try? FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: destination.appendingPathComponent("a.txt"))

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let root = try XCTUnwrap(model.scan?.root)
        await model.listRemote(path: root + "/Library/Caches")
        let selected = model.entries.filter { $0.name == "a.txt" || $0.name == "note.txt" }
        XCTAssertEqual(selected.count, 2)

        await model.downloadRemoteFiles(selected, to: destination)

        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("a.txt"), encoding: .utf8), "existing")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("a (2).txt"), encoding: .utf8), "hello")
        XCTAssertEqual(try String(contentsOf: destination.appendingPathComponent("note.txt"), encoding: .utf8), "note")
        XCTAssertTrue(model.lastResultText.contains(L10n.format("批量读取完成：已保存 %ld 个文件到 %@", 2, "")))
        model.disconnect()
    }

    func testDeletionStatsAccumulatePerAppAndDeviceAndPersist() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-stats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }
        let statsURL = backupRoot.appendingPathComponent(".deletion-stats.json")

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        XCTAssertEqual(model.totalDeviceDeletionStats, DeletionStats())
        XCTAssertEqual(model.selectedContainerDeletionStats, DeletionStats())

        let container = try XCTUnwrap(model.selectedContainer)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        await model.quickDeleteDirectory(caches)
        XCTAssertEqual(model.deletionStats(for: container).bytes, 1024)
        XCTAssertEqual(model.deletionStats(for: container).operations, 1)
        XCTAssertEqual(model.totalDeviceDeletionStats.bytes, 1024)
        XCTAssertTrue(model.logs.contains("bytes=1024 files=1 dirs=1 ops=1"))

        await model.loadTreeEntriesIfNeeded(path: caches.path)
        let entries = try XCTUnwrap(model.treeEntriesByDirectory[caches.path])
        let file = try XCTUnwrap(entries.first(where: { $0.name == "a.txt" }))
        await model.quickDeleteFile(file)
        XCTAssertEqual(model.deletionStats(for: container).bytes, 2048)
        XCTAssertEqual(model.deletionStats(for: container).files, 2)
        XCTAssertEqual(model.deletionStats(for: container).operations, 2)
        XCTAssertEqual(model.totalDeviceDeletionStats.bytes, 2048)

        model.toggleSelectAllCandidates()
        await model.cleanSelected()
        XCTAssertEqual(model.deletionStats(for: container).bytes, 3072)
        XCTAssertEqual(model.deletionStats(for: container).operations, 3)
        XCTAssertEqual(model.totalDeviceDeletionStats.bytes, 3072)

        model.disconnect()
        let reloaded = MacCleanerModel(backupRootURL: backupRoot, deletionStatsURL: statsURL)
        XCTAssertEqual(reloaded.totalDeviceDeletionStats, model.totalDeviceDeletionStats)
        XCTAssertEqual(reloaded.deletionStatsByContainer[container.path]?.bytes, 3072)
    }

    func testShiftRangeSelectionCoversInclusiveOrderedRange() {
        let ordered = ["a", "b", "c", "d"]
        XCTAssertEqual(TreeSelectionRange.paths(anchor: "b", target: "d", orderedPaths: ordered), Set(["b", "c", "d"]))
        XCTAssertEqual(TreeSelectionRange.paths(anchor: "d", target: "a", orderedPaths: ordered), Set(ordered))
        XCTAssertEqual(TreeSelectionRange.paths(anchor: "c", target: "c", orderedPaths: ordered), nil)
        XCTAssertNil(TreeSelectionRange.paths(anchor: "a", target: "missing", orderedPaths: ordered))
        XCTAssertNil(TreeSelectionRange.paths(anchor: "missing", target: "b", orderedPaths: ordered))
    }

    func testBatchDeleteTreeSelectionSupportsDirectoriesAndFiles() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-treefiles-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let root = try XCTUnwrap(model.scan?.root)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        let library = try XCTUnwrap(model.scan?.directories.first(where: { $0.relativePath == "Library" }))
        let second = DirectoryNode(path: root + "/Library/Logs", relativePath: "Library/Logs",
                                   name: "Logs", depth: 2, bytes: 12, fileCount: 1, dirCount: 1,
                                   protectedFiles: 0, cleanable: true, reason: "allowed",
                                   unreadable: false, truncated: false)
        await model.loadTreeEntriesIfNeeded(path: caches.path)
        let entries = try XCTUnwrap(model.treeEntriesByDirectory[caches.path])
        let regular = try XCTUnwrap(entries.first(where: { $0.name == "a.txt" }))
        let symlink = try XCTUnwrap(entries.first(where: { $0.name == "link" }))

        await model.deleteTreeSelection(directories: [second], files: [regular, symlink])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes(), [[second.path, regular.path, symlink.path]])
        XCTAssertTrue(model.lastResultText.contains(L10n.format("批量删除 %@：%@", L10n.format("%ld 个目录和 %ld 个文件", 1, 2), "")))
        XCTAssertEqual(model.statusText, L10n.text("批量删除完成"))

        model.errorMessage = nil
        let deleteCount = server.recordedDeletes().count
        await model.deleteTreeSelection(directories: [library], files: [regular])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes().count, deleteCount)

        model.errorMessage = nil
        let outside = RemoteEntry(name: "evil", path: "/tmp/evil", isDirectory: false, isSymlink: false,
                                  isRegular: true, bytes: 1, protected: false, cleanable: false,
                                  linkTarget: "", createdAt: nil, modifiedAt: nil)
        await model.deleteTreeSelection(directories: [], files: [outside])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes().count, deleteCount)
        model.disconnect()
    }

    func testBatchBackupAndDeleteTreeDirectories() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-treebatch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let root = try XCTUnwrap(model.scan?.root)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        let library = try XCTUnwrap(model.scan?.directories.first(where: { $0.relativePath == "Library" }))
        let second = DirectoryNode(path: root + "/Library/Logs", relativePath: "Library/Logs",
                                   name: "Logs", depth: 2, bytes: 12, fileCount: 1, dirCount: 1,
                                   protectedFiles: 0, cleanable: true, reason: "allowed",
                                   unreadable: false, truncated: false)

        await model.backupDirectories([caches, second])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.backupsForSelectedContainer.count, 2)
        XCTAssertTrue(model.lastResultText.contains(L10n.format("批量备份完成：成功 %ld 个，失败 %ld 个", 2, 0)))
        XCTAssertEqual(model.statusText, L10n.text("批量备份完成"))

        await model.deleteTreeDirectories([library, caches])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(server.recordedDeletes().isEmpty)

        model.errorMessage = nil
        await model.deleteTreeDirectories([caches, second])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes(), [[caches.path, second.path]])
        XCTAssertTrue(model.lastResultText.contains(L10n.format("批量删除 %@：%@", L10n.format("%ld 个目录", 2), "")))
        XCTAssertEqual(model.statusText, L10n.text("批量删除完成"))
        model.disconnect()
    }

    func testDeleteStatsStayWithOriginalContainerWhenSelectionChangesMidDelete() async throws {
        let server = MockBridgeServer()
        server.additionalAppContainerUUIDs = ["uuid-app2"]
        server.deleteDelayNanoseconds = 300_000_000
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-stats-race-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let first = try XCTUnwrap(model.selectedContainer)
        let second = try XCTUnwrap(model.containers.first(where: { $0.uuid == "uuid-app2" }))
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        model.selectedCandidates = [caches.path]

        let deleteTask = Task { await model.cleanSelected() }
        for _ in 0..<100 {
            if !server.recordedDeletes().isEmpty { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(server.recordedDeletes().isEmpty)
        model.selectedContainerID = second.id
        await deleteTask.value

        XCTAssertEqual(model.deletionStats(for: first).bytes, 1024)
        XCTAssertEqual(model.deletionStats(for: first).operations, 1)
        XCTAssertEqual(model.deletionStats(for: second), DeletionStats())
        model.disconnect()
    }

    func testCleanSelectedFailureReportsErrorInsteadOfSuccess() async throws {
        let server = MockBridgeServer()
        server.deleteFailureReason = "lstat failed errno=2"
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-clean-fail-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let scansBeforeDelete = server.recordedScans().count
        model.toggleSelectAllCandidates()
        await model.cleanSelected()

        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.errorMessage?.contains(L10n.text("无法读取路径信息")) ?? false)
        XCTAssertEqual(model.statusText, L10n.text("清理未完成"))
        XCTAssertTrue(model.lastResultText.contains("lstat failed errno=2"))
        XCTAssertEqual(model.totalDeviceDeletionStats, DeletionStats())
        XCTAssertEqual(server.recordedScans().count, scansBeforeDelete)
        model.disconnect()
    }

    func testBatchDeleteFiltersOverlappingParentAndChildSelection() async throws {
        let server = MockBridgeServer()
        let port = try await server.start()
        defer { server.stop() }
        let backupRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sodaclean-overlap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: backupRoot) }

        let model = try await connectedModel(backupRoot: backupRoot, server: server, port: port)
        let caches = try XCTUnwrap(model.scan?.candidates.first(where: { $0.relativePath == "Library/Caches" }))
        let sub = DirectoryNode(path: caches.path + "/sub",
                                relativePath: "Library/Caches/sub",
                                name: "sub",
                                depth: 3,
                                bytes: 3,
                                fileCount: 1,
                                dirCount: 1,
                                protectedFiles: 0,
                                cleanable: false,
                                reason: "",
                                unreadable: false,
                                truncated: false)
        await model.loadTreeEntriesIfNeeded(path: caches.path)
        let entries = try XCTUnwrap(model.treeEntriesByDirectory[caches.path])
        let file = try XCTUnwrap(entries.first(where: { $0.name == "a.txt" }))

        await model.deleteTreeSelection(directories: [caches, sub], files: [file])

        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(server.recordedDeletes(), [[caches.path]])
        XCTAssertEqual(model.statusText, L10n.text("批量删除完成"))
        XCTAssertEqual(model.deletionStats(for: try XCTUnwrap(model.selectedContainer)).operations, 1)
        model.disconnect()
    }

}

private final class MacAppNameURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
