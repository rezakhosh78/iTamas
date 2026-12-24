import Foundation

enum VoBLEDiagnosticErrorCategory: String, Codable, Sendable {
    case none, bluetooth, authentication, control, pcm, audio, timeout, unknown

    static func classify(_ message: String?) -> Self {
        guard let value = message?.lowercased(), !value.isEmpty else { return .none }
        if (value.contains("authentication") || value.contains("\u{8ba4}\u{8bc1}")) || value.contains("auth") || value.contains("key") { return .authentication }
        if value.contains("pcm") || (value.contains("media") || value.contains("\u{5a92}\u{4f53}")) { return .pcm }
        if (value.contains("audio") || value.contains("\u{97f3}\u{9891}")) || value.contains("audio") { return .audio }
        if (value.contains("timeout") || value.contains("\u{8d85}\u{65f6}")) || value.contains("timeout") { return .timeout }
        if value.contains("control") || (value.contains("command") || value.contains("\u{547d}\u{4ee4}")) { return .control }
        if (value.contains("bluetooth") || value.contains("\u{84dd}\u{7259}")) || value.contains("bluetooth") { return .bluetooth }
        return .unknown
    }
}

struct VoBLEDiagnosticsSnapshot: Equatable, Sendable {
    let selectedMode: String
    let connection: String
    let peerAuthenticated: Bool
    let agentType: String
    let pcmReady: Bool
    let codec: String
    let queuedFrames: Int
    let droppedFrames: Int
    let jitterFrames: Int
    let lastError: VoBLEDiagnosticErrorCategory

    var sanitizedFields: [String: String] {
        [
            "mode": selectedMode,
            "connection": connection,
            "peer_authenticated": String(peerAuthenticated),
            "agent_type": agentType,
            "pcm_ready": String(pcmReady),
            "codec": codec,
            "queued_frames": String(queuedFrames),
            "dropped_frames": String(droppedFrames),
            "jitter_frames": String(jitterFrames),
            "last_error": lastError.rawValue,
        ]
    }

    static func sanitize(_ values: [String: String]) -> [String: String] {
        let forbidden = ["number", "phone", "secret", "nonce", "tag", "payload", "key"]
        return values.filter { key, _ in
            !forbidden.contains(where: { key.lowercased().contains($0) })
        }.mapValues { value in String(value.prefix(96)) }
    }
}

struct VoBLERecoveryPolicy: Equatable, Sendable {
    let identity: VoBLEMediaSessionIdentity
    let deadline: Date

    init(identity: VoBLEMediaSessionIdentity, disconnectedAt: Date, grace: TimeInterval = 3) {
        self.identity = identity
        deadline = disconnectedAt.addingTimeInterval(grace)
    }

    func accepts(_ candidate: VoBLEMediaSessionIdentity, at date: Date) -> Bool {
        candidate == identity && date.timeIntervalSinceReferenceDate <= deadline.timeIntervalSinceReferenceDate
    }
}
