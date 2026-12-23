//
//  BridgeServerSession.swift
//  SodaClean
//
//  Created by zt on 2026/12/22.
//

import CryptoKit
import Foundation
import Network

/// One authenticated (or handshaking) TCP connection. All mutable state is
/// confined to `queue`; only the owner callbacks hop to the main actor.
final class BridgeServerSession: @unchecked Sendable {
    let id = UUID()

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let identity: BridgeIdentity
    private let trustStore: BridgeTrustStore
    private weak var owner: CommandServer?
    private let address: String

    private var buffer = Data()
    private var clientHello: BridgeHello?
    private var secureChannel: BridgeSecureChannel?
    private var peerRecord: BridgePeerRecord?
    private var clientId: String?
    private var clientName: String = ""
    private var clientFinished = false
    private var authenticated = false
    private var serverFinished = false
    private var pairingInFlight = false
    private var closed = false
    private var handshakeTimeout: DispatchWorkItem?

    init(connection: NWConnection,
         queue: DispatchQueue,
         identity: BridgeIdentity,
         trustStore: BridgeTrustStore,
         owner: CommandServer) {
        self.connection = connection
        self.queue = queue
        self.identity = identity
        self.trustStore = trustStore
        self.owner = owner
        self.address = Self.addressText(for: connection)
    }

    func start() {
        connection.start(queue: queue)
        scheduleHandshakeTimeout(10)
        receive()
    }

    /// A new connection gets a short deadline to send ClientHello. Once a
    /// valid hello is accepted, the client immediately sends Finished; only
    /// the interactive pairing wait gets the longer 120-second budget.
    private func scheduleHandshakeTimeout(_ seconds: TimeInterval) {
        handshakeTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.closeLocked()
        }
        handshakeTimeout = timeout
        queue.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    func close() {
        queue.async { [weak self] in
            self?.closeLocked()
        }
    }

    // MARK: - Receive

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
            }
            self.processBuffer()
            if isComplete || error != nil {
                self.closeLocked()
                return
            }
            if !self.closed {
                self.receive()
            }
        }
    }

    private func processBuffer() {
        while !closed {
            do {
                if secureChannel == nil {
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &buffer,
                                                                     maxBytes: BridgeFrameCodec.handshakeMaxBytes) else {
                        return
                    }
                    try processHandshakeFrame(frame)
                } else {
                    guard let frame = try BridgeFrameCodec.takeFrame(from: &buffer,
                                                                     maxBytes: BridgeFrameCodec.secureMaxBytes) else {
                        return
                    }
                    try processSecureFrame(frame)
                }
            } catch {
                closeLocked()
                return
            }
        }
    }

    private func processHandshakeFrame(_ frame: Data) throws {
        guard clientHello == nil else { throw BridgeHandshakeError.invalidMessage }
        let hello = try BridgeHandshake.decodeHello(frame)
        guard hello.type == "clientHello" else { throw BridgeHandshakeError.invalidMessage }

        let known = trustStore.record(id: hello.peerId)
        if let known, known.publicKey != hello.publicKey {
            closeLocked()
            return
        }
        peerRecord = known
        clientHello = hello
        clientId = hello.peerId
        clientName = hello.name

        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let serverHello = BridgeHandshake.makeServerHello(identity: identity,
                                                          ephemeralKey: ephemeral,
                                                          nonce: BridgeHandshake.freshNonce())
        guard let serverStaticKey = try? identity.privateKey() else {
            throw BridgeHandshakeError.invalidKey
        }
        let result = try BridgeHandshake.deriveServerSession(clientHello: hello,
                                                             serverHello: serverHello,
                                                             serverStaticKey: serverStaticKey,
                                                             serverEphemeralKey: ephemeral)
        secureChannel = BridgeSecureChannel(clientToServerKey: result.clientToServerKey,
                                            serverToClientKey: result.serverToClientKey,
                                            isClient: false)
        try sendHandshake(serverHello)
        scheduleHandshakeTimeout(10)
    }

    private func processSecureFrame(_ frame: Data) throws {
        guard let secureChannel else { throw BridgeFrameError.invalidFrame }
        let payload = try secureChannel.open(frame)

        if !clientFinished {
            guard BridgeHandshake.isFinished(payload) else {
                throw BridgeHandshakeError.invalidMessage
            }
            clientFinished = true
            if peerRecord != nil {
                finishAuthentication()
            } else {
                beginPairing()
            }
            return
        }

        guard authenticated, serverFinished else {
            throw BridgeHandshakeError.invalidMessage
        }
        handleRequest(payload)
    }

    // MARK: - Pairing / authentication

    private func beginPairing() {
        guard !pairingInFlight, let clientHello, let clientId else {
            closeLocked()
            return
        }
        pairingInFlight = true
        scheduleHandshakeTimeout(120)
        Task { [weak self] in
            guard let self, let owner = self.owner else { return }
            let approved = await owner.requestPairing(clientId: clientId,
                                                      clientName: self.clientName,
                                                      address: self.address,
                                                      publicKey: clientHello.publicKey)
            self.queue.async {
                guard !self.closed else { return }
                self.pairingInFlight = false
                guard approved, let record = self.trustStore.record(id: clientId) else {
                    self.closeLocked()
                    return
                }
                self.peerRecord = record
                self.finishAuthentication()
            }
        }
    }

    private func finishAuthentication() {
        guard !closed, clientFinished, !serverFinished else { return }
        guard let clientId else { closeLocked(); return }
        guard let record = trustStore.record(id: clientId),
              let clientHello,
              record.publicKey == clientHello.publicKey else {
            closeLocked()
            return
        }
        peerRecord = record
        do {
            try sendSecure(BridgeHandshake.finishedPayload)
        } catch {
            closeLocked()
            return
        }
        serverFinished = true
        authenticated = true
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        let name = clientName
        let address = address
        let sessionID = id
        Task { @MainActor [weak self] in
            self?.owner?.sessionDidAuthenticate(id: sessionID,
                                                clientId: clientId,
                                                name: name,
                                                address: address)
        }
    }

    // MARK: - Requests

    private func handleRequest(_ payload: Data) {
        guard let request = BridgeProtocol.decodeObject(payload) else {
            sendError(id: "", message: "invalid json")
            return
        }
        let id = BridgeProtocol.string(request, "id")
        let command = BridgeProtocol.string(request, "command")
        let params = request["params"] as? [String: Any] ?? [:]

        if command == "permissions" {
            handlePermissionsRequest(id: id, params: params)
            return
        }

        guard let capability = BridgeCommandPolicy.capability(for: command, params: params) else {
            sendError(id: id, message: "unknown command")
            return
        }
        if capability == .modify {
            guard let clientId,
                  trustStore.record(id: clientId) != nil else {
                sendError(id: id, message: "modify_permission_denied")
                return
            }
        }

        Task { [weak self] in
            guard let self, let owner = self.owner else { return }
            let response = await owner.handleRemoteRequest(id: id, command: command, params: params)
            self.queue.async {
                guard !self.closed, self.authenticated else { return }
                self.sendSecurePayload(response)
            }
        }
    }

    private func handlePermissionsRequest(id: String, params: [String: Any]) {
        let action = BridgeProtocol.string(params, "action")
        guard let clientId else {
            sendError(id: id, message: "unauthorized")
            return
        }
        // Pairing approval is the single authorization: once paired, the Mac
        // may read and modify without another on-device confirmation.
        let canModify = trustStore.record(id: clientId) != nil

        switch action {
        case "status":
            sendResult(id: id, result: [
                "ok": true,
                "clientId": clientId,
                "clientName": clientName,
                "canModify": canModify,
                "modifyApproved": canModify,
            ])
        case "request_modify":
            guard canModify else {
                sendError(id: id, message: "modify_permission_denied")
                return
            }
            sendResult(id: id, result: ["ok": true, "modifyApproved": true])
        default:
            sendError(id: id, message: "unknown permissions action")
        }
    }

    // MARK: - Send

    private func sendHandshake(_ hello: BridgeHello) throws {
        let data = try BridgeHandshake.encode(hello)
        sendFrame(BridgeFrameCodec.encode(data))
    }

    private func sendSecure(_ payload: Data) throws {
        guard let secureChannel else { throw BridgeFrameError.invalidFrame }
        let sealed = try secureChannel.seal(payload)
        sendFrame(BridgeFrameCodec.encode(sealed))
    }

    private func sendSecurePayload(_ payload: Data) {
        do {
            try sendSecure(payload)
        } catch {
            closeLocked()
        }
    }

    private func sendFrame(_ frame: Data) {
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.closeLocked()
            }
        })
    }

    private func sendResult(id: String, result: [String: Any]) {
        guard let payload = BridgeProtocol.makeResponsePayload(id: id, ok: true, result: result) else {
            sendError(id: id, message: "response encoding failed")
            return
        }
        sendSecurePayload(payload)
    }

    private func sendError(id: String, message: String) {
        guard let payload = BridgeProtocol.makeResponsePayload(id: id, ok: false, error: message) else { return }
        sendSecurePayload(payload)
    }

    // MARK: - Close

    private func closeLocked() {
        guard !closed else { return }
        closed = true
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        connection.cancel()
        let sessionID = id
        let peerId = clientId
        Task { @MainActor [weak self] in
            self?.owner?.sessionDidClose(id: sessionID, clientId: peerId)
        }
    }

    private static func addressText(for connection: NWConnection) -> String {
        if let remote = connection.currentPath?.remoteEndpoint {
            return String(describing: remote)
        }
        return "LAN"
    }
}
