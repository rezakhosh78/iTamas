import Combine
import CryptoKit
import Foundation
import UIKit

enum RemoteRelayError: LocalizedError {
    case notConfigured
    case notConnected
    case androidOffline
    case timeout
    case invalidResponse
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Remote server is not configured"
        case .notConnected: return "Not connected to remote server"
        case .androidOffline: return "Android phone is offline on remote server"
        case .timeout: return "Remote server command timed out"
        case .invalidResponse: return "Invalid remote server response"
        case .serverError(let msg): return msg
        }
    }
}

/// Zero-dependency WebSocket + AES-256-GCM E2EE Remote Relay client for iOS.
/// Bridges SMS, metrics, and remote controls over the internet as a fallback or replacement for VoBLE.
@MainActor
final class RemoteRelayController: ObservableObject {
    private static let enabledKey = "itamas.remote_relay.enabled"
    private static let serverURLKey = "itamas.remote_relay.server_url"
    private static let roomIDKey = "itamas.remote_relay.room_id"
    private static let secretKey = "itamas.remote_relay.secret"
    private static let authTokenKey = "itamas.remote_relay.auth_token"

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Self.serverURLKey) }
    }
    @Published var roomID: String {
        didSet { UserDefaults.standard.set(roomID, forKey: Self.roomIDKey) }
    }
    @Published var secret: String {
        didSet { UserDefaults.standard.set(secret, forKey: Self.secretKey) }
    }
    @Published var authToken: String {
        didSet { UserDefaults.standard.set(authToken, forKey: Self.authTokenKey) }
    }

    @Published private(set) var isConnected = false
    @Published private(set) var androidOnline = false
    @Published private(set) var lastError: String?
    @Published private(set) var deviceInformation: AndroidAgentMetadata?

    var onSMS: ((VoBLEAndroidSMS, String?) -> Void)?
    var onMetricsUpdated: (() -> Void)?
    var onConnectionChanged: (() -> Void)?

    private var socketTask: URLSessionWebSocketTask?
    private var loopTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var pending: [String: (CheckedContinuation<(ok: Bool, code: String, detail: String), Error>, Task<Void, Never>)] = [:]

    var isReadyForCommands: Bool {
        enabled && isConnected && androidOnline
    }

    var statusTextEN: String {
        guard enabled else { return "Disabled" }
        if isConnected && androidOnline { return "Connected · Android online" }
        if isConnected { return "Connected · waiting for Android" }
        if !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Connecting…" }
        return "Not configured"
    }

    var statusTextFA: String {
        guard enabled else { return "غیرفعال" }
        if isConnected && androidOnline { return "متصل · اندروید آنلاین است" }
        if isConnected { return "متصل به سرور · در انتظار اندروید" }
        if !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "در حال اتصال…" }
        return "تنظیم نشده"
    }

    init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        serverURL = d.string(forKey: Self.serverURLKey) ?? ""
        roomID = d.string(forKey: Self.roomIDKey) ?? ""
        secret = d.string(forKey: Self.secretKey) ?? ""
        authToken = d.string(forKey: Self.authTokenKey) ?? ""
    }

    func startIfEnabled() {
        guard enabled else { stop(); return }
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !roomID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        if loopTask != nil { return }
        lastError = nil
        loopTask = Task { @MainActor [weak self] in
            await self?.runConnectionLoop()
        }
    }

    func restart() {
        stop()
        startIfEnabled()
    }

    func stop() {
        loopTask?.cancel(); loopTask = nil
        pingTask?.cancel(); pingTask = nil
        socketTask?.cancel(with: .normalClosure, reason: nil)
        socketTask = nil
        let wasConnected = isConnected || androidOnline
        isConnected = false
        androidOnline = false
        failAllPending(RemoteRelayError.notConnected)
        if wasConnected { onConnectionChanged?() }
    }

    func applyConfig(enabled: Bool, url: String, room: String, secret: String, token: String) {
        var cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanURL.hasSuffix("/") { cleanURL.removeLast() }
        self.serverURL = cleanURL
        self.roomID = room.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.authToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled
        if enabled && !cleanURL.isEmpty {
            restart()
        } else {
            stop()
        }
    }

    @discardableResult
    func importFromShareURI(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let items = components.queryItems else { return false }
        let map = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name, val)
        })
        guard let u = map["url"], !u.isEmpty,
              let r = map["room"], !r.isEmpty,
              let s = map["secret"], !s.isEmpty else { return false }
        applyConfig(enabled: true, url: u, room: r, secret: s, token: map["token"] ?? "")
        return true
    }

    func sendCommand(
        _ command: String,
        callID: String = "",
        generation: UInt64 = 0,
        body: [String: Any] = [:],
        timeout: TimeInterval = 22
    ) async throws -> (ok: Bool, code: String, detail: String) {
        guard enabled else { throw RemoteRelayError.notConfigured }
        guard isConnected, let socket = socketTask else { throw RemoteRelayError.notConnected }
        guard androidOnline || command == "ping" else { throw RemoteRelayError.androidOffline }

        let reqID = UUID().uuidString
        let envelope: [String: Any] = [
            "type": "request",
            "request_id": reqID,
            "command": command,
            "call_id": callID,
            "generation": generation,
            "body": body,
            "ts": Int(Date().timeIntervalSince1970 * 1000)
        ]
        let encryptedText = try encryptJSON(envelope)

        return try await withCheckedThrowingContinuation { continuation in
            let timerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, let entry = self.pending.removeValue(forKey: reqID) else { return }
                entry.0.resume(throwing: RemoteRelayError.timeout)
            }
            pending[reqID] = (continuation, timerTask)
            socket.send(.string(encryptedText)) { [weak self] error in
                if let error {
                    Task { @MainActor [weak self] in
                        if let entry = self?.pending.removeValue(forKey: reqID) {
                            entry.1.cancel()
                            entry.0.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    func refreshDeviceInformation() async {
        guard isReadyForCommands else { return }
        do {
            let reply = try await sendCommand("device_info", timeout: 10)
            guard reply.ok, let data = reply.detail.data(using: .utf8) else { return }
            applyDecodedMetadata(from: data)
        } catch {
            // Keep existing metadata on transient failure
        }
    }

    private func buildWebSocketURL() -> URL? {
        var raw = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.hasPrefix("https://") { raw = "wss://" + raw.dropFirst(8) }
        else if raw.hasPrefix("http://") { raw = "ws://" + raw.dropFirst(7) }
        else if !raw.hasPrefix("ws://") && !raw.hasPrefix("wss://") { raw = "wss://" + raw }

        guard var comps = URLComponents(string: raw) else { return nil }
        if comps.path.isEmpty || comps.path == "/" { comps.path = "/ws" }
        var queryItems = [
            URLQueryItem(name: "room", value: roomID.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "role", value: "ios")
        ]
        let tok = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty { queryItems.append(URLQueryItem(name: "token", value: tok)) }
        comps.queryItems = queryItems
        return comps.url
    }

    private func runConnectionLoop() async {
        var backoff: Double = 2.0
        while !Task.isCancelled && enabled {
            guard let wsURL = buildWebSocketURL() else {
                lastError = "Invalid server URL"
                break
            }
            let task = URLSession.shared.webSocketTask(with: wsURL)
            socketTask = task
            task.resume()

            isConnected = true
            lastError = nil
            onConnectionChanged?()

            pingTask?.cancel()
            pingTask = Task { @MainActor [weak self, weak task] in
                while !Task.isCancelled, let self, let task, self.socketTask === task {
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled, self.socketTask === task else { return }
                    task.sendPing { [weak self] err in
                        if let err {
                            Task { @MainActor [weak self] in
                                self?.lastError = err.localizedDescription
                            }
                        }
                    }
                }
            }

            do {
                while !Task.isCancelled && enabled && socketTask === task {
                    let message = try await task.receive()
                    backoff = 2.0
                    switch message {
                    case .string(let text):
                        handleIncomingText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            handleIncomingText(text)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled && enabled {
                    lastError = error.localizedDescription
                }
            }

            pingTask?.cancel(); pingTask = nil
            task.cancel(with: .goingAway, reason: nil)
            if socketTask === task { socketTask = nil }
            isConnected = false
            androidOnline = false
            failAllPending(RemoteRelayError.notConnected)
            onConnectionChanged?()

            guard !Task.isCancelled && enabled else { break }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(15.0, backoff * 2.0)
        }
        loopTask = nil
    }

    private func handleIncomingText(_ text: String) {
        guard let rawData = text.data(using: .utf8),
              let wrapper = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else { return }

        if let ev = wrapper["relay_event"] as? String {
            if ev == "peer_status" {
                let online = wrapper["android_online"] as? Bool ?? false
                let changed = androidOnline != online
                androidOnline = online
                if changed { onConnectionChanged?() }
                if online {
                    Task { await refreshDeviceInformation() }
                }
            } else if ev == "peer_offline" {
                if androidOnline {
                    androidOnline = false
                    onConnectionChanged?()
                }
            }
            return
        }
        if wrapper["relay_pong"] != nil { return }
        guard wrapper["v"] as? String == "e2ee",
              let ivB64 = wrapper["iv"] as? String,
              let ctB64 = wrapper["ct"] as? String,
              let envelope = try? decryptJSON(ivB64: ivB64, ctB64: ctB64) else { return }

        let kind = envelope["type"] as? String ?? ""
        if kind == "response", let reqID = envelope["request_id"] as? String {
            if let entry = pending.removeValue(forKey: reqID) {
                entry.1.cancel()
                let ok = envelope["ok"] as? Bool ?? false
                let code = envelope["code"] as? String ?? ""
                let detail = envelope["detail"] as? String ?? ""
                entry.0.resume(returning: (ok, code, detail))
            }
            return
        }

        if kind == "event" {
            let cmd = envelope["command"] as? String ?? ""
            let body = envelope["body"] as? [String: Any] ?? [:]
            if cmd == "metrics_update" {
                if let data = try? JSONSerialization.data(withJSONObject: body) {
                    applyDecodedMetadata(from: data)
                }
            } else if cmd == "sms_event" {
                let sms = VoBLEAndroidSMS(
                    sender: body["sender"] as? String ?? "",
                    content: body["content"] as? String ?? "",
                    timestamp: body["timestamp"] as? String ?? "",
                    deliveryID: body["delivery_id"] as? String ?? "",
                    simSlot: body["sim_slot"] as? String ?? ""
                )
                onSMS?(sms, deviceInformation?.agentID)
            }
        }
    }

    private func applyDecodedMetadata(from data: Data) {
        if let rawObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let agentID = rawObj["agent_id"] as? String, !agentID.isEmpty {
            if let current = deviceInformation,
               let merged = try? AndroidAgentMetadata.mergingMetrics(data, expectedID: agentID, into: current) {
                deviceInformation = merged
                onMetricsUpdated?()
                return
            }
            if let decoded = try? AndroidAgentMetadata.decode(data, expectedID: agentID) {
                deviceInformation = decoded
                onMetricsUpdated?()
            }
        }
    }

    private func derivedKey() -> SymmetricKey {
        let material = Data("\(secret.trimmingCharacters(in: .whitespacesAndNewlines)):itamas-relay-v1".utf8)
        let hash = SHA256.hash(data: material)
        return SymmetricKey(data: hash)
    }

    private func encryptJSON(_ object: [String: Any]) throws -> String {
        let plain = try JSONSerialization.data(withJSONObject: object)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plain, using: derivedKey(), nonce: nonce)
        let combinedCT = sealed.ciphertext + sealed.tag
        let wrapper: [String: Any] = [
            "v": "e2ee",
            "iv": Data(nonce).base64EncodedString(),
            "ct": combinedCT.base64EncodedString()
        ]
        let out = try JSONSerialization.data(withJSONObject: wrapper)
        guard let str = String(data: out, encoding: .utf8) else { throw RemoteRelayError.invalidResponse }
        return str
    }

    private func decryptJSON(ivB64: String, ctB64: String) throws -> [String: Any] {
        guard let ivData = Data(base64Encoded: ivB64),
              let ctAndTag = Data(base64Encoded: ctB64),
              ctAndTag.count >= 16 else { throw RemoteRelayError.invalidResponse }
        let nonce = try AES.GCM.Nonce(data: ivData)
        let ct = Data(ctAndTag.dropLast(16))
        let tag = Data(ctAndTag.suffix(16))
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        let plain = try AES.GCM.open(box, using: derivedKey())
        guard let obj = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw RemoteRelayError.invalidResponse
        }
        return obj
    }

    private func failAllPending(_ error: Error) {
        let all = pending
        pending.removeAll()
        for (_, entry) in all {
            entry.1.cancel()
            entry.0.resume(throwing: error)
        }
    }
}
