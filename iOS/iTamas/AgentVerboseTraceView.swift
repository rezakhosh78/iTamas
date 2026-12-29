import SwiftUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers

private struct AgentVerboseShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct AgentVerboseShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.sourceRect = CGRect(x: controller.view.bounds.midX,
                                        y: controller.view.bounds.midY,
                                        width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct AgentVerboseTextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

enum AgentVerboseTraceFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case failures = "Error"
    case calls = "Calls"
    case relay = "Relay / Cloud"
    case vowlan = "VoWLAN"
    case voble = "VoBLE"
    case sms = "Messages"
    case network = "Android Network"

    var id: String { rawValue }

    func matches(source: String, category: String, isFailure: Bool) -> Bool {
        let category = category.lowercased()
        switch self {
        case .all: return true
        case .failures: return isFailure
        case .calls:
            return ["voice", "cloud-call", "cloud-call-control", "cloud-call-audio",
                    "cloud-media-health", "relay", "voble", "call-audio",
                    "callkit-audio", "call_transport"].contains(category)
        case .relay:
            return source == "RELAY" || category == "relay" || category.hasPrefix("cloud")
        case .vowlan: return ["vowlan", "call-audio"].contains(category)
        case .voble: return ["voble", "bluetooth"].contains(category)
        case .sms: return category == "sms"
        case .network: return category == "network"
        }
    }
}

private struct AgentVerboseTimelineItem: Identifiable, Equatable {
    let id: String
    let timestamp: Date
    let source: String
    let category: String
    let traceID: String?
    let title: String
    let detail: String
    let isFailure: Bool

    var systemImage: String {
        if isFailure { return "exclamationmark.triangle.fill" }
        switch category.lowercased() {
        case "vowlan": return "wifi"
        case "voble", "bluetooth": return "antenna.radiowaves.left.and.right"
        case "sms": return "message.fill"
        case "network": return "antenna.radiowaves.left.and.right"
        case "http": return "arrow.left.arrow.right"
        case "voice", "cloud-call", "cloud-call-control": return "waveform"
        case "relay": return "network"
        default: return source == "APP" ? "iphone" : "cpu"
        }
    }

    var tint: Color {
        if isFailure { return .red }
        switch category.lowercased() {
        case "vowlan": return .green
        case "voble", "bluetooth": return .cyan
        case "sms": return .green
        case "network": return .orange
        case "voice", "cloud-call", "cloud-call-control": return .purple
        case "relay": return .indigo
        case "http": return .blue
        default: return .secondary
        }
    }
}

@MainActor
final class AgentVerboseTraceViewModel: ObservableObject {
    @Published var enabled = false
    @Published var localEntries: [AgentVerboseTraceEntry] = []
    @Published var agentEvents: [ModuleDebugEvent] = []
    @Published var agentState = L10n.t("Native Log Only")
    @Published private(set) var readingAgent = false
    @Published var errorMessage: String?
    @Published var exportText = L10n.t("iTamas Agent Verbose Trace\n")

    private let api: iTamasAPI?
    private let recorder: AgentVerboseTraceRecorder
    private var lastSequence: UInt64 = 0
    private var clearGeneration = 0

    init(api: iTamasAPI?, recorder: AgentVerboseTraceRecorder = .shared) {
        self.api = api; self.recorder = recorder
    }

    var canReadAgent: Bool { api != nil && !readingAgent }

    func run() async {
        enabled = await recorder.isEnabled()
        await refresh()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(enabled ? 1 : 2)) }
            catch { return }
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        Task {
            await recorder.setEnabled(value)
            await refresh()
        }
    }

    func refresh() async {
        localEntries = await recorder.snapshot()
        await rebuildExport()
    }

    // Remote reads are opt-in, not a one-second HTTP/Relay polling loop.
    func readAgent() async {
        guard let api, !readingAgent else { return }
        readingAgent = true
        defer { readingAgent = false }
        let generation = clearGeneration
        do {
            let snapshot = try await api.moduleDebug(after: lastSequence, limit: 600)
            guard generation == clearGeneration else { return }
            merge(snapshot.events)
            lastSequence = max(lastSequence, snapshot.debug.latestSequence)
            agentState = L10n.t("Agent \(snapshot.agent.version) · seq \(snapshot.debug.latestSequence)")
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == clearGeneration else { return }
            agentState = L10n.t("Agent is not available")
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func clear() async {
        clearGeneration &+= 1
        await recorder.clear()
        localEntries = []
        agentEvents = []
        lastSequence = 0
        agentState = L10n.t("Local log cleared (no Android log modified)")
        errorMessage = nil
        await refresh()
    }

    /// Materialize the export outside SwiftUI's FileDocument machinery. The
    /// share sheet only needs a stable file URL and cannot race the once-per-second
    /// trace refresh.
    func writeExportFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("iTamas-Verbose-\(Int(Date().timeIntervalSince1970)).txt")
        try Data(exportText.utf8).write(to: url, options: .atomic)
        return url
    }

    fileprivate var timeline: [AgentVerboseTimelineItem] {
        let local = localEntries.map { entry in
            let fields = (entry.fields ?? [:])
                .filter { $0.key != "trace_id" }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " · ")
            let detail = [fields, entry.detail]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            return AgentVerboseTimelineItem(
                id: "app-\(entry.id.uuidString)",
                timestamp: entry.timestamp,
                source: entry.source ?? "APP",
                category: entry.category ?? "http",
                traceID: entry.traceID == "--------" ? nil : entry.traceID,
                title: L10n.t("\(entry.method) \(entry.path)"),
                detail: entry.elapsedMilliseconds.map { L10n.t("\(detail) · \($0) ms") } ?? detail,
                isFailure: entry.stage == .failure
            )
        }
        let remote = agentEvents.compactMap { event -> AgentVerboseTimelineItem? in
            if event.category == "http", event.summary.hasPrefix(L10n.t("GET /api/debug")) { return nil }
            let fields = event.fields ?? [:]
            let fieldText = fields
                .filter { $0.key != "trace_id" }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " · ")
            let parts = [event.direction, fieldText, event.payload]
                .compactMap { value -> String? in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }
            let statusFailure = Int(fields["status"] ?? "").map { $0 >= 400 } ?? false
            return AgentVerboseTimelineItem(
                id: "agent-\(event.sequence)",
                timestamp: Self.parse(event.timestamp),
                source: "AGENT",
                category: event.category,
                traceID: fields["trace_id"],
                title: event.summary,
                detail: parts.joined(separator: "\n"),
                isFailure: event.direction == "error" || statusFailure
            )
        }
        return (local + remote).sorted {
            if $0.timestamp == $1.timestamp { return $0.id < $1.id }
            return $0.timestamp < $1.timestamp
        }
    }

    private func merge(_ newEvents: [ModuleDebugEvent]) {
        let known = Set(agentEvents.map(\.sequence))
        agentEvents.append(contentsOf: newEvents.filter { !known.contains($0.sequence) })
        if agentEvents.count > 2_000 { agentEvents.removeFirst(agentEvents.count - 2_000) }
    }

    private func rebuildExport() async {
        let remote = agentEvents.map {
            AgentVerboseRemoteEvent(
                sequence: $0.sequence,
                timestamp: $0.timestamp,
                category: $0.category,
                direction: $0.direction ?? "",
                summary: $0.summary,
                payload: $0.payload ?? "",
                fields: $0.fields ?? [:]
            )
        }
        exportText = await recorder.exportText(agentEvents: remote)
    }

    private static func parse(_ value: String) -> Date {
        if let date = fractionalFormatter.date(from: value) { return date }
        return wholeFormatter.date(from: value) ?? .distantPast
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let wholeFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

struct AgentVerboseTraceView: View {
    @AppStorage("voble.lastPlayback.v1") private var lastPlayback = ""
    @Environment(\.locale) private var presentationLocale
    @EnvironmentObject private var appModel: AppModel
    @State private var authorizationStatus: UNAuthorizationStatus?
    @State private var crashLog = ""
    @State private var confirmCrashDeletion = false
    @State private var deletingCrashReports = false

    private var notificationStatus: String {
        guard let status = authorizationStatus else { return dashboardText("Checking…", "در حال بررسی…") }
        switch status {
        case .authorized: return dashboardText("Allowed", "مجاز")
        case .denied: return dashboardText("Denied", "غیرفعال")
        case .notDetermined: return dashboardText("Not requested", "هنوز درخواست نشده")
        case .provisional: return dashboardText("Quiet delivery", "تحویل بی‌صدا")
        case .ephemeral: return dashboardText("Temporary", "موقت")
        @unknown default: return dashboardText("Unknown", "نامشخص")
        }
    }

    private var diagnosticsSummary: String {
        var lines = [
            "Bluetooth: \(appModel.voble.state)",
            "Pairing: \(appModel.vobleHub.pairingState)",
            "Notifications: \(notificationStatus)"
        ]
        if let error = appModel.voble.errorMessage, !error.isEmpty {
            lines.append("Bluetooth error: \(error)")
        }
        return lines.joined(separator: "\n")
    }

    @StateObject private var model: AgentVerboseTraceViewModel
    @State private var filter: AgentVerboseTraceFilter = .all
    @State private var selectedItem: AgentVerboseTimelineItem?
    @State private var showingClearConfirmation = false
    @State private var shareItem: AgentVerboseShareItem?

    init(api: iTamasAPI? = nil) {
        _model = StateObject(wrappedValue: AgentVerboseTraceViewModel(api: api))
    }

    var body: some View {
        let _ = presentationLocale

        List {
                Section {
                    Toggle(isOn: Binding(get: { model.enabled }, set: model.setEnabled)) {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dashboardText("Debug Mode", "حالت دیباگ"))
                                Text(model.enabled
                                    ? dashboardText("Recording Bluetooth, call and network diagnostics",
                                                    "در حال ثبت گزارش‌های بلوتوث، تماس و شبکه")
                                    : dashboardText("Off by default for best performance and battery",
                                                    "به‌صورت پیش‌فرض خاموش برای سرعت بیشتر و جلوگیری از کندی"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "ant.fill")
                                .foregroundStyle(model.enabled ? .orange : .secondary)
                        }
                    }
                } header: {
                    Text(dashboardText("Debug Mode", "حالت دیباگ"))
                }
                Section(L10n.t("iPhone diagnostics")) {
                    LabeledContent(L10n.t("Bluetooth"), value: String(describing: appModel.voble.state))
                    LabeledContent(L10n.t("Pairing"), value: String(describing: appModel.vobleHub.pairingState))
                    LabeledContent(L10n.t("Notifications"), value: notificationStatus)
                    if let error = appModel.voble.errorMessage, !error.isEmpty {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                    }
                    Button(L10n.t("Copy diagnostics"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = diagnosticsSummary
                    }
                }
                if !crashLog.isEmpty {
                    Section {
                        DisclosureGroup(dashboardText("Previous crash reports", "گزارش‌های کرش قبلی")) {
                            Button(dashboardText("Copy crash reports", "کپی گزارش‌های کرش"),
                                   systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = crashLog
                            }
                            Button(role: .destructive) {
                                confirmCrashDeletion = true
                            } label: {
                                Label(dashboardText("Delete crash reports", "حذف گزارش‌های کرش"), systemImage: "trash")
                            }
                            .disabled(deletingCrashReports)
                            .confirmationDialog(
                                dashboardText("Delete all saved crash reports on this iPhone?",
                                              "همهٔ گزارش‌های کرش ذخیره‌شده در این آیفون حذف شوند؟"),
                                isPresented: $confirmCrashDeletion, titleVisibility: .visible
                            ) {
                                Button(dashboardText("Delete", "حذف"), role: .destructive) {
                                    deletingCrashReports = true
                                    Task {
                                        defer { deletingCrashReports = false }
                                        do {
                                            try await Task.detached(priority: .utility) {
                                                try CrashDiagnosticsStore.shared.deleteReports()
                                            }.value
                                            crashLog = ""
                                        } catch {
                                            model.errorMessage = error.localizedDescription
                                        }
                                    }
                                }
                                Button(dashboardText("Cancel", "لغو"), role: .cancel) {}
                            }
                            ScrollView {
                                Text(verbatim: crashLog)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 240)
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
                Section {
                    LabeledContent(L10n.t("The Agent Channel"), value: model.agentState)
                    LabeledContent(L10n.t("Link of machine"), value: L10n.t("\(model.localEntries.count) messages"))
                    LabeledContent(L10n.t("Agent Incidents"), value: L10n.t("\(model.agentEvents.count) messages"))
                    Button {
                        Task { await model.readAgent() }
                    } label: {
                        HStack {
                            Label(L10n.t("Manually Read Android Logs"), systemImage: "arrow.down.doc")
                            if model.readingAgent { ProgressView() }
                        }
                    }
                    .disabled(!model.canReadAgent)
                } header: {
                    Text(L10n.t("Chain Debug"))
                } footer: {
                    Text(L10n.t("Native logs support Bluetooth and offline recording, do not automatically request Relay or Android. Manual reading requires a verified VoWLAN connection. Logs may contain phone numbers, text messages and device identifiers; turn off Verbose after checking and check before sharing."))
                }

                if !lastPlayback.isEmpty {
                    Section {
                        Text(verbatim: lastPlayback).font(.footnote).monospacedDigit()
                    } header: {
                        Text("VoBLE · Last first-signal measurement")
                    } footer: {
                        Text("Active includes waiting for speech. Bridge timing is an estimate based on matching audio frames.")
                    }
                }

                Section {
                    Picker(L10n.t("Screening"), selection: $filter) {
                        ForEach(AgentVerboseTraceFilter.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                Section(L10n.t("Live Command Link")) {
                    if filteredTimeline.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(L10n.t("No Link Incident")).font(.headline)
                            Text(model.enabled ? L10n.t("Dial, SMS, Settings, or AT actions are displayed in real time.") : L10n.t("Please turn on Verbose link mode first."))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(filteredTimeline) { item in
                            Button {
                                selectedItem = item
                            } label: {
                                timelineRow(item)
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .contextMenu {
                                Button(L10n.t("Copy this Article"), systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = "\(item.title)\n\(item.detail)"
                                }
                            }
                        }
                    }
                }
        }
        .task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            authorizationStatus = settings.authorizationStatus
            crashLog = await Task.detached(priority: .utility) {
                CrashDiagnosticsStore.shared.recent()
            }.value
        }
        .phoneReadingColumn()
        .navigationTitle(L10n.t("Verbose Log Debugging"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task {
                        await model.refresh()
                        do {
                            shareItem = AgentVerboseShareItem(url: try model.writeExportFile())
                        } catch {
                            model.errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel(L10n.t("Share TXT Debug Log"))
                Button(role: .destructive) { showingClearConfirmation = true } label: {
                    Image(systemName: "trash")
                }
                .confirmationDialog(
                    L10n.t("Clear native debug logs? No Android logs, SMS or call logs will be deleted."),
                    isPresented: $showingClearConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(L10n.t("Clear native log"), role: .destructive) { Task { await model.clear() } }
                    Button(L10n.t("Cancel"), role: .cancel) {}
                }
            }
        }
        .task { await model.run() }
        .refreshable { await model.refresh() }
        .sheet(item: $shareItem, onDismiss: {
            if let url = shareItem?.url { try? FileManager.default.removeItem(at: url) }
            shareItem = nil
        }) { item in
            AgentVerboseShareSheet(url: item.url)
        }
        .sheet(item: $selectedItem) { item in
            AgentVerboseTraceDetailView(item: item)
        }
    }

    private var filteredTimeline: [AgentVerboseTimelineItem] {
        model.timeline.filter { item in
            filter.matches(source: item.source, category: item.category, isFailure: item.isFailure)
        }
    }

    private func timelineRow(_ item: AgentVerboseTimelineItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(item.tint)
                .frame(width: 28, height: 28)
                .background(item.tint.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(item.source)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(item.source == "APP" ? .blue : .purple)
                    Text(Self.timeFormatter.string(from: item.timestamp))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let traceID = item.traceID {
                        Text("#\(traceID)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(L10n.t(item.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(item.isFailure ? .red : .primary)
                    .lineLimit(2)
                if !item.detail.isEmpty {
                    Text(L10n.t(item.detail))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
}

private struct AgentVerboseTraceDetailView: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    let item: AgentVerboseTimelineItem

    var body: some View {
        let _ = presentationLocale

        NavigationStack {
            List {
                Section(L10n.t("Incidents")) {
                    LabeledContent(L10n.t("Source"), value: item.source)
                    LabeledContent(L10n.t("Categorized"), value: item.category)
                    if let traceID = item.traceID { LabeledContent(L10n.t("Trace ID"), value: traceID) }
                    LabeledContent(L10n.t("Time"), value: item.timestamp.formatted(.iso8601))
                }
                Section(L10n.t("Command")) {
                    Text(L10n.t(item.title)).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }
                if !item.detail.isEmpty {
                    Section(L10n.t("Full content")) {
                        Text(L10n.t(item.detail)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(L10n.t("Link Details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L10n.t("Close")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Copy"), systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = "\(item.title)\n\(item.detail)"
                    }
                }
            }
        }
    }
}
