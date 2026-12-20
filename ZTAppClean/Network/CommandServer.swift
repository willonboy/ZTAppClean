//
//  CommandServer.swift
//  ZTAppClean
//
//  Created by zt on 2026/12/17.
//

import Darwin
import Foundation
import Network

/// Line-delimited JSON TCP server that lets the macOS manager send commands
/// to this iOS collector. Must stay in the foreground because sandbox grants
/// only live for the current app process.
@MainActor
final class CommandServer: ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var statusText: String = L10n.text("未启动")
    @Published private(set) var clientCount: Int = 0
    @Published private(set) var attemptCount: Int = 0
    @Published private(set) var isAutoRetrying: Bool = false
    @Published private(set) var canRetry: Bool = false

    var handler: ((String, [String: Any]) async -> [String: Any])?

    let serviceName: String
    private let queue = DispatchQueue(label: "com.zt.appclean.commandserver")
    private var listener: NWListener?
    private var started = false
    private var listenerGeneration = 0
    private var retryTask: Task<Void, Never>?

    init(serviceName: String = "ZTAppClean") {
        self.serviceName = serviceName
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
        beginAttemptSequence()
    }

    /// Called when the app returns to the foreground. Ensures a failed listener
    /// recovers without requiring the user to tap the retry button.
    func retryIfNeeded() {
        guard started, !isListening, !isAutoRetrying else { return }
        retry()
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
            if !name.hasPrefix("en") {
                continue
            }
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
        connection.start(queue: queue)
        Task { @MainActor [weak self] in
            self?.clientCount += 1
        }
        receive(connection, buffer: Data())
    }

    nonisolated private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var working = buffer
            if let data, !data.isEmpty {
                working.append(data)
            }
            if working.count > BridgeProtocol.maxFrameBytes {
                connection.cancel()
                Task { @MainActor [weak self] in
                    self?.clientCount = max(0, (self?.clientCount ?? 1) - 1)
                }
                return
            }
            while let newline = working.firstIndex(of: 0x0A) {
                let line = working.subdata(in: working.startIndex..<newline)
                working.removeSubrange(working.startIndex...newline)
                if !line.isEmpty {
                    self.handle(line: line, connection: connection)
                }
            }
            if isComplete || error != nil {
                connection.cancel()
                Task { @MainActor [weak self] in
                    self?.clientCount = max(0, (self?.clientCount ?? 1) - 1)
                }
                return
            }
            self.receive(connection, buffer: working)
        }
    }

    nonisolated private func handle(line: Data, connection: NWConnection) {
        guard let request = BridgeProtocol.decodeObject(line) else {
            let response = BridgeProtocol.makeResponse(id: "", ok: false, error: "invalid json")
            send(response, on: connection)
            return
        }
        let id = BridgeProtocol.string(request, "id")
        let command = BridgeProtocol.string(request, "command")
        let params = request["params"] as? [String: Any] ?? [:]
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result: [String: Any]
            if let handler = self.handler {
                result = await handler(command, params)
            } else {
                result = ["ok": false, "error": "server handler not ready"]
            }
            let response = BridgeProtocol.makeResponse(id: id, ok: true, result: result)
            self.send(response, on: connection)
        }
    }

    nonisolated private func send(_ data: Data?, on connection: NWConnection) {
        guard let data else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }
}
