//
//  BridgeHandshake.swift
//  SodaClean
//
//  Created by zt on 2026/12/22.
//

import CryptoKit
import Foundation
import Security

struct BridgeHello: Codable {
    let type: String
    let version: Int
    let peerId: String
    let name: String
    let publicKey: Data
    let ephemeralKey: Data
    let nonce: Data
}

struct BridgeHandshakeResult {
    let clientToServerKey: SymmetricKey
    let serverToClientKey: SymmetricKey
    let transcriptHash: Data
}

enum BridgeHandshakeError: Error {
    case invalidMessage
    case unsupportedVersion
    case invalidKey
    case sharedSecretFailed
}

enum BridgeHandshake {
    static let version = 2
    static let maxNameLength = 80

    static func makeClientHello(identity: BridgeIdentity,
                                ephemeralKey: Curve25519.KeyAgreement.PrivateKey,
                                nonce: Data) -> BridgeHello {
        BridgeHello(type: "clientHello",
                    version: version,
                    peerId: identity.deviceId,
                    name: sanitizeName(identity.name),
                    publicKey: identity.publicKeyData,
                    ephemeralKey: ephemeralKey.publicKey.rawRepresentation,
                    nonce: nonce)
    }

    static func makeServerHello(identity: BridgeIdentity,
                                ephemeralKey: Curve25519.KeyAgreement.PrivateKey,
                                nonce: Data) -> BridgeHello {
        BridgeHello(type: "serverHello",
                    version: version,
                    peerId: identity.deviceId,
                    name: sanitizeName(identity.name),
                    publicKey: identity.publicKeyData,
                    ephemeralKey: ephemeralKey.publicKey.rawRepresentation,
                    nonce: nonce)
    }

    static func encode(_ hello: BridgeHello) throws -> Data {
        try JSONEncoder().encode(hello)
    }

    static func decodeHello(_ data: Data) throws -> BridgeHello {
        guard let hello = try? JSONDecoder().decode(BridgeHello.self, from: data),
              hello.version == version,
              hello.publicKey.count == 32,
              hello.ephemeralKey.count == 32,
              hello.nonce.count >= 16,
              hello.name.count <= maxNameLength * 4 else {
            throw BridgeHandshakeError.invalidMessage
        }
        return hello
    }

    static func deriveClientSession(clientHello: BridgeHello,
                                    serverHello: BridgeHello,
                                    clientStaticKey: Curve25519.KeyAgreement.PrivateKey,
                                    clientEphemeralKey: Curve25519.KeyAgreement.PrivateKey) throws -> BridgeHandshakeResult {
        guard clientHello.type == "clientHello", serverHello.type == "serverHello" else {
            throw BridgeHandshakeError.invalidMessage
        }
        let serverStatic = try publicKey(serverHello.publicKey)
        let serverEphemeral = try publicKey(serverHello.ephemeralKey)
        let ee = try sharedSecret(clientEphemeralKey, serverEphemeral)
        let es = try sharedSecret(clientEphemeralKey, serverStatic)
        let se = try sharedSecret(clientStaticKey, serverEphemeral)
        return try deriveKeys(clientHello: clientHello,
                              serverHello: serverHello,
                              sharedSecrets: [ee, es, se])
    }

    static func deriveServerSession(clientHello: BridgeHello,
                                    serverHello: BridgeHello,
                                    serverStaticKey: Curve25519.KeyAgreement.PrivateKey,
                                    serverEphemeralKey: Curve25519.KeyAgreement.PrivateKey) throws -> BridgeHandshakeResult {
        guard clientHello.type == "clientHello", serverHello.type == "serverHello" else {
            throw BridgeHandshakeError.invalidMessage
        }
        let clientStatic = try publicKey(clientHello.publicKey)
        let clientEphemeral = try publicKey(clientHello.ephemeralKey)
        let ee = try sharedSecret(serverEphemeralKey, clientEphemeral)
        let es = try sharedSecret(serverStaticKey, clientEphemeral)
        let se = try sharedSecret(serverEphemeralKey, clientStatic)
        return try deriveKeys(clientHello: clientHello,
                              serverHello: serverHello,
                              sharedSecrets: [ee, es, se])
    }

    static let finishedPayload = Data("{\"type\":\"finished\"}".utf8)

    static func isFinished(_ payload: Data) -> Bool {
        guard let object = BridgeProtocol.decodeObject(payload) else { return false }
        return BridgeProtocol.string(object, "type") == "finished"
    }

    static func freshNonce() -> Data {
        var data = Data(count: 32)
        _ = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        return data
    }

    static func sanitizeName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        }
        let value = String(String.UnicodeScalarView(cleaned))
        return String(value.prefix(maxNameLength))
    }

    private static func deriveKeys(clientHello: BridgeHello,
                                   serverHello: BridgeHello,
                                   sharedSecrets: [Data]) throws -> BridgeHandshakeResult {
        var input = Data()
        for secret in sharedSecrets {
            guard secret.count == 32, secret.contains(where: { $0 != 0 }) else {
                throw BridgeHandshakeError.sharedSecretFailed
            }
            input.append(secret)
        }
        let transcript = transcriptData(clientHello: clientHello, serverHello: serverHello)
        let digest = Data(SHA256.hash(data: transcript))
        let material = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input),
                                              salt: digest,
                                              info: Data("SodaClean-Bridge-v2/Keys".utf8),
                                              outputByteCount: 64)
        let keyBytes = material.withUnsafeBytes { Data($0) }
        guard keyBytes.count == 64 else { throw BridgeHandshakeError.sharedSecretFailed }
        return BridgeHandshakeResult(
            clientToServerKey: SymmetricKey(data: keyBytes.prefix(32)),
            serverToClientKey: SymmetricKey(data: keyBytes.suffix(32)),
            transcriptHash: digest
        )
    }

    private static func transcriptData(clientHello: BridgeHello, serverHello: BridgeHello) -> Data {
        var data = Data()
        append("SodaClean-Bridge-v2", to: &data)
        append(UInt32(version), to: &data)
        append("client", to: &data)
        append(clientHello.peerId, to: &data)
        append(clientHello.name, to: &data)
        append(clientHello.publicKey, to: &data)
        append(clientHello.ephemeralKey, to: &data)
        append(clientHello.nonce, to: &data)
        append("server", to: &data)
        append(serverHello.peerId, to: &data)
        append(serverHello.name, to: &data)
        append(serverHello.publicKey, to: &data)
        append(serverHello.ephemeralKey, to: &data)
        append(serverHello.nonce, to: &data)
        return data
    }

    private static func append(_ string: String, to data: inout Data) {
        append(Data(string.utf8), to: &data)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: Data, to data: inout Data) {
        append(UInt32(value.count), to: &data)
        data.append(value)
    }

    private static func publicKey(_ data: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard data.count == 32,
              let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: data) else {
            throw BridgeHandshakeError.invalidKey
        }
        return key
    }

    private static func sharedSecret(_ privateKey: Curve25519.KeyAgreement.PrivateKey,
                                     _ publicKey: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        guard let secret = try? privateKey.sharedSecretFromKeyAgreement(with: publicKey) else {
            throw BridgeHandshakeError.sharedSecretFailed
        }
        return secret.withUnsafeBytes { Data($0) }
    }
}
