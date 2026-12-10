import Foundation

enum AgentVerboseTraceStage: String, Codable, Sendable {
    case request
    case route
    case response
    case event
    case failure
}

struct AgentVerboseTraceContext: Sendable {
    let id: String
    let method: String
    let path: String
    let startedAt: Date
    let category: String
}

struct AgentVerboseTraceEntry: Codable, Identifiable, Sendable {
    let id: UUID
    let traceID: String
    let timestamp: Date
    let stage: AgentVerboseTraceStage
    let method: String
    let path: String
    let detail: String
    let elapsedMilliseconds: Int?
    let source: String?
    let category: String?
    let fields: [String: String]?
}

extension AgentVerboseTraceEntry {
    var sanitized: AgentVerboseTraceEntry {
        func clean(_ text: String) -> String {
            text.replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression)
        }
        return AgentVerboseTraceEntry(id: id, traceID: clean(traceID), timestamp: timestamp,
            stage: stage, method: clean(method), path: clean(path), detail: clean(detail),
            elapsedMilliseconds: elapsedMilliseconds, source: source.map(clean),
            category: category.map(clean), fields: fields?.mapValues(clean))
    }
}

struct AgentVerboseRemoteEvent: Sendable {
    let sequence: UInt64
    let timestamp: String
    let category: String
    let direction: String
    let summary: String
    let payload: String
    let fields: [String: String]
}

actor AgentVerboseTraceRecorder {
    static let preferenceKey = "agent_verbose_trace_enabled"
    static let shared = AgentVerboseTraceRecorder(
        initiallyEnabled: (UserDefaults.standard.object(forKey: preferenceKey) as? Bool) ?? false,
        maxEntries: 1_200,
        persistenceURL: defaultPersistenceURL()
    )

    private var enabled: Bool
    private let maxEntries: Int
    private let persistenceURL: URL?
    private var entries: [AgentVerboseTraceEntry]
    private var lastPersistedAt: Date = .distantPast
    private var hasUnpersistedChanges = false

    init(initiallyEnabled: Bool, maxEntries: Int, persistenceURL: URL?) {
        enabled = initiallyEnabled
        self.maxEntries = max(1, maxEntries)
        self.persistenceURL = persistenceURL
        let loaded = Self.load(from: persistenceURL)
        entries = loaded.count > self.maxEntries
            ? Array(loaded.suffix(self.maxEntries))
            : loaded
    }

    func isEnabled() -> Bool { enabled }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if persistenceURL != nil {
            UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        }
        if !enabled && hasUnpersistedChanges {
            persist(force: true)
        }
    }

    func begin(method: String, path: String, bodyBytes: Int, category: String = "http") -> AgentVerboseTraceContext? {
        guard enabled else { return nil }
        let context = AgentVerboseTraceContext(
            id: String(UUID().uuidString.prefix(8)).lowercased(),
            method: method.uppercased(),
            path: path,
            startedAt: Date(), category: category
        )
        append(
            context,
            stage: .request,
            detail: bodyBytes > 0 ? "Initiate a request · body \(bodyBytes) B" : "Initiate a request"
        )
        return context
    }

    func recordRoute(_ context: AgentVerboseTraceContext, route: String, attempt: Int, error: String? = nil) {
        guard enabled else { return }
        var detail = "The First  \(attempt) The Second Attempt  \(route)"
        if let error, !error.isEmpty { detail += " · \(error)" }
        append(context, stage: .route, detail: detail)
    }

    func finish(_ context: AgentVerboseTraceContext, statusCode: Int, responseBytes: Int) {
        guard enabled else { return }
        append(
            context,
            stage: .response,
            detail: "HTTP \(statusCode) · response \(responseBytes) B",
            elapsedMilliseconds: elapsed(from: context)
        )
        persist()
    }

    private static let criticalFlushPhases: Set<String> = [
        "dial", "dial_reply", "generation_sync", "activated", "deactivated",
        "finish", "end_intent", "engine_ready", "engine_failed", "engine_restart",
        "route_changed", "audio_release", "lifecycle_terminal", "router_terminal",
        "call_state", "outgoing_watchdog", "schedule_playback", "launch"
    ]

    static func installUncaughtExceptionLogger() {
        guard let url = uncaughtExceptionLogURL() else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        iTamasObjCGuard.installUncaughtExceptionLogger(atPath: url.path)
    }

    private static func uncaughtExceptionLogURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("iTamas", isDirectory: true)
            .appendingPathComponent("last-uncaught-exception.txt")
    }

    func fail(_ context: AgentVerboseTraceContext, error: String) {
        guard enabled else { return }
        append(
            context,
            stage: .failure,
            detail: Self.redact(error),
            elapsedMilliseconds: elapsed(from: context)
        )
        persist(force: true)
    }

    func recordEvent(
        source: String,
        category: String,
        phase: String,
        title: String,
        detail: String = "",
        fields: [String: String] = [:],
        isFailure: Bool = false
    ) {
        guard enabled else { return }
        let traceID = fields["trace_id"] ?? fields["command_id"].map { String($0.prefix(8)) }
        appendSanitized(
            AgentVerboseTraceEntry(
                id: UUID(),
                traceID: traceID ?? "--------",
                timestamp: Date(),
                stage: isFailure ? .failure : .event,
                method: phase.uppercased(),
                path: title,
                detail: Self.withoutCjk(detail),
                elapsedMilliseconds: nil,
                source: source.uppercased(),
                category: category,
                fields: fields
            )
        )
        trimIfNeeded()
        let normalizedPhase = phase.lowercased()
        let immediateFlush = isFailure
            || category == "callkit" || category == "callkit-audio" || category == "call"
            || Self.criticalFlushPhases.contains(normalizedPhase)
        persist(force: immediateFlush)
    }

    /// Retain a bounded, non-identifying startup timeline only when Debug Mode is enabled.
    func recordAudioStartup(phase: String, elapsedMilliseconds: Int? = nil,
                            rollbackReason: LocalCallAudioRollbackReason? = nil) {
        guard enabled else { return }
        let allowed: Set<String> = ["answer_observed", "phone_start", "engine_ready",
                                    "agent_register", "agent_ready", "pcm_ready",
                                    "first_downlink", "stopped", "failed", "rollback"]
        guard allowed.contains(phase) else { return }
        var fields = ["phase": phase]
        if phase == "rollback", let rollbackReason { fields["reason"] = rollbackReason.rawValue }
        appendSanitized(AgentVerboseTraceEntry(
            id: UUID(), traceID: "--------", timestamp: Date(),
            stage: phase == "failed" ? .failure : .event,
            method: "AUDIO", path: "Call Audio Startup", detail: "",
            elapsedMilliseconds: elapsedMilliseconds.map { max(0, $0) },
            source: "APP", category: "call-audio", fields: fields
        ))
        trimIfNeeded()
        persist(force: true)
    }

    func snapshot() -> [AgentVerboseTraceEntry] { entries }

    func recordFailure(category: String, phase: String, error: Error,
                       file: String = #fileID, function: String = #function, line: Int = #line) {
        guard enabled else { return }
        var fields = ["phase": phase, "file": file, "function": function, "line": String(line)]
        var current: NSError? = error as NSError
        var seen = Set<ObjectIdentifier>()
        for depth in 0..<4 {
            guard let value = current, seen.insert(ObjectIdentifier(value)).inserted else { break }
            let prefix = depth == 0 ? "error" : "underlying_\(depth)"
            fields["\(prefix)_domain"] = value.domain
            fields["\(prefix)_code"] = String(value.code)
            fields["\(prefix)_message"] = Self.redact(value.localizedDescription)
            if let reason = value.localizedFailureReason { fields["\(prefix)_reason"] = Self.redact(reason) }
            if let recovery = value.localizedRecoverySuggestion { fields["\(prefix)_recovery"] = Self.redact(recovery) }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        recordEvent(source: "APP", category: category, phase: phase,
                    title: "Connection error", detail: Self.redact(error.localizedDescription), fields: fields, isFailure: true)
    }

    private static func withoutCjk(_ value: String) -> String {
        value.replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression)
    }

    private static func redact(_ text: String) -> String {
        var value = String(text.prefix(1500))
        for pattern in ["https?://[^\\s]+", "(?i)(token|secret|password|authorization)[=:]\\s*[^\\s]+",
                        "[A-Za-z0-9_+/-]{32,}={0,2}", "\\+?[0-9]{11,15}"] {
            value = value.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
        }
        return Self.withoutCjk(value)
    }

    func clear() {
        entries.removeAll(keepingCapacity: true)
        persist()
    }

    func exportText(agentEvents: [AgentVerboseRemoteEvent]) -> String {
        var lines = [
            "iTamas Agent Verbose Trace",
            "app_version=\(AppInformation.version)",
            "exported_at=\(Self.iso8601.string(from: Date()))",
            "verbose_enabled=\(enabled)",
            "local_entries=\(entries.count) agent_events=\(agentEvents.count)",
            ""
        ]
        if let crashURL = Self.uncaughtExceptionLogURL(),
           let crashText = try? String(contentsOf: crashURL, encoding: .utf8),
           !crashText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("--- LAST UNCAUGHT EXCEPTION ---")
            lines.append(Self.redact(crashText))
            lines.append("--- END UNCAUGHT EXCEPTION ---")
            lines.append("")
        }
        for entry in entries {
            let elapsed = entry.elapsedMilliseconds.map { " duration_ms=\($0)" } ?? ""
            let fields = (entry.fields ?? [:])
                .filter { $0.key != "trace_id" }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
            lines.append(
                "\(Self.iso8601.string(from: entry.timestamp)) [\(entry.source ?? "APP")] " +
                "trace=\(entry.traceID) stage=\(entry.stage.rawValue) " +
                "\(entry.method) \(entry.path)\(elapsed) \(fields) \(entry.detail)"
            )
        }
        for event in agentEvents {
            let trace = event.fields["trace_id"].map { " trace=\($0)" } ?? ""
            let fields = event.fields
                .filter { $0.key != "trace_id" }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
            lines.append(
                "\(event.timestamp) [AGENT] seq=\(event.sequence)\(trace) " +
                "\(event.category)/\(event.direction) \(event.summary) \(fields)"
            )
            if !event.payload.isEmpty { lines.append(event.payload) }
        }
        return Self.withoutCjk(lines.joined(separator: "\n"))
    }

    private func append(
        _ context: AgentVerboseTraceContext,
        stage: AgentVerboseTraceStage,
        detail: String,
        elapsedMilliseconds: Int? = nil
    ) {
        appendSanitized(
            AgentVerboseTraceEntry(
                id: UUID(),
                traceID: context.id,
                timestamp: Date(),
                stage: stage,
                method: context.method,
                path: context.path,
                detail: Self.withoutCjk(detail),
                elapsedMilliseconds: elapsedMilliseconds,
                source: nil,
                category: context.category,
                fields: nil
            )
        )
        trimIfNeeded()
    }

    private func elapsed(from context: AgentVerboseTraceContext) -> Int {
        max(0, Int(Date().timeIntervalSince(context.startedAt) * 1_000))
    }

    private func appendSanitized(_ entry: AgentVerboseTraceEntry) {
        entries.append(entry.sanitized)
    }

    private func trimIfNeeded() {
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    private func persist(force: Bool = false) {
        guard let persistenceURL else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastPersistedAt) < 2.0 {
            hasUnpersistedChanges = true
            return
        }
        hasUnpersistedChanges = false
        lastPersistedAt = now
        do {
            try FileManager.default.createDirectory(
                at: persistenceURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(entries).write(to: persistenceURL, options: .atomic)
        } catch {
            // Verbose tracing must never block the command it is observing.
        }
    }

    private static func load(from url: URL?) -> [AgentVerboseTraceEntry] {
        guard let url,
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([AgentVerboseTraceEntry].self, from: data) else {
            return []
        }
        return decoded.map { $0.sanitized }
    }

    private static func defaultPersistenceURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("iTamas", isDirectory: true)
            .appendingPathComponent("agent-verbose-trace.json")
    }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
