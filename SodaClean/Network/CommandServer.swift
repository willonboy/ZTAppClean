//
//  CommandServer.swift
//  SodaClean
//
//  Created by zt on 2026/12/17.
//

import Darwin
import Foundation
import Network
import UIKit

struct BridgePairingPrompt: Identifiable, Equatable {
    let id: UUID
    let clientId: String
    let clientName: String
    let address: String
}

/// Line-delimited JSON TCP server that lets the macOS manager send commands
/// to this iOS collector. Every connection must finish the encrypted bridge
/// handshake and be paired before any command is dispatched.
@MainActor
final class CommandServer: ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var statusText: String = L10n.text("未启动")
    @Published private(set) var clientCount: Int = 0
    @Published private(set) var attemptCount: Int = 0
    @Published private(set) var isAutoRetrying: Bool = false
    @Published private(set) var canRetry: Bool = false
    @Published private(set) var trustedClients: [BridgePeerRecord] = []
    @Published private(set) var activeClients: [BridgeActiveClient] = []
    @Published var pairingPrompt: BridgePairingPrompt?

    var handler: ((String, [String: Any]) async -> [String: Any])?

    let serviceName: String
    private let queue = DispatchQueue(label: "com.zt.appclean.commandserver")
    private let identityStore: BridgeIdentityStore
    private let trustStore: BridgeTrustStore
    private let identity: BridgeIdentity
    private var listener: NWListener?
    private var started = false
    private var listenerGeneration = 0
    private var retryTask: Task<Void, Never>?
    private var sessions: [UUID: BridgeServerSession] = [:]
    private var authenticatedSessionIDs: Set<UUID> = []
    private var pendingPairingContinuation: CheckedContinuation<Bool, Never>?
    private var pendingPairingClient: (id: String, name: String, publicKey: Data)?
    private var pairingTimeoutTask: Task<Void, Never>?
    private var pairingClientCooldownUntil: [String: Date] = [:]
    private var pairingGlobalCooldownUntil: Date?

    private enum PairingOutcome: Equatable {
        case approved
        case denied
        case timedOut
        case cancelled
        case stopped
    }

    init(serviceName: String = "SodaClean") {
        self.serviceName = serviceName
        let service = Bundle.main.bundleIdentifier ?? "com.zt.sodaclean"
        let identityStore = BridgeIdentityStore(service: service)
        let trustStore = BridgeTrustStore(service: service)
        self.identityStore = identityStore
        self.trustStore = trustStore
        self.identity = identityStore.loadOrCreate(name: DeviceDisplayName.current)
            ?? BridgeIdentity.generate(name: DeviceDisplayName.current)
        self.trustedClients = trustStore.all()
    }

    func start() {
        guard !started else { return }
        started = true
        beginAttemptSequence()
    }

    func stop() {
        started = false
        retryTask?.cancel()
        retryTask = nil
        listenerGeneration += 1
        listener?.cancel()
        listener = nil
        closeAllSessions()
        isListening = false
        isAutoRetrying = false
        canRetry = false
        attemptCount = 0
        port = 0
        statusText = L10n.text("已停止")
    }

    /// Restarts listening from the initial attempt sequence after the listener
    /// failed or was stopped.
    func retry() {
        started = true
        retryTask?.cancel()
        retryTask = nil
        closeAllSessions()
        beginAttemptSequence()
    }

    /// Called when the app returns to the foreground. Ensures a failed listener
    /// recovers without requiring the user to tap the retry button.
    func retryIfNeeded() {
        guard started, !isListening, !isAutoRetrying else { return }
        retry()
    }

    nonisolated static func localIPv4Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var results: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            let interface = pointer.pointee
            cursor = interface.ifa_next
            guard let addr = interface.ifa_addr else { continue }
            guard addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                     &host, socklen_t(host.count),
                                     nil, 0, NI_NUMERICHOST)
            if result == 0 {
                let ip = String(cString: host)
                if !ip.isEmpty && !ip.hasPrefix("169.254.") && !results.contains(ip) {
                    results.append(ip)
                }
            }
        }
        return results
    }

    // MARK: - Trust management

    func revokeClient(_ clientId: String) {
        trustStore.remove(id: clientId)
        trustedClients = trustStore.all()
        for active in activeClients where active.clientId == clientId {
            sessions[active.id]?.close()
        }
    }

    func disconnectClient(_ id: UUID) {
        sessions[id]?.close()
    }

    // MARK: - Pairing

    func requestPairing(clientId: String,
                        clientName: String,
                        address: String,
                        publicKey: Data) async -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        if let until = pairingClientCooldownUntil[clientId], until > Date() { return false }
        if let until = pairingGlobalCooldownUntil, until > Date() { return false }
        guard pairingPrompt == nil else { return false }

        pendingPairingClient = (clientId, clientName, publicKey)
        pairingPrompt = BridgePairingPrompt(id: UUID(),
                                            clientId: clientId,
                                            clientName: clientName,
                                            address: address)
        return await withCheckedContinuation { continuation in
            pendingPairingContinuation = continuation
            pairingTimeoutTask?.cancel()
            pairingTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { return }
                self?.resolvePairing(.timedOut)
            }
        }
    }

    func approvePairing() {
        guard let client = pendingPairingClient, pairingPrompt != nil else { return }
        let record = BridgePeerRecord(id: client.id,
                                      name: client.name,
                                      publicKey: client.publicKey,
                                      canModify: true,
                                      pairedAt: Date())
        guard trustStore.upsert(record) else { return }
        trustedClients = trustStore.all()
        resolvePairing(.approved)
    }

    func denyPairing() {
        resolvePairing(.denied)
    }

    private func resolvePairing(_ outcome: PairingOutcome) {
        guard let continuation = pendingPairingContinuation else { return }
        let clientId = pendingPairingClient?.id
        pairingTimeoutTask?.cancel()
        pairingTimeoutTask = nil
        pendingPairingContinuation = nil
        pendingPairingClient = nil
        pairingPrompt = nil
        switch outcome {
        case .approved:
            break
        case .denied:
            if let clientId {
                pairingClientCooldownUntil[clientId] = Date(timeIntervalSinceNow: 300)
            }
            pairingGlobalCooldownUntil = Date(timeIntervalSinceNow: 10)
        case .timedOut:
            if let clientId {
                pairingClientCooldownUntil[clientId] = Date(timeIntervalSinceNow: 30)
            }
            pairingGlobalCooldownUntil = Date(timeIntervalSinceNow: 10)
        case .cancelled:
            if let clientId {
                pairingClientCooldownUntil[clientId] = Date(timeIntervalSinceNow: 30)
            }
            pairingGlobalCooldownUntil = Date(timeIntervalSinceNow: 10)
        case .stopped:
            break
        }
        continuation.resume(returning: outcome == .approved)
    }

    // MARK: - Session callbacks

    func sessionDidAuthenticate(id: UUID,
                                clientId: String,
                                name: String,
                                address: String) {
        guard sessions[id] != nil else { return }
        authenticatedSessionIDs.insert(id)
        activeClients.removeAll { $0.id == id }
        activeClients.append(BridgeActiveClient(id: id,
                                                clientId: clientId,
                                                name: name,
                                                address: address,
                                                connectedAt: Date(),
                                                modifyApproved: true))
        clientCount = activeClients.count
    }

    func sessionDidClose(id: UUID, clientId: String?) {
        sessions.removeValue(forKey: id)
        authenticatedSessionIDs.remove(id)
        activeClients.removeAll { $0.id == id }
        clientCount = activeClients.count
        if let clientId, pendingPairingClient?.id == clientId {
            resolvePairing(.cancelled)
        }
    }

    func handleRemoteRequest(id: String,
                             command: String,
                             params: [String: Any]) async -> Data {
        let result: [String: Any]
        if let handler {
            result = await handler(command, params)
        } else {
            result = ["ok": false, "error": "server handler not ready"]
        }
        return BridgeProtocol.makeResponsePayload(id: id, ok: true, result: result)
            ?? Data()
    }

    // MARK: - Listener

    private func closeAllSessions() {
        for session in sessions.values {
            session.close()
        }
        sessions.removeAll()
        authenticatedSessionIDs.removeAll()
        activeClients.removeAll()
        clientCount = 0
        if pendingPairingContinuation != nil {
            resolvePairing(.stopped)
        }
    }

    private func beginAttemptSequence() {
        listenerGeneration += 1
        listener?.cancel()
        listener = nil
        isListening = false
        isAutoRetrying = false
        canRetry = false
        port = 0
        attemptCount = 1
        startListener(on: BridgeProtocol.defaultPort, attempt: 1)
    }

    private func startListener(on fixedPort: UInt16?, attempt: Int) {
        guard started else { return }
        listenerGeneration += 1
        let generation = listenerGeneration
        listener?.cancel()
        listener = nil
        isListening = false
        isAutoRetrying = false
        canRetry = false
        attemptCount = attempt
        port = 0

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let newListener: NWListener
            if let fixedPort, let nwPort = NWEndpoint.Port(rawValue: fixedPort) {
                newListener = try NWListener(using: parameters, on: nwPort)
            } else {
                newListener = try NWListener(using: parameters)
            }
            newListener.service = NWListener.Service(name: serviceName, type: BridgeProtocol.bonjourServiceType)
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                Task { @MainActor [weak self] in
                    guard let self, let newListener else { return }
                    guard self.listenerGeneration == generation, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.retryTask?.cancel()
                        self.retryTask = nil
                        self.isListening = true
                        self.isAutoRetrying = false
                        self.canRetry = false
                        let resolvedPort = newListener.port?.rawValue ?? 0
                        self.port = resolvedPort
                        self.statusText = L10n.format("正在监听端口 %@（Bonjour: %@）", String(resolvedPort), self.serviceName)
                    case .waiting(let error):
                        self.isListening = false
                        self.isAutoRetrying = false
                        self.canRetry = true
                        self.statusText = L10n.format("监听等待：%@（请检查“本地网络”权限）", error.localizedDescription)
                    case .failed(let error):
                        self.handleFailure(error: error, attempt: attempt)
                    case .cancelled:
                        if self.listenerGeneration == generation {
                            self.isListening = false
                        }
                    default:
                        break
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener = newListener
            if attempt > 1 {
                statusText = L10n.format("正在重试监听（第 %ld/%ld 次）...", attempt, AutomaticRetryPolicy.maxAttempts)
            } else {
                statusText = fixedPort.map { L10n.format("正在启动端口 %@...", String($0)) } ?? L10n.text("正在启动随机端口...")
            }
            newListener.start(queue: queue)
        } catch {
            handleFailure(error: error, attempt: attempt)
        }
    }

    private func handleFailure(error: Error, attempt: Int) {
        guard started else { return }
        let message = error.localizedDescription
        isListening = false
        port = 0
        if AutomaticRetryPolicy.shouldRetry(afterAttempt: attempt) {
            let nextAttempt = attempt + 1
            let delay = AutomaticRetryPolicy.delay(afterAttempt: attempt)
            isAutoRetrying = true
            canRetry = false
            statusText = L10n.format("监听失败（第 %ld/%ld 次）：%@，%.1f 秒后自动重试...",
                                     attempt, AutomaticRetryPolicy.maxAttempts, message, delay)
            retryTask?.cancel()
            retryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.started else { return }
                self.isAutoRetrying = false
                self.startListener(on: nil, attempt: nextAttempt)
            }
        } else {
            retryTask?.cancel()
            retryTask = nil
            isAutoRetrying = false
            canRetry = true
            attemptCount = attempt
            statusText = L10n.format("监听失败：%@（已自动尝试 %ld 次）", message, AutomaticRetryPolicy.maxAttempts)
        }
    }

    nonisolated private func accept(_ connection: NWConnection) {
        Task { @MainActor [weak self] in
            guard let self else {
                connection.cancel()
                return
            }
            let pendingHandshakes = self.sessions.count - self.authenticatedSessionIDs.count
            guard self.started, self.sessions.count < 8, pendingHandshakes < 2 else {
                connection.cancel()
                return
            }
            let session = BridgeServerSession(connection: connection,
                                              queue: self.queue,
                                              identity: self.identity,
                                              trustStore: self.trustStore,
                                              owner: self)
            self.sessions[session.id] = session
            session.start()
        }
    }
}
