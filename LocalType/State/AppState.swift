import Foundation
import Network
import os
import UIKit

enum ConnectionStatus: String {
    case disconnected, connecting, connected, error
}

enum AuthStatus: String {
    case unauthenticated, pairingRequired, authenticated
}

@Observable
@MainActor
final class AppState {
    // MARK: - Connection
    var connectionStatus: ConnectionStatus = .disconnected
    var authStatus: AuthStatus = .unauthenticated
    var remoteServerName: String = ""
    var remoteServerIP: String = ""
    var remoteServerPort: Int = DiscoveredDevice.defaultPort
    var remoteServerId: String = ""
    var remoteServerOS: String = ""

    // MARK: - Devices
    var discoveredDevices: [DiscoveredDevice] = []
    var pairedDevices: [DiscoveredDevice] = []
    var isScanning: Bool = false

    // MARK: - Messages
    var messages: [Message] = []
    var inputText: String = ""

    // MARK: - Quick Phrases
    var quickPhrases: [QuickPhrase] = []

    // MARK: - Statistics
    var totalChars: Int = 0
    var todayChars: Int = 0
    private var todayDate: String = ""
    var streakDays: Int = 0
    private var lastInputDate: String = ""
    private var firstInputDate: String = ""
    var isProbing: Bool = false

    // MARK: - Achievements
    var showingAchievement: Bool = false
    var newAchievement: Milestone?

    // MARK: - Device Identity
    let deviceId: String
    var deviceName: String {
        didSet { storage.deviceName = deviceName }
    }

    // MARK: - Injection
    var injectionMethod: String = "unicode" {
        didSet { storage.injectionMethod = injectionMethod }
    }

    // MARK: - Update
    var currentVersion: String = ""
    var updateInfo: UpdateInfo?
    var isCheckingUpdate: Bool = false

    // MARK: - Appearance
    var colorScheme: String = "system" {
        didSet { storage.colorScheme = colorScheme }
    }
    var accentColor: ThemeColor = .green {
        didSet { storage.accentColor = accentColor.rawValue }
    }
    var bubbleStyle: BubbleStyle = .liquidGlass {
        didSet { storage.bubbleStyle = bubbleStyle.rawValue }
    }
    var autoJumpToInput: Bool = false {
        didSet { storage.autoJumpToInput = autoJumpToInput }
    }

    var hapticEnabled: Bool = true {
        didSet { storage.hapticEnabled = hapticEnabled }
    }

    // MARK: - Pairing
    var showingPairingSheet: Bool = false
    var pairingError: String?

    // MARK: - Navigation
    var selectedTab: Int = 0

    // MARK: - Private
    private let storage = StorageService.shared
    private let discovery = DiscoveryService()
    private let ws = WebSocketService()
    private var lastConnectedIP: String?
    private var lastConnectedPort: Int = DiscoveredDevice.defaultPort
    private var connectTimer: DispatchSourceTimer?
    private var triedServerId: String?
    private var fallbackAuthQueue: [(serverId: String, token: String)] = []
    private var msgSeq: Int = 0

    init() {
        deviceId = storage.deviceId
        deviceName = storage.deviceName
        loadState()
        setupWebSocket()
        setupDiscovery()
        refreshDailyStats()
    }

    // MARK: - State Loading

    private func loadState() {
        pairedDevices = storage.loadPairedDevices()
        for idx in pairedDevices.indices {
            pairedDevices[idx].isOnline = false
        }
        quickPhrases = storage.loadQuickPhrases()
        totalChars = storage.totalChars
        todayChars = storage.todayChars
        todayDate = storage.todayDate
        streakDays = storage.streakDays
        lastInputDate = storage.lastInputDate
        firstInputDate = storage.firstInputDate
        if firstInputDate.isEmpty && !lastInputDate.isEmpty {
            firstInputDate = lastInputDate
            storage.firstInputDate = firstInputDate
        }
        injectionMethod = storage.injectionMethod
        colorScheme = storage.colorScheme
        accentColor = ThemeColor(rawValue: storage.accentColor) ?? .green
        bubbleStyle = BubbleStyle(rawValue: storage.bubbleStyle) ?? .liquidGlass
        autoJumpToInput = storage.autoJumpToInput
        hapticEnabled = storage.hapticEnabled
        currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    // MARK: - Discovery

    private func setupDiscovery() {
        discovery.onDeviceFound = { [weak self] device in
            guard let self else { return }
            if let idx = self.discoveredDevices.firstIndex(where: { $0.id == device.id }) {
                self.discoveredDevices[idx] = device
            } else {
                self.discoveredDevices.append(device)
            }
            if let pIdx = self.pairedDevices.firstIndex(where: { $0.id == device.id }) {
                self.pairedDevices[pIdx].ip = device.ip
                self.pairedDevices[pIdx].port = device.port
                self.pairedDevices[pIdx].name = device.name
                self.pairedDevices[pIdx].os = device.os
                self.pairedDevices[pIdx].isOnline = true
            }
        }
        discovery.onScanComplete = { [weak self] in
            self?.isScanning = false
        }
    }

    func startScanning() {
        isScanning = true
        discoveredDevices.removeAll()
        discovery.startScanning()
    }

    func stopScanning() {
        discovery.stopScanning()
        isScanning = false
    }

    // MARK: - Device Probe

    func probeAllDevices() {
        guard !isProbing else { return }
        isProbing = true
        let startTime = Date()
        let group = DispatchGroup()
        for device in pairedDevices {
            let isCurrentlyConnected = connectionStatus == .connected &&
                ((!remoteServerId.isEmpty && remoteServerId == device.id) ||
                    (remoteServerIP == device.ip && remoteServerPort == device.port))
            if isCurrentlyConnected {
                if let idx = pairedDevices.firstIndex(where: { $0.id == device.id }) {
                    pairedDevices[idx].isOnline = true
                }
                continue
            }
            group.enter()
            probeDevice(ip: device.ip, port: device.port) { [weak self] online in
                Task { @MainActor in
                    defer { group.leave() }
                    guard let self else { return }
                    if let idx = self.pairedDevices.firstIndex(where: { $0.id == device.id }) {
                        self.pairedDevices[idx].isOnline = online
                    }
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.storage.savePairedDevices(self?.pairedDevices ?? [])
            let elapsed = Date().timeIntervalSince(startTime)
            let remaining = max(0, 1.0 - elapsed)
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) {
                self?.isProbing = false
            }
        }
    }

    nonisolated private func probeDevice(ip: String, port: Int, completion: @escaping @Sendable (Bool) -> Void) {
        guard (1024...65535).contains(port),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            completion(false)
            return
        }
        let queue = DispatchQueue(label: "com.localtype.probe.\(ip).\(port)")
        let connection = NWConnection(host: NWEndpoint.Host(ip), port: nwPort, using: .tcp)
        let done = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable (Bool) -> Void = { online in
            let shouldComplete = done.withLock { state -> Bool in
                if state { return false }
                state = true
                return true
            }
            guard shouldComplete else { return }
            connection.stateUpdateHandler = nil
            connection.cancel()
            completion(online)
        }

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(true)
            case .failed, .cancelled:
                finish(false)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 2.0) {
            finish(false)
        }
    }

    nonisolated private final class InsecureTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            if let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    // MARK: - WebSocket

    private func setupWebSocket() {
        ws.onConnected = { [weak self] in
            guard let self else { return }
            self.connectTimer?.cancel()
            self.connectTimer = nil
            self.connectionStatus = .connected
            let cleanName = self.stripParens(self.remoteServerName)
            self.addSystemMessage("已连接到 \(cleanName)")

            let tokens = self.storage.loadTokens()
            self.triedServerId = nil
            self.fallbackAuthQueue = []

            if !self.remoteServerId.isEmpty, let token = tokens[self.remoteServerId] {
                self.ws.send(WebSocketService.authMessage(deviceId: self.deviceId, token: token))
            } else if let token = tokens[self.remoteServerIP] {
                self.ws.send(WebSocketService.authMessage(deviceId: self.deviceId, token: token))
            } else {
                let candidates: [(serverId: String, token: String)] = self.pairedDevices.compactMap { dev in
                    guard !dev.id.isEmpty, let token = tokens[dev.id] else { return nil }
                    return (dev.id, token)
                }
                if let first = candidates.first {
                    self.triedServerId = first.serverId
                    self.fallbackAuthQueue = Array(candidates.dropFirst())
                    self.ws.send(WebSocketService.authMessage(deviceId: self.deviceId, token: first.token))
                } else {
                    self.ws.send(WebSocketService.requestPairingMessage(deviceName: self.deviceName, deviceId: self.deviceId))
                }
            }
        }

        ws.onDisconnected = { [weak self] in
            guard let self else { return }
            if self.connectionStatus != .disconnected {
                self.connectionStatus = .disconnected
                self.authStatus = .unauthenticated
                self.showingPairingSheet = false
                self.pairingError = nil
                self.addSystemMessage("已断开连接")
            }
        }

        ws.onReconnecting = { [weak self] in
            guard let self else { return }
            if self.connectionStatus != .connected {
                self.connectionStatus = .connecting
            }
        }

        ws.onMessage = { [weak self] json in
            self?.handleMessage(json)
        }

        ws.onError = { [weak self] _ in
            self?.connectionStatus = .error
            if let self, let idx = self.pairedDevices.firstIndex(where: { $0.ip == self.remoteServerIP && $0.port == self.remoteServerPort }) {
                self.pairedDevices[idx].isOnline = false
            }
        }
    }

    // MARK: - Connection

    func connect(to rawIP: String, port: Int = DiscoveredDevice.defaultPort) {
        let ip = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty, (1024...65535).contains(port) else { return }

        connectTimer?.cancel()
        connectTimer = nil
        ws.disconnect(sendClose: false)

        if let d = discoveredDevices.first(where: { $0.ip == ip && $0.port == port }) {
            remoteServerName = d.displayName
            remoteServerId = d.id
            remoteServerOS = d.os ?? ""
        } else if let d = pairedDevices.first(where: { $0.ip == ip && $0.port == port }) {
            remoteServerName = d.displayName
            remoteServerId = d.id
            remoteServerOS = d.os ?? ""
        } else if let d = pairedDevices.first(where: { $0.ip == ip }) {
            remoteServerName = d.displayName
            remoteServerId = d.id
            remoteServerOS = d.os ?? ""
        } else {
            remoteServerName = "桌面端"
            remoteServerId = ""
            remoteServerOS = ""
        }

        remoteServerIP = ip
        remoteServerPort = port
        lastConnectedIP = ip
        lastConnectedPort = port
        connectionStatus = .connecting
        authStatus = .unauthenticated
        pairingError = nil
        showingPairingSheet = false
        ws.connect(to: ip, port: port)

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5)
        timer.setEventHandler { [weak self] in
            guard let self, self.connectionStatus == .connecting else { return }
            self.connectionStatus = .error
            self.ws.disconnect(sendClose: false)
            if let idx = self.pairedDevices.firstIndex(where: { $0.ip == ip && $0.port == port }) {
                self.pairedDevices[idx].isOnline = false
            }
            self.addSystemMessage("连接失败，请检查电脑端是否在线或地址是否正确")
            HapticManager.error()
        }
        self.connectTimer = timer
        timer.resume()
    }

    func cancelConnect() {
        connectTimer?.cancel()
        connectTimer = nil
        ws.disconnect(sendClose: false)
        if connectionStatus == .connecting {
            connectionStatus = .disconnected
            authStatus = .unauthenticated
        }
        showingPairingSheet = false
        pairingError = nil
    }

    func disconnect() {
        connectTimer?.cancel()
        connectTimer = nil
        ws.disconnect()
        if connectionStatus == .connected {
            HapticManager.warning()
        }
        connectionStatus = .disconnected
        authStatus = .unauthenticated
        lastConnectedIP = nil
        lastConnectedPort = DiscoveredDevice.defaultPort
        remoteServerName = ""
        remoteServerId = ""
        triedServerId = nil
        fallbackAuthQueue = []
        showingPairingSheet = false
        pairingError = nil
    }

    // MARK: - Message Handling

    private func handleMessage(_ json: [String: Any]) {
        let type = json["type"] as? String ?? ""

        switch type {
        case "pong":
            break

        case "pairingcoderequired":
            authStatus = .pairingRequired
            pairingError = nil
            showingPairingSheet = true

        case "pairingsuccess":
            connectTimer?.cancel()
            connectTimer = nil
            if let sid = json["server_id"] as? String, !sid.isEmpty {
                remoteServerId = sid
            } else if remoteServerId.isEmpty, let tried = triedServerId {
                remoteServerId = tried
            }
            if let name = json["name"] as? String, !name.isEmpty {
                remoteServerName = name
            }
            if let os = json["os"] as? String { remoteServerOS = os }

            if let token = json["token"] as? String {
                let key = remoteServerId.isEmpty ? remoteServerIP : remoteServerId
                var tokens = storage.loadTokens()
                tokens[key] = token
                if !remoteServerId.isEmpty {
                    tokens.removeValue(forKey: remoteServerIP)
                }
                storage.saveTokens(tokens)
            }

            showingPairingSheet = false
            pairingError = nil
            authStatus = .authenticated
            savePairedDevice()
            if let idx = pairedDevices.firstIndex(where: { $0.id == remoteServerId || $0.ip == remoteServerIP }) {
                pairedDevices[idx].isOnline = true
                remoteServerName = pairedDevices[idx].displayName
            }
            triedServerId = nil
            fallbackAuthQueue = []
            HapticManager.success()
            if autoJumpToInput { selectedTab = 1 }

        case "authsuccess":
            connectTimer?.cancel()
            connectTimer = nil
            if let sid = json["server_id"] as? String, !sid.isEmpty {
                if remoteServerId.isEmpty {
                    var tokens = storage.loadTokens()
                    if let ipToken = tokens.removeValue(forKey: remoteServerIP) {
                        tokens[sid] = ipToken
                        storage.saveTokens(tokens)
                    }
                }
                remoteServerId = sid
            } else if remoteServerId.isEmpty, let tried = triedServerId {
                remoteServerId = tried
            }
            if let name = json["name"] as? String, !name.isEmpty {
                remoteServerName = name
            }
            if let os = json["os"] as? String { remoteServerOS = os }

            authStatus = .authenticated
            savePairedDevice()
            if let idx = pairedDevices.firstIndex(where: { $0.id == remoteServerId || $0.ip == remoteServerIP }) {
                pairedDevices[idx].isOnline = true
                remoteServerName = pairedDevices[idx].displayName
            }
            triedServerId = nil
            fallbackAuthQueue = []
            HapticManager.success()
            if autoJumpToInput { selectedTab = 1 }

        case "authfailed":
            if triedServerId != nil {
                if let next = fallbackAuthQueue.first {
                    triedServerId = next.serverId
                    fallbackAuthQueue.removeFirst()
                    ws.send(WebSocketService.authMessage(deviceId: deviceId, token: next.token))
                } else {
                    triedServerId = nil
                    ws.send(WebSocketService.requestPairingMessage(deviceName: deviceName, deviceId: deviceId))
                }
                return
            }

            authStatus = .unauthenticated
            clearCurrentRemotePairing()
            HapticManager.error()
            disconnect()

        case "unpaired":
            clearCurrentRemotePairing()
            disconnect()

        case "portchanged":
            if let newPort = json["port"] as? Int, (1024...65535).contains(newPort) {
                let targetIP = remoteServerIP
                let targetId = remoteServerId
                if let idx = pairedDevices.firstIndex(where: {
                    (!targetId.isEmpty && $0.id == targetId) || $0.ip == targetIP
                }) {
                    pairedDevices[idx].port = newPort
                    storage.savePairedDevices(pairedDevices)
                }
                addSystemMessage("电脑端端口已切换至 \(newPort)，正在重新连接...")
                if !targetIP.isEmpty {
                    connect(to: targetIP, port: newPort)
                }
            }

        case "ack":
            if let msgId = json["msg_id"] as? String,
               let idx = messages.firstIndex(where: { $0.id == msgId }) {
                let ok = json["ok"] as? Bool ?? true
                messages[idx].status = ok ? .acked : .error
            }

        case "error":
            let errMsg = (json["message"] as? String) ?? "操作失败"
            if authStatus == .pairingRequired {
                pairingError = errMsg
                showingPairingSheet = true
                HapticManager.error()
            } else {
                addSystemMessage("服务端错误：\(errMsg)")
            }

        default:
            break
        }
    }

    // MARK: - Pairing

    func submitPairingCode(_ code: String) {
        pairingError = nil
        ws.send(WebSocketService.verifyPairingMessage(
            deviceId: deviceId, deviceName: deviceName, code: code))
        HapticManager.impact(.medium)
    }

    // MARK: - Paired Devices

    private func savePairedDevice() {
        guard !remoteServerIP.isEmpty else { return }
        let deviceId = remoteServerId.isEmpty ? remoteServerIP : remoteServerId
        let cleanName = stripParens(remoteServerName)

        let idx: Int?
        if !remoteServerId.isEmpty {
            idx = pairedDevices.firstIndex(where: { $0.id == remoteServerId })
                ?? pairedDevices.firstIndex(where: { $0.ip == remoteServerIP && $0.id == $0.ip })
        } else {
            idx = pairedDevices.firstIndex(where: { $0.ip == remoteServerIP })
                ?? pairedDevices.firstIndex(where: { $0.name == cleanName && !cleanName.isEmpty })
        }

        let existingAlias = idx.flatMap { pairedDevices[$0].alias }
        let device = DiscoveredDevice(
            id: deviceId,
            name: cleanName,
            ip: remoteServerIP,
            port: remoteServerPort,
            os: remoteServerOS.isEmpty ? nil : remoteServerOS,
            alias: existingAlias,
            discoveredAt: .now,
            isOnline: true
        )

        if let idx {
            pairedDevices[idx] = device
        } else {
            pairedDevices.insert(device, at: 0)
        }
        storage.savePairedDevices(pairedDevices)
    }

    private func clearCurrentRemotePairing() {
        let serverId = remoteServerId
        let ip = remoteServerIP
        pairedDevices.removeAll { device in
            (!serverId.isEmpty && device.id == serverId) ||
            (!ip.isEmpty && (device.id == ip || device.ip == ip))
        }
        storage.savePairedDevices(pairedDevices)
        var tokens = storage.loadTokens()
        if !serverId.isEmpty { tokens.removeValue(forKey: serverId) }
        if !ip.isEmpty { tokens.removeValue(forKey: ip) }
        storage.saveTokens(tokens)
    }

    func removePairedDevice(id: String) {
        let targetDevice = pairedDevices.first(where: { $0.id == id })
        var tokens = storage.loadTokens()
        let savedToken = tokens[id] ?? targetDevice.flatMap { tokens[$0.ip] }
        let isCurrent = connectionStatus == .connected &&
            (remoteServerId == id || remoteServerIP == id || (targetDevice != nil && remoteServerIP == targetDevice!.ip))

        pairedDevices.removeAll(where: { $0.id == id })
        storage.savePairedDevices(pairedDevices)
        tokens.removeValue(forKey: id)
        if let ip = targetDevice?.ip {
            tokens.removeValue(forKey: ip)
        }
        storage.saveTokens(tokens)

        if isCurrent {
            ws.send(WebSocketService.unpairMessage()) { [weak self] _ in
                self?.disconnect()
            }
        } else if let device = targetDevice, let savedToken {
            sendRemoteUnpair(ip: device.ip, port: device.port, deviceId: deviceId, token: savedToken)
        }
    }

    nonisolated private func sendRemoteUnpair(ip: String, port: Int, deviceId: String, token: String) {
        guard let url = URL(string: "wss://\(ip):\(port)") else { return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 2
        let session = URLSession(configuration: config, delegate: InsecureTaskDelegate(), delegateQueue: nil)
        let wsTask = session.webSocketTask(with: url)
        wsTask.resume()

        let authPayload = WebSocketService.authMessage(deviceId: deviceId, token: token)
        guard let authData = try? JSONSerialization.data(withJSONObject: authPayload),
              let authStr = String(data: authData, encoding: .utf8) else {
            wsTask.cancel()
            session.invalidateAndCancel()
            return
        }

        wsTask.send(.string(authStr)) { error in
            guard error == nil else {
                wsTask.cancel()
                session.invalidateAndCancel()
                return
            }
            wsTask.receive { result in
                if case .success(let message) = result {
                    let text: String? = switch message {
                    case .string(let s): s
                    case .data(let d): String(data: d, encoding: .utf8)
                    @unknown default: nil
                    }
                    if let text,
                       let data = text.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       (json["type"] as? String) == "authsuccess",
                       let unpairData = try? JSONSerialization.data(withJSONObject: WebSocketService.unpairMessage()),
                       let unpairStr = String(data: unpairData, encoding: .utf8) {
                        wsTask.send(.string(unpairStr)) { _ in
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) {
                                wsTask.cancel(with: .goingAway, reason: nil)
                                session.invalidateAndCancel()
                            }
                        }
                        return
                    }
                }
                wsTask.cancel()
                session.invalidateAndCancel()
            }
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            wsTask.cancel()
            session.invalidateAndCancel()
        }
    }

    // MARK: - Sending Text

    func sendText() {
        guard !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = inputText
        if sendDirectText(text) {
            inputText = ""
        }
    }

    @discardableResult
    func sendDirectText(_ text: String) -> Bool {
        guard connectionStatus == .connected, authStatus == .authenticated else { return false }
        guard !text.isEmpty else { return false }

        msgSeq += 1
        let msgId = "\(Int(Date().timeIntervalSince1970 * 1000))_\(msgSeq)"
        let message = Message(id: msgId, text: text, status: .sending)
        messages.append(message)

        ws.send(WebSocketService.sendMessage(content: text, method: injectionMethod, msgId: msgId))
        if let idx = messages.firstIndex(where: { $0.id == msgId }) {
            messages[idx].status = .sent
        }

        HapticManager.success()
        addCharCount(text.count)
        return true
    }

    // MARK: - Statistics

    func refreshDailyStats() {
        let today = Self.todayKey()
        if todayDate != today {
            todayDate = today
            todayChars = 0
            storage.todayDate = today
            storage.todayChars = 0
        }
        if !lastInputDate.isEmpty && lastInputDate != today {
            let days = Self.daysBetween(lastInputDate, today)
            if days > 1 && streakDays != 0 {
                streakDays = 0
                storage.streakDays = 0
            }
        }
    }

    var dailyAverageChars: Int {
        guard totalChars > 0 else { return 0 }
        let today = Self.todayKey()
        let start = firstInputDate.isEmpty ? today : firstInputDate
        let activeDays = max(1, Self.daysBetween(start, today) + 1)
        return totalChars / activeDays
    }

    private func addCharCount(_ count: Int) {
        let previousLevel = currentMilestone
        refreshDailyStats()
        updateStreak()
        if firstInputDate.isEmpty {
            firstInputDate = Self.todayKey()
            storage.firstInputDate = firstInputDate
        }
        totalChars += count
        todayChars += count
        storage.totalChars = totalChars
        storage.todayChars = todayChars

        let newLevel = currentMilestone
        if newLevel.threshold > previousLevel.threshold {
            newAchievement = newLevel
            showingAchievement = true
            HapticManager.celebrate()
        }
    }

    var currentMilestone: Milestone {
        Milestone.allCases.last { totalChars >= $0.threshold } ?? .newbie
    }

    var nextMilestone: Milestone? {
        Milestone.allCases.first { totalChars < $0.threshold }
    }

    var milestoneProgress: Double {
        guard let next = nextMilestone else { return 1.0 }
        let current = currentMilestone
        if current == next { return 0 }
        let range = Double(next.threshold - current.threshold)
        let progress = Double(totalChars - current.threshold) / range
        return min(max(progress, 0), 1.0)
    }

    private func updateStreak() {
        let today = Self.todayKey()
        if lastInputDate.isEmpty {
            streakDays = 1
        } else if lastInputDate != today {
            let days = Self.daysBetween(lastInputDate, today)
            if days == 1 {
                streakDays += 1
            } else if days > 1 {
                streakDays = 1
            }
        }
        lastInputDate = today
        storage.streakDays = streakDays
        storage.lastInputDate = lastInputDate
    }

    private static func daysBetween(_ fromKey: String, _ toKey: String) -> Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let d1 = formatter.date(from: fromKey),
              let d2 = formatter.date(from: toKey) else { return 0 }
        return Calendar.current.dateComponents([.day], from: d1, to: d2).day ?? 0
    }

    private static func todayKey() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func stripParens(_ name: String) -> String {
        if let range = name.range(of: " (") {
            return String(name[..<range.lowerBound])
        }
        if let range = name.range(of: "(") {
            return String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return name
    }

    // MARK: - System Messages

    private func addSystemMessage(_ text: String) {
        messages.append(Message(text: text, type: .system, status: .acked))
    }

    // MARK: - Update Check

    func checkForUpdate(silent: Bool = false) async {
        isCheckingUpdate = true
        do {
            let info = try await UpdateService.checkForUpdate()
            if !silent && info.skipped {
                updateInfo = UpdateInfo(
                    currentVersion: info.currentVersion,
                    latestVersion: info.latestVersion,
                    releaseNotes: info.releaseNotes,
                    repoUrl: info.repoUrl,
                    available: true,
                    skipped: false
                )
            } else {
                updateInfo = info
            }
        } catch {
            if !silent { updateInfo = nil }
        }
        isCheckingUpdate = false
    }

    func skipCurrentUpdate() {
        guard let info = updateInfo else { return }
        UpdateService.skipVersion(info.latestVersion)
        updateInfo = nil
    }

    // MARK: - Quick Phrases

    func addQuickPhrase(label: String, content: String) {
        quickPhrases.append(QuickPhrase(label: label, content: content))
        storage.saveQuickPhrases(quickPhrases)
    }

    func removeQuickPhrase(id: String) {
        quickPhrases.removeAll(where: { $0.id == id })
        storage.saveQuickPhrases(quickPhrases)
    }

    func updateQuickPhrase(id: String, label: String, content: String) {
        if let idx = quickPhrases.firstIndex(where: { $0.id == id }) {
            quickPhrases[idx].label = label
            quickPhrases[idx].content = content
            storage.saveQuickPhrases(quickPhrases)
        }
    }

    // MARK: - Device Alias

    func renamePairedDevice(id: String, alias: String) {
        if let idx = pairedDevices.firstIndex(where: { $0.id == id }) {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            pairedDevices[idx].alias = trimmed.isEmpty ? nil : trimmed
            storage.savePairedDevices(pairedDevices)
            if remoteServerId == id || remoteServerIP == id {
                remoteServerName = pairedDevices[idx].displayName
            }
        }
    }

    // MARK: - App Lifecycle

    func onAppResume() {
        refreshDailyStats()
        if let ip = lastConnectedIP, connectionStatus == .disconnected {
            connect(to: ip, port: lastConnectedPort)
        }
    }

    func onAppBackground() {
        if connectionStatus == .connected || connectionStatus == .connecting {
            connectTimer?.cancel()
            connectTimer = nil
            ws.disconnect()
            connectionStatus = .disconnected
            authStatus = .unauthenticated
            addSystemMessage("已断开连接（进入后台）")
        }
    }
}
