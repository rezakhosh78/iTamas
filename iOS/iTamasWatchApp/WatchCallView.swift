import SwiftUI

struct WatchCallView: View {
    @Environment(\.locale) private var presentationLocale

    @EnvironmentObject private var session: WatchCallSession
    @State private var dialNumber = ""

    @State private var showConnectionStatus = false
    @State private var showingSMS = false
    @Environment(\.scenePhase) private var scenePhase

    private let dialRows = [
        ["1", "2", "3"], ["4", "5", "6"],
        ["7", "8", "9"], ["*", "0", "#"],
    ]

    var body: some View {
        NavigationStack {
        Group {
            if session.call.phase == .idle || session.call.phase == .ended {
                dialer
            } else {
                ScrollView {
                    currentCall
                        .padding(.horizontal, 8)
                }
            }
        }
        .task {
            session.requestLatestState()
            if session.isUIFixture, ProcessInfo.processInfo.arguments.contains("--watch-ui-sms") { showingSMS = true }
        }
        .toolbar {
            if session.call.phase == .idle || session.call.phase == .ended {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showConnectionStatus = true } label: { Image(systemName: "info.circle") }
                        .accessibilityLabel(PresentationLocalizer.t("View Connection Status"))
                }
            }
        }
        }
        .sheet(isPresented: $showingSMS) { WatchSMSInboxView().environmentObject(session) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { session.requestLatestState() }
        }
        .onChange(of: session.call.phase) { _, phase in
            if phase == .incoming || phase == .connecting || phase == .active { showingSMS = false }
        }
    }

    private var dialer: some View {
        GeometryReader { geometry in
            let keyHeight = max(22, (geometry.size.height - 48) / 4)
            let keyWidth = max(32, (geometry.size.width - 20) / 4)
            VStack(spacing: 3) {
                numberDisplay
                    .frame(height: 36)
                HStack(spacing: 4) {
                    VStack(spacing: 3) {
                        ForEach(0..<4) { row in
                            HStack(spacing: 4) {
                                ForEach(0..<3) { column in
                                    digitButton(dialRows[row][column], width: keyWidth, height: keyHeight)
                                }
                            }
                        }
                    }
                    VStack(spacing: 3) {
                        deleteButton(width: keyWidth, height: 2 * keyHeight + 3)
                        callButton(width: keyWidth, height: 2 * keyHeight + 3)
                    }
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black)
        .alert(PresentationLocalizer.t("Connection status"), isPresented: $showConnectionStatus) {
            Button("Good.", role: .cancel) {}
        } message: {
            Text(PresentationLocalizer.t("\(session.pushStatus)\n\(session.microphoneStatus)\n\(session.connectionTiming)\n\(session.hangupFeedback?.text ?? "No pending hang-up tips")\nDialing needs to be paired iPhone It can be communicated and VoWLAN or available in the cloud. Secure direct connection support; not supported by iPhone Collaboration. Call audio in watch; when connected to Bluetooth device, output by watchOS Choose."))
        }
        .alert(PresentationLocalizer.t("Dial-up fails"), isPresented: Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } }
        )) {
            Button("Good.", role: .cancel) { session.errorMessage = nil }
        } message: {
            Text(session.errorMessage ?? "")
        }
    }

    private var feedbackColor: Color {
        guard let feedback = session.hangupFeedback else { return .secondary }
        let complete = feedback.verifying ? feedback.confirmedAt != nil : feedback.acknowledgedAt != nil
        return complete ? .green : .orange
    }

    private var numberDisplay: some View {
        HStack(spacing: 5) {
            Button { append("+") } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(session.isDialing)
            .accessibilityLabel(PresentationLocalizer.t("Enter the plus sign"))

            Text(dialNumber.isEmpty ? (session.hangupFeedback?.text ?? PresentationLocalizer.t("Enter number")) : dialNumber)
                .font(dialNumber.isEmpty && session.hangupFeedback != nil ? .caption2 : .system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(dialNumber.isEmpty ? (session.hangupFeedback == nil ? Color.secondary : feedbackColor) : Color.primary)
                .lineLimit(dialNumber.isEmpty && session.hangupFeedback != nil ? 2 : 1)
                .truncationMode(.head)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel(dialNumber.isEmpty ? (session.hangupFeedback?.text ?? PresentationLocalizer.t("No phone number entered yet")) : PresentationLocalizer.t("The phone number,\(dialNumber)"))

            Button { showingSMS = true } label: {
                Image(systemName: "message.fill")
                    .foregroundStyle(session.hangupFeedback == nil ? Color.secondary : feedbackColor)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PresentationLocalizer.t("View text messages"))
        }
    }

    private func append(_ character: String) {
        guard !session.isDialing, dialNumber.count < 82 else { return }
        dialNumber.append(character)
    }

    private func digitButton(_ digit: String, width: CGFloat, height: CGFloat) -> some View {
        Button { append(digit) } label: {
            Text(digit)
                .font(.system(size: min(25, height * 0.75), weight: .medium, design: .rounded))
                .frame(width: width, height: height)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(session.isDialing)
        .accessibilityLabel(PresentationLocalizer.t("Numbers  \(digit)"))
    }

    private func deleteButton(width: CGFloat, height: CGFloat) -> some View {
        Button {
            if !dialNumber.isEmpty { dialNumber.removeLast() }
        } label: {
            Image(systemName: "delete.left")
                .font(.system(size: 19, weight: .medium))
                .frame(width: width, height: height)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(session.isDialing || dialNumber.isEmpty)
        .accessibilityLabel(PresentationLocalizer.t("Delete the last one"))
    }

    private func callButton(width: CGFloat, height: CGFloat) -> some View {
        Button {
            if session.isDialing { session.cancelDial() }
            else { session.dial(dialNumber) }
        } label: {
            Image(systemName: session.isDialing ? "xmark" : "phone.fill")
                .font(.system(size: 20, weight: .semibold))
                .frame(width: width, height: height)
                .background(session.isDialing ? .red : .green, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!session.isDialing && dialNumber.isEmpty)
        .accessibilityLabel(session.isDialing ? PresentationLocalizer.t("Undial") : PresentationLocalizer.t("Dial"))
    }

    private var currentCall: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: session.call.phase == .incoming ? "phone.arrow.down.left.fill" : "antenna.radiowaves.left.and.right")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(session.call.phase == .incoming ? .green : .blue)
                    .symbolEffect(.pulse, isActive: session.call.phase == .incoming)
                Text(session.displayName).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
            Text(session.secondaryText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            // Primary call actions must fit on 40 mm without scrolling.
            controls
            Text(session.companionReachable ? PresentationLocalizer.t("iPhone Communicable") : PresentationLocalizer.t("iPhone Not currently communicable"))
                .font(.caption2).foregroundStyle(.secondary)
            if session.call.phase == .connecting {
                Text(PresentationLocalizer.t("Wait for Android to connect · ") + session.audioStatus)
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let error = session.errorMessage {
                Text(PresentationLocalizer.t(error)).font(.caption2).foregroundStyle(.orange).multilineTextAlignment(.center)
            } else if session.call.phase == .active {
                Text(session.audioStatus).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.top, 6)
    }

    @ViewBuilder
    private var controls: some View {
        switch session.call.phase {
        case .incoming:
            HStack(spacing: 18) {
                actionButton("phone.down.fill", color: .red, action: session.reject)
                actionButton("phone.fill", color: .green, action: session.answer)
            }
        case .active, .connecting:
            actionButton("phone.down.fill", color: .red, action: session.end)
        case .ended, .idle: EmptyView()
        }
    }

    private func actionButton(_ symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 42)
        }
        .buttonStyle(.borderedProminent)
        .tint(color)
        .disabled(session.isSendingAction)
    }
}

private struct WatchSMSInboxView: View {
    @EnvironmentObject private var session: WatchCallSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
            if session.isUIFixture, ProcessInfo.processInfo.arguments.contains("--watch-ui-thread"),
               let page = session.smsPage, let conversation = WatchSMSConversationPolicy.groups(page.rows).first {
                WatchSMSConversationView(conversation: conversation).environmentObject(session)
            } else if session.isUIFixture, ProcessInfo.processInfo.arguments.contains("--watch-ui-detail"), let row = session.smsPage?.rows.first {
                WatchSMSDetailView(row: row).environmentObject(session)
            } else {
            List {
                if let page = session.smsPage {
                    if page.devices.count > 1 {
                        Picker(PresentationLocalizer.t("Android devices"), selection: Binding(get: { page.selectedAgentID ?? "" }, set: { value in
                            guard !value.isEmpty else { return }
                            Task { await session.refreshSMS(agentID: value) }
                        })) {
                            Text(PresentationLocalizer.t("Select a device")).tag("")
                            ForEach(page.devices) { Text($0.name).tag($0.id) }
                        }.disabled(session.smsBusy)
                    }
                    if page.selectedAgentID == nil {
                        Text(PresentationLocalizer.t("Please select an Android."))
                    } else if page.rows.isEmpty {
                        Text(PresentationLocalizer.t("iPhone No synced SMS for this device yet"))
                    }
                    ForEach(WatchSMSConversationPolicy.groups(page.rows)) { conversation in
                        NavigationLink {
                            WatchSMSConversationView(conversation: conversation).environmentObject(session)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    if conversation.rows.contains(where: { session.isSMSUnread($0) }) { Circle().fill(.blue).frame(width: 5, height: 5) }
                                    Text(conversation.latest.sender.isEmpty ? PresentationLocalizer.t("Unknown Contact") : conversation.latest.sender).font(.headline).lineLimit(1)
                                }
                                Text((conversation.latest.outgoing ? "I:" : "") + conversation.latest.preview).font(.caption).lineLimit(2)
                                Text(conversation.latest.timestamp, style: .date).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(PresentationLocalizer.t("From the iPhone Logged in sync · Show recent \(page.rows.count) Strip, total \(page.total) Bar. Refresh does not force Android to wake up."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let error = session.smsError { Text(PresentationLocalizer.t(error)).font(.caption).foregroundStyle(.orange) }
                Button(session.smsBusy ? PresentationLocalizer.t("It is being read…") : PresentationLocalizer.t("Refresh SMS")) {
                    Task { await session.refreshSMS(agentID: session.smsPage?.selectedAgentID) }
                }.disabled(session.smsBusy)
                if session.smsBusy { ProgressView() }
            }
            }
            }
            .navigationTitle(PresentationLocalizer.t("Messages"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(PresentationLocalizer.t("Close")) { dismiss() } } }
            .task(id: session.companionReachable) {
                await session.refreshSMS(agentID: session.smsPage?.selectedAgentID)
            }
        }
    }
}
private struct WatchSMSConversationView: View {
    @EnvironmentObject private var session: WatchCallSession
    let conversation: WatchSMSConversation
    @State private var page: WatchSMSPage?
    @State private var failure: String?
    @State private var refresh = 0
    @State private var replying = false
    @State private var draft = ""
    private var rows: [WatchSMSRow] {
        (page?.rows ?? conversation.rows).sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp < $1.timestamp }
    }
    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(rows) { row in
                    NavigationLink {
                        WatchSMSDetailView(row: row).environmentObject(session)
                    } label: {
                        VStack(alignment: row.outgoing ? .trailing : .leading, spacing: 5) {
                            Text(row.outgoing ? PresentationLocalizer.t("I send") : PresentationLocalizer.t("Received")).font(.caption2).foregroundStyle(.secondary)
                            Text(row.preview).font(.body).lineLimit(5)
                            Text(PresentationLocalizer.t("\(row.sim ?? "SIM Unknown") · \(row.timestamp.formatted(.dateTime.month().day().hour().minute()))"))
                                .font(.caption2).foregroundStyle(.secondary)
                            if session.isSMSUnread(row) { Text(PresentationLocalizer.t("Unread")).font(.caption2).foregroundStyle(.blue) }
                        }.frame(maxWidth: .infinity, alignment: row.outgoing ? .trailing : .leading)
                            .padding(5)
                            .background(row.outgoing ? Color.blue.opacity(0.18) : Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }.id(row.id)
                }
                if let failure { Text(failure).font(.caption2).foregroundStyle(.orange) }
                Button(PresentationLocalizer.t("Refreshing session")) { refresh += 1 }
            }
            .task(id: rows.last?.id) { if let id = rows.last?.id { proxy.scrollTo(id, anchor: .bottom) } }
        }
        .navigationTitle(conversation.latest.sender.isEmpty ? PresentationLocalizer.t("Texting session") : conversation.latest.sender)
        .safeAreaInset(edge: .bottom) {
            if WatchSMSConversationPolicy.replyNumber(conversation.latest.sender) != nil {
                Button { replying = true } label: {
                    Label(PresentationLocalizer.t("Reply"), systemImage: "arrowshape.turn.up.left.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.regularMaterial)
            }
        }
        .sheet(isPresented: $replying) {
            WatchSMSReplyView(conversation: conversation, draft: $draft) { refresh += 1 }
                .environmentObject(session)
        }
        .task {
            if session.isUIFixture, ProcessInfo.processInfo.arguments.contains("--watch-ui-reply") {
                draft = PresentationLocalizer.t("Received and I will respond later.")
                replying = true
            }
        }
        .task(id: refresh) {
            guard !conversation.peer.isEmpty else { return }
            failure = nil
            do { page = try await session.loadConversation(conversation) }
            catch { if !Task.isCancelled { failure = PresentationLocalizer.t("Refreshing is not completed, displaying the synced message;\(error.localizedDescription)") } }
        }
    }
}

private struct WatchSMSReplyView: View {
    @EnvironmentObject private var session: WatchCallSession
    @Environment(\.dismiss) private var dismiss
    let conversation: WatchSMSConversation
    @Binding var draft: String
    let onSent: () -> Void

    @State private var options: WatchSMSReplyOptions?
    @State private var selectedID: String?
    @State private var loading = true
    @State private var sending = false
    @State private var uncertain = false
    @State private var confirm = false
    @State private var feedback: String?
    @State private var reload = 0

    private var slot: WatchSMSReplyOptions.Slot? {
        options?.slots.first { $0.id == selectedID }
    }
    private var bodyText: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool {
        slot != nil && !bodyText.isEmpty && bodyText.count <= 2_000 && bodyText.utf8.count <= 8_000
            && !sending && !uncertain
    }

    var body: some View {
        NavigationStack {
            List {
                if let options {
                    Section(PresentationLocalizer.t("Recipients")) {
                        Text(options.recipient).font(.system(.body, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Section(PresentationLocalizer.t("Sending cards")) {
                        if options.slots.isEmpty {
                            Text(PresentationLocalizer.t("Not available SIM, Make sure Android is connected")).foregroundStyle(.secondary)
                            Button("Re-read") { reload += 1 }
                        } else {
                            ForEach(options.slots) { option in
                                Button { selectedID = option.id } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "simcard")
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(option.label)
                                            if let carrier = option.carrier, !carrier.isEmpty {
                                                Text(carrier).font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        if selectedID == option.id {
                                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                                        }
                                    }
                                }.accessibilityAddTraits(selectedID == option.id ? .isSelected : [])
                            }
                        }
                    }.disabled(sending)
                } else if loading {
                    ProgressView(PresentationLocalizer.t("Read the sending card…"))
                } else {
                    Button(PresentationLocalizer.t("Retry Read SIM")) { reload += 1 }
                }
                Section(PresentationLocalizer.t("Message")) {
                    TextField(PresentationLocalizer.t("Input or dictation"), text: $draft).disabled(sending || uncertain)
                }
                if let feedback {
                    Text(PresentationLocalizer.t(feedback)).font(.caption).foregroundStyle(.orange)
                }
                Button { confirm = true } label: {
                    if sending { ProgressView(PresentationLocalizer.t("It is being sent…")) }
                    else { Label("Send SMS", systemImage: "paperplane.fill") }
                }.disabled(!canSend)
                    .buttonStyle(.borderedProminent)
            }
            .navigationTitle(PresentationLocalizer.t("Reply to text"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(PresentationLocalizer.t("Close")) { dismiss() }.disabled(sending)
                }
            }
            .confirmationDialog(PresentationLocalizer.t("Confirm Send SMS"), isPresented: $confirm, titleVisibility: .visible) {
                Button(PresentationLocalizer.t("By \(slot?.label ?? "SIM") Send")) { Task { await send() } }
                Button(PresentationLocalizer.t("Cancel"), role: .cancel) {}
            } message: { Text(PresentationLocalizer.t("Send to \(options?.recipient ?? "")")) }
            .task(id: reload) {
                loading = true
                feedback = nil
                do {
                    let result = try await session.replyOptions(for: conversation)
                    guard !Task.isCancelled else { return }
                    options = result
                    selectedID = result.slots.first { $0.id == result.selectedID }?.id ?? result.slots.first?.id
                } catch {
                    if !Task.isCancelled { feedback = error.localizedDescription }
                }
                loading = false
            }
        }
        .interactiveDismissDisabled(sending)
    }

    private func send() async {
        guard canSend, let slot else { return }
        sending = true
        defer { sending = false }
        switch await session.sendReply(to: conversation, text: bodyText, slotID: slot.id) {
        case .sent:
            draft = ""
            onSent()
            dismiss()
        case let .failed(error):
            feedback = error
        case .uncertain:
            uncertain = true
            feedback = PresentationLocalizer.t("Sending result is not confirmed. iPhone View the record and avoid repeated sending.")
        }
    }
}

private struct WatchSMSDetailView: View {
    @EnvironmentObject private var session: WatchCallSession
    let row: WatchSMSRow
    @State private var detail: WatchSMSDetail?
    @State private var error: String?
    @State private var attempt = 0
    @State private var readSyncFailed = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(row.sender).font(.headline)
                Text(PresentationLocalizer.t("\(row.outgoing ? "Sent out" : "Received") · \(row.sim ?? "SIM Unknown")"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(row.timestamp, format: .dateTime.month().day().hour().minute())
                    .font(.caption2).foregroundStyle(.secondary)
                if let detail {
                    Text(detail.body).font(.body).frame(maxWidth: .infinity, alignment: .leading)
                    if detail.truncated { Text(PresentationLocalizer.t("Text message too long, full content please iPhone View View")).font(.caption).foregroundStyle(.orange) }
                    if readSyncFailed { Text(PresentationLocalizer.t("read, read status not confirmed sync yet")).font(.caption2).foregroundStyle(.orange) }
                } else if let error {
                    Text(PresentationLocalizer.t(error)).font(.caption).foregroundStyle(.orange)
                    Button(PresentationLocalizer.t("Retry")) { attempt += 1 }
                } else { ProgressView(PresentationLocalizer.t("Read the body…")) }
            }.padding(.horizontal, 4)
        }
        .navigationTitle(PresentationLocalizer.t("Text message body"))
        .task(id: attempt) {
            error = nil
            do {
                let value = try await session.loadSMS(row)
                guard !Task.isCancelled else { return }
                detail = value
                readSyncFailed = !(await session.markSMSRead(row))
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
