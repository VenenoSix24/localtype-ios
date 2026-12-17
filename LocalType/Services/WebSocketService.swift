import Foundation

final class WebSocketService: NSObject, @unchecked Sendable, URLSessionDelegate, URLSessionWebSocketDelegate {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var heartbeatTimer: DispatchSourceTimer?
    private var reconnectTimer: DispatchSourceTimer?
    private var lastPongAt: Date?
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 5
    private var isDisconnecting = false
    private var hasOpened = false

    var onMessage: (@MainActor @Sendable ([String: Any]) -> Void)?
    var onConnected: (@MainActor @Sendable () -> Void)?
    var onDisconnected: (@MainActor @Sendable () -> Void)?
    var onReconnecting: (@MainActor @Sendable () -> Void)?
    var onError: (@MainActor @Sendable (String) -> Void)?

    private var lastConnectedIP: String?
    private var lastConnectedPort: Int = DiscoveredDevice.defaultPort

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    // MARK: - Public API

    func connect(to ip: String, port: Int = DiscoveredDevice.defaultPort) {
        isDisconnecting = false
        hasOpened = false
        lastConnectedIP = ip
        lastConnectedPort = port
        reconnectAttempts = 0
        doConnect(ip: ip, port: port)
    }

    func disconnect(sendClose: Bool = true) {
        isDisconnecting = true
        hasOpened = false
        stopReconnect()
        stopHeartbeat()
        if let task {
            if sendClose {
                task.cancel(with: .goingAway, reason: nil)
            } else {
                task.cancel()
            }
        }
        task = nil
        lastConnectedIP = nil
        lastConnectedPort = DiscoveredDevice.defaultPort
        reconnectAttempts = 0
    }

    func send(_ message: [String: Any], completion: (@MainActor @Sendable (Error?) -> Void)? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let str = String(data: data, encoding: .utf8) else {
            if let completion {
                Task { @MainActor in completion(nil) }
            }
            return
        }
        guard let currentTask = task else {
            if let completion {
                Task { @MainActor in completion(URLError(.notConnectedToInternet)) }
            }
            return
        }
        currentTask.send(.string(str)) { [weak self] error in
            Task { @MainActor [weak self] in
                if let error {
                    self?.onError?("发送失败: \(error.localizedDescription)")
                }
                completion?(error)
            }
        }
    }

    // MARK: - Private

    private func doConnect(ip: String, port: Int) {
        guard !isDisconnecting else { return }
        guard let url = URL(string: "wss://\(ip):\(port)") else {
            Task { @MainActor [weak self] in
                self?.onError?("无效地址")
            }
            return
        }
        let newTask = session?.webSocketTask(with: url)
        self.task = newTask
        newTask?.resume()
        receiveLoop()
    }

    private func receiveLoop() {
        guard let currentTask = task, !isDisconnecting else { return }
        currentTask.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.task === currentTask, !self.isDisconnecting else { return }
                switch result {
                case .success(let message):
                    self.lastPongAt = Date()
                    switch message {
                    case .string(let text):
                        self.handleText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleText(text)
                        }
                    @unknown default:
                        break
                    }
                    self.receiveLoop()
                case .failure:
                    self.stopHeartbeat()
                    let shouldReconnect = self.hasOpened
                    self.onDisconnected?()
                    if shouldReconnect {
                        self.tryReconnect()
                    }
                }
            }
        }
    }

    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        Task { @MainActor [weak self] in
            self?.onMessage?(json)
        }
    }

    // MARK: - Heartbeat

    func startHeartbeat() {
        stopHeartbeat()
        lastPongAt = Date()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 25, repeating: 25)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isDisconnecting else { return }
            if let lastPong = self.lastPongAt, Date().timeIntervalSince(lastPong) >= 60 {
                self.stopHeartbeat()
                self.task?.cancel(with: .goingAway, reason: nil)
                self.task = nil
                Task { @MainActor [weak self] in
                    self?.onDisconnected?()
                }
                self.tryReconnect()
                return
            }
            self.send(["type": "ping"])
        }
        self.heartbeatTimer = timer
        timer.resume()
    }

    private func stopHeartbeat() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    // MARK: - Reconnect

    private func tryReconnect() {
        guard !isDisconnecting,
              reconnectAttempts < maxReconnectAttempts,
              let ip = lastConnectedIP else {
            stopReconnect()
            return
        }
        let delay = min(30.0, pow(2.0, Double(reconnectAttempts)))
        let port = lastConnectedPort
        reconnectAttempts += 1
        stopReconnect()
        Task { @MainActor [weak self] in
            self?.onReconnecting?()
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            self?.doConnect(ip: ip, port: port)
        }
        self.reconnectTimer = timer
        timer.resume()
    }

    private func stopReconnect() {
        reconnectTimer?.cancel()
        reconnectTimer = nil
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        Task { @MainActor [weak self] in
            guard let self, self.task === webSocketTask, !self.isDisconnecting else { return }
            self.hasOpened = true
            self.stopReconnect()
            self.reconnectAttempts = 0
            self.startHeartbeat()
            self.onConnected?()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - Protocol Messages

    nonisolated static func authMessage(deviceId: String, token: String) -> [String: Any] {
        ["type": "auth", "device_id": deviceId, "token": token, "os": "ios"]
    }

    nonisolated static func requestPairingMessage(deviceName: String, deviceId: String) -> [String: Any] {
        ["type": "requestpairing", "device_name": deviceName, "device_id": deviceId, "os": "ios"]
    }

    nonisolated static func verifyPairingMessage(deviceId: String, deviceName: String, code: String) -> [String: Any] {
        ["type": "verifypairing", "device_id": deviceId, "device_name": deviceName, "code": code, "os": "ios"]
    }

    nonisolated static func sendMessage(content: String, method: String, msgId: String) -> [String: Any] {
        ["type": "send", "content": content, "method": method, "msg_id": msgId]
    }

    nonisolated static func unpairMessage() -> [String: Any] {
        ["type": "unpair"]
    }
}
