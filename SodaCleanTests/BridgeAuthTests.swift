//
//  BridgeAuthTests.swift
//  SodaCleanTests
//
//  Created by zt on 2026/12/22.
//

import CryptoKit
import XCTest

final class BridgeAuthTests: XCTestCase {
    func testHandshakeDerivesMatchingKeys() throws {
        let handshake = try makeHandshake()
        XCTAssertEqual(data(handshake.client.clientToServerKey),
                       data(handshake.server.clientToServerKey))
        XCTAssertEqual(data(handshake.client.serverToClientKey),
                       data(handshake.server.serverToClientKey))
        XCTAssertEqual(handshake.client.transcriptHash, handshake.server.transcriptHash)
    }

    func testDifferentServerKeyChangesSessionKeys() throws {
        let handshake = try makeHandshake()
        let impostor = BridgeIdentity.generate(name: "Impostor")
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let fakeHello = BridgeHandshake.makeServerHello(identity: impostor,
                                                        ephemeralKey: ephemeral,
                                                        nonce: BridgeHandshake.freshNonce())
        let fakeResult = try BridgeHandshake.deriveClientSession(clientHello: handshake.clientHello,
                                                                 serverHello: fakeHello,
                                                                 clientStaticKey: handshake.clientStaticKey,
                                                                 clientEphemeralKey: handshake.clientEphemeralKey)
        XCTAssertNotEqual(data(handshake.client.serverToClientKey),
                          data(fakeResult.serverToClientKey))
    }

    func testSecureChannelEncryptsAndRejectsTampering() throws {
        let handshake = try makeHandshake()
        let client = BridgeSecureChannel(clientToServerKey: handshake.client.clientToServerKey,
                                         serverToClientKey: handshake.client.serverToClientKey,
                                         isClient: true)
        let server = BridgeSecureChannel(clientToServerKey: handshake.server.clientToServerKey,
                                         serverToClientKey: handshake.server.serverToClientKey,
                                         isClient: false)
        let message = Data("hello bridge".utf8)
        let sealed = try client.seal(message)
        XCTAssertEqual(try server.open(sealed), message)

        var tampered = sealed
        tampered[tampered.startIndex] ^= 0xFF
        XCTAssertThrowsError(try server.open(tampered))
    }

    func testSecureChannelRejectsReplay() throws {
        let handshake = try makeHandshake()
        let client = BridgeSecureChannel(clientToServerKey: handshake.client.clientToServerKey,
                                         serverToClientKey: handshake.client.serverToClientKey,
                                         isClient: true)
        let server = BridgeSecureChannel(clientToServerKey: handshake.server.clientToServerKey,
                                         serverToClientKey: handshake.server.serverToClientKey,
                                         isClient: false)
        let frame = try client.seal(Data("one".utf8))
        XCTAssertNoThrow(try server.open(frame))
        XCTAssertThrowsError(try server.open(frame))
    }

    func testFrameCodecHandlesPartialAndMultipleFrames() throws {
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        var buffer = BridgeFrameCodec.encode(first) + BridgeFrameCodec.encode(second)

        XCTAssertEqual(try BridgeFrameCodec.takeFrame(from: &buffer, maxBytes: 1024), first)
        XCTAssertEqual(try BridgeFrameCodec.takeFrame(from: &buffer, maxBytes: 1024), second)
        XCTAssertNil(try BridgeFrameCodec.takeFrame(from: &buffer, maxBytes: 1024))

        var partial = BridgeFrameCodec.encode(first)
        partial.removeLast()
        XCTAssertNil(try BridgeFrameCodec.takeFrame(from: &partial, maxBytes: 1024))

        var oversized = Data([0, 0, 0, 10]) + Data(repeating: 1, count: 10)
        XCTAssertThrowsError(try BridgeFrameCodec.takeFrame(from: &oversized, maxBytes: 4))
    }

    func testCommandPolicyRequiresModifyForWriteAndDelete() {
        XCTAssertEqual(BridgeCommandPolicy.capability(for: "read", params: [:]), .view)
        XCTAssertEqual(BridgeCommandPolicy.capability(for: "delete", params: [:]), .modify)
        XCTAssertEqual(BridgeCommandPolicy.capability(for: "write", params: [:]), .modify)
        XCTAssertEqual(BridgeCommandPolicy.capability(for: "rulesources",
                                                      params: ["action": "get"]), .view)
        XCTAssertEqual(BridgeCommandPolicy.capability(for: "rulesources",
                                                      params: ["action": "set"]), .modify)
        XCTAssertNil(BridgeCommandPolicy.capability(for: "unknown", params: [:]))
    }

    func testTrustStoreUpsertAndRevoke() {
        let store = BridgeTrustStore(initialRecords: [])
        let record = BridgePeerRecord(id: "client-1",
                                      name: "Mac",
                                      publicKey: Data(repeating: 7, count: 32),
                                      canModify: false,
                                      pairedAt: Date())
        XCTAssertTrue(store.upsert(record))
        XCTAssertEqual(store.record(id: "client-1")?.name, "Mac")
        store.setCanModify(true, id: "client-1")
        XCTAssertEqual(store.record(id: "client-1")?.canModify, true)
        store.remove(id: "client-1")
        XCTAssertNil(store.record(id: "client-1"))
        XCTAssertTrue(store.all().isEmpty)
    }

    private struct HandshakeFixture {
        let clientHello: BridgeHello
        let serverHello: BridgeHello
        let clientStaticKey: Curve25519.KeyAgreement.PrivateKey
        let clientEphemeralKey: Curve25519.KeyAgreement.PrivateKey
        let client: BridgeHandshakeResult
        let server: BridgeHandshakeResult
    }

    private func makeHandshake() throws -> HandshakeFixture {
        let clientIdentity = BridgeIdentity.generate(name: "Test Mac")
        let serverIdentity = BridgeIdentity.generate(name: "Test iPhone")
        let clientStatic = try clientIdentity.privateKey()
        let serverStatic = try serverIdentity.privateKey()
        let clientEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let serverEphemeral = Curve25519.KeyAgreement.PrivateKey()
        let clientHello = BridgeHandshake.makeClientHello(identity: clientIdentity,
                                                          ephemeralKey: clientEphemeral,
                                                          nonce: BridgeHandshake.freshNonce())
        let serverHello = BridgeHandshake.makeServerHello(identity: serverIdentity,
                                                          ephemeralKey: serverEphemeral,
                                                          nonce: BridgeHandshake.freshNonce())
        let client = try BridgeHandshake.deriveClientSession(clientHello: clientHello,
                                                             serverHello: serverHello,
                                                             clientStaticKey: clientStatic,
                                                             clientEphemeralKey: clientEphemeral)
        let server = try BridgeHandshake.deriveServerSession(clientHello: clientHello,
                                                             serverHello: serverHello,
                                                             serverStaticKey: serverStatic,
                                                             serverEphemeralKey: serverEphemeral)
        return HandshakeFixture(clientHello: clientHello,
                                serverHello: serverHello,
                                clientStaticKey: clientStatic,
                                clientEphemeralKey: clientEphemeral,
                                client: client,
                                server: server)
    }

    private func data(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { Data($0) }
    }
}
