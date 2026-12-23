//
//  BridgeAuth.swift
//  SodaClean
//
//  Created by zt on 2026/12/22.
//

import CryptoKit
import Foundation
import Security

/// Command capabilities used by the remote bridge. Every command must be
/// listed explicitly; unknown commands are rejected by default.
enum BridgeCommandCapability: Equatable {
    case view
    case modify
}

enum BridgeCommandPolicy {
    static func capability(for command: String, params: [String: Any]) -> BridgeCommandCapability? {
        switch command {
        case "ping", "status", "identity", "connect", "discover", "scan", "size", "list", "read", "permissions":
            return .view
        case "write", "mkdir", "symlink", "delete":
            return .modify
        case "rulesources":
            let action = BridgeProtocol.string(params, "action")
            return action == "set" ? .modify : .view
        default:
            return nil
        }
    }
}

struct BridgePeerRecord: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var publicKey: Data
    var canModify: Bool
    var pairedAt: Date
}

struct BridgeActiveClient: Identifiable, Equatable {
    let id: UUID
    let clientId: String
    let name: String
    let address: String
    let connectedAt: Date
    var modifyApproved: Bool
}

enum BridgeKeychain {
    static func read(service: String, account: String) -> Data? {
        readResult(service: service, account: account).data
    }

    static func readResult(service: String, account: String) -> (data: Data?, status: OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return (data, status)
        }
        #if targetEnvironment(simulator)
        if let url = simulatorFallbackURL(service: service, account: account),
           let data = try? Data(contentsOf: url) {
            return (data, errSecSuccess)
        }
        if status != errSecSuccess {
            return (nil, status == errSecItemNotFound ? status : errSecItemNotFound)
        }
        #endif
        return (nil, status)
    }

    @discardableResult
    static func write(_ data: Data, service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        var addQuery = query
        addQuery.merge(attributes) { _, new in new }
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if update == errSecSuccess { return true }
            #if targetEnvironment(simulator)
            return writeSimulatorFallback(data, service: service, account: account)
            #else
            return false
            #endif
        }
        if status == errSecSuccess { return true }
        #if targetEnvironment(simulator)
        return writeSimulatorFallback(data, service: service, account: account)
        #else
        return false
        #endif
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        #if targetEnvironment(simulator)
        if let url = simulatorFallbackURL(service: service, account: account) {
            try? FileManager.default.removeItem(at: url)
        }
        #endif
    }

    #if targetEnvironment(simulator)
    /// Unsigned simulator builds have no keychain access group entitlement.
    /// Keep the simulator usable without weakening real-device storage.
    private static func simulatorFallbackURL(service: String, account: String) -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = base.appendingPathComponent("SodaCleanBridgeSimulator", isDirectory: true)
        let name = (service + "-" + account)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name)
    }

    private static func writeSimulatorFallback(_ data: Data, service: String, account: String) -> Bool {
        guard let url = simulatorFallbackURL(service: service, account: account) else { return false }
        return (try? data.write(to: url, options: .atomic)) != nil
    }
    #endif
}

struct BridgeIdentity {
    let deviceId: String
    let privateKeyData: Data
    let publicKeyData: Data
    let name: String

    init(deviceId: String, privateKeyData: Data, name: String) {
        self.deviceId = deviceId
        self.privateKeyData = privateKeyData
        self.name = name
        let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)
        self.publicKeyData = key?.publicKey.rawRepresentation ?? Data()
    }

    static func generate(name: String) -> BridgeIdentity {
        let key = Curve25519.KeyAgreement.PrivateKey()
        return BridgeIdentity(deviceId: UUID().uuidString,
                              privateKeyData: key.rawRepresentation,
                              name: name)
    }

    func privateKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyData)
    }
}

private struct BridgeIdentityRecord: Codable {
    let deviceId: String
    let privateKey: Data
}

final class BridgeIdentityStore {
    private let service: String
    private let account = "bridge-identity"

    init(service: String = Bundle.main.bundleIdentifier ?? "com.zt.sodaclean") {
        self.service = service
    }

    func loadOrCreate(name: String) -> BridgeIdentity? {
        let result = BridgeKeychain.readResult(service: service, account: account)
        if let data = result.data,
           let record = try? JSONDecoder().decode(BridgeIdentityRecord.self, from: data),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: record.privateKey) {
            return BridgeIdentity(deviceId: record.deviceId,
                                  privateKeyData: key.rawRepresentation,
                                  name: name)
        }
        guard result.status == errSecItemNotFound else { return nil }
        let identity = BridgeIdentity.generate(name: name)
        let record = BridgeIdentityRecord(deviceId: identity.deviceId, privateKey: identity.privateKeyData)
        guard let data = try? JSONEncoder().encode(record),
              BridgeKeychain.write(data, service: service, account: account) else {
            return nil
        }
        return identity
    }

    func reset() {
        BridgeKeychain.delete(service: service, account: account)
    }
}

final class BridgeTrustStore {
    private let service: String?
    private let account = "trusted-bridge-peers"
    private let lock = NSLock()
    private var records: [String: BridgePeerRecord] = [:]

    init(service: String = Bundle.main.bundleIdentifier ?? "com.zt.sodaclean",
         initialRecords: [BridgePeerRecord]? = nil) {
        self.service = initialRecords == nil ? service : nil
        if let initialRecords {
            for record in initialRecords {
                records[record.id] = record
            }
        } else if let data = BridgeKeychain.read(service: service, account: account),
                  let decoded = try? JSONDecoder().decode([BridgePeerRecord].self, from: data) {
            for record in decoded {
                records[record.id] = record
            }
        }
    }

    func all() -> [BridgePeerRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.sorted { $0.pairedAt > $1.pairedAt }
    }

    func record(id: String) -> BridgePeerRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[id]
    }

    @discardableResult
    func upsert(_ record: BridgePeerRecord) -> Bool {
        lock.lock()
        records[record.id] = record
        let result = persistLocked()
        lock.unlock()
        return result
    }

    func remove(id: String) {
        lock.lock()
        records.removeValue(forKey: id)
        _ = persistLocked()
        lock.unlock()
    }

    func setCanModify(_ allowed: Bool, id: String) {
        lock.lock()
        if var record = records[id] {
            record.canModify = allowed
            records[id] = record
            _ = persistLocked()
        }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        records.removeAll()
        _ = persistLocked()
        lock.unlock()
    }

    private func persistLocked() -> Bool {
        guard let service else { return true }
        guard let data = try? JSONEncoder().encode(Array(records.values)) else { return false }
        return BridgeKeychain.write(data, service: service, account: account)
    }
}

enum BridgeFrameError: Error {
    case invalidFrame
    case frameTooLarge
}

enum BridgeFrameCodec {
    static let handshakeMaxBytes = 64 * 1024
    static let secureMaxBytes = BridgeProtocol.maxFrameBytes

    static func encode(_ payload: Data) -> Data {
        var data = Data()
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func takeFrame(from buffer: inout Data, maxBytes: Int) throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0 else { throw BridgeFrameError.invalidFrame }
        guard length <= UInt32(maxBytes) else { throw BridgeFrameError.frameTooLarge }
        let total = 4 + Int(length)
        guard buffer.count >= total else { return nil }
        let frame = buffer.subdata(in: 4..<total)
        buffer.removeSubrange(0..<total)
        return frame
    }
}

final class BridgeSecureChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private let sendDirection: UInt8
    private let receiveDirection: UInt8
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    init(clientToServerKey: SymmetricKey,
         serverToClientKey: SymmetricKey,
         isClient: Bool) {
        self.sendKey = isClient ? clientToServerKey : serverToClientKey
        self.receiveKey = isClient ? serverToClientKey : clientToServerKey
        self.sendDirection = isClient ? 1 : 2
        self.receiveDirection = isClient ? 2 : 1
    }

    func seal(_ plaintext: Data) throws -> Data {
        let nonce = try ChaChaPoly.Nonce(data: nonceData(counter: sendCounter))
        let sealed = try ChaChaPoly.seal(plaintext,
                                         using: sendKey,
                                         nonce: nonce,
                                         authenticating: aad(direction: sendDirection, counter: sendCounter))
        sendCounter += 1
        var data = Data(sealed.ciphertext)
        data.append(sealed.tag)
        return data
    }

    func open(_ payload: Data) throws -> Data {
        guard payload.count > 16 else { throw BridgeFrameError.invalidFrame }
        let ciphertext = payload.prefix(payload.count - 16)
        let tag = payload.suffix(16)
        let nonce = try ChaChaPoly.Nonce(data: nonceData(counter: receiveCounter))
        let box = try ChaChaPoly.SealedBox(nonce: nonce,
                                           ciphertext: ciphertext,
                                           tag: tag)
        let plaintext = try ChaChaPoly.open(box,
                                            using: receiveKey,
                                            authenticating: aad(direction: receiveDirection,
                                                                counter: receiveCounter))
        receiveCounter += 1
        return plaintext
    }

    private func nonceData(counter: UInt64) -> Data {
        var data = Data([0, 0, 0, 0])
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        return data
    }

    private func aad(direction: UInt8, counter: UInt64) -> Data {
        var data = Data("SodaClean-Bridge-v2/Frame".utf8)
        data.append(direction)
        var be = counter.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        return data
    }
}
