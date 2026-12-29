import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Preferences

enum CallRecordingMode: String, CaseIterable, Identifiable {
    case manual
    case unknownOnly
    case allCalls

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: return dashboardText("Manual", "دستی")
        case .unknownOnly: return dashboardText("Unknown Callers", "فقط شماره‌های ناشناس")
        case .allCalls: return dashboardText("All Calls", "همه مکالمات")
        }
    }
}

enum CallRecordingPreferences {
    static let modeKey = "itamas.call-recording.mode"

    static var mode: CallRecordingMode {
        get {
            let raw = UserDefaults.standard.string(forKey: modeKey) ?? CallRecordingMode.manual.rawValue
            return CallRecordingMode(rawValue: raw) ?? .manual
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modeKey)
        }
    }

    static func shouldAutoRecord(isKnownContact: Bool) -> Bool {
        switch mode {
        case .manual: return false
        case .unknownOnly: return !isKnownContact
        case .allCalls: return true
        }
    }
}

enum VoicemailFilterMode: String, CaseIterable, Identifiable {
    case allIncoming
    case unknownOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allIncoming: return dashboardText("All Incoming Calls", "همه تماس‌های ورودی")
        case .unknownOnly: return dashboardText("Unknown Callers Only", "فقط شماره‌های ناشناس")
        }
    }
}

enum SmartVoicemailPreferences {
    static let enabledKey = "itamas.voicemail.enabled"
    static let ringDelayKey = "itamas.voicemail.ring-delay"
    static let maxDurationKey = "itamas.voicemail.max-duration"
    static let filterModeKey = "itamas.voicemail.filter-mode"
    static let silentScreeningKey = "itamas.voicemail.silent-screening"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    static var ringDelaySeconds: Int {
        let saved = UserDefaults.standard.integer(forKey: ringDelayKey)
        return saved > 0 ? saved : 18
    }

    static var maxDurationSeconds: Int {
        let saved = UserDefaults.standard.integer(forKey: maxDurationKey)
        return saved > 0 ? saved : 45
    }

    static var filterMode: VoicemailFilterMode {
        let raw = UserDefaults.standard.string(forKey: filterModeKey) ?? VoicemailFilterMode.allIncoming.rawValue
        return VoicemailFilterMode(rawValue: raw) ?? .allIncoming
    }

    static var silentScreening: Bool {
        if UserDefaults.standard.object(forKey: silentScreeningKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: silentScreeningKey)
    }

    static func shouldAutoAnswer(isKnownContact: Bool) -> Bool {
        guard isEnabled else { return false }
        switch filterMode {
        case .allIncoming: return true
        case .unknownOnly: return !isKnownContact
        }
    }
}

// MARK: - Recording Model

struct CallRecordingEntry: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case callRecording
        case voicemail
    }

    let id: String
    let kind: Kind
    let fileName: String
    let callerName: String
    let phoneNumber: String
    let direction: String
    let startedAt: Date
    let durationSeconds: Double
    let fileSizeBytes: Int64
    let simLabel: String?
    var isUnread: Bool
}

// MARK: - Lock-Protected Real-Time Two-Way WAV Recorder Core

private final class CallRecordingAudioCore: @unchecked Sendable {
    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.itamas.call-recorder.io", qos: .utility)
    private var active = false
    private var downlinkOnly = false
    private var fileHandle: FileHandle?
    private var fileURL: URL?
    private var downlinkPending: [Int16] = []
    private var uplinkPending: [Int16] = []
    private var totalWrittenSamples: Int = 0

    static let sampleRate: UInt32 = 8_000

    func start(at url: URL, downlinkOnly: Bool) -> Bool {
        let header = Self.makeWavHeader(dataBytes: 0, sampleRate: Self.sampleRate)
        guard FileManager.default.createFile(
            atPath: url.path,
            contents: header,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        ) else {
            return false
        }
        guard let handle = try? FileHandle(forWritingTo: url) else {
            try? FileManager.default.removeItem(at: url)
            return false
        }
        _ = try? handle.seekToEnd()
        lock.lock()
        self.fileHandle = handle
        self.fileURL = url
        self.downlinkPending.removeAll(keepingCapacity: true)
        self.uplinkPending.removeAll(keepingCapacity: true)
        self.totalWrittenSamples = 0
        self.downlinkOnly = downlinkOnly
        self.active = true
        lock.unlock()
        return true
    }

    func feedDownlink(_ pcm16: Data) {
        guard !pcm16.isEmpty else { return }
        var chunkToWrite: Data?
        var targetHandle: FileHandle?
        lock.lock()
        guard active, let handle = fileHandle else {
            lock.unlock()
            return
        }
        Self.appendInt16Samples(from: pcm16, to: &downlinkPending)
        if downlinkPending.count >= 160 {
            let count = (downlinkPending.count / 160) * 160
            let downSlice = Array(downlinkPending.prefix(count))
            downlinkPending.removeFirst(count)
            var mixed = [Int16](repeating: 0, count: count)
            if downlinkOnly {
                mixed = downSlice
            } else {
                let upCount = min(count, uplinkPending.count)
                for i in 0..<count {
                    let d = Int32(downSlice[i])
                    let u = i < upCount ? Int32(uplinkPending[i]) : 0
                    mixed[i] = Self.softMix(d, u)
                }
                if upCount > 0 { uplinkPending.removeFirst(upCount) }
            }
            totalWrittenSamples += count
            chunkToWrite = Self.encodeLittleEndian(mixed)
            targetHandle = handle
        }
        lock.unlock()
        if let chunkToWrite, let targetHandle {
            ioQueue.async {
                try? targetHandle.write(contentsOf: chunkToWrite)
            }
        }
    }

    func feedUplink(_ pcm16: Data) {
        guard !pcm16.isEmpty else { return }
        var chunkToWrite: Data?
        var targetHandle: FileHandle?
        lock.lock()
        guard active, !downlinkOnly, let handle = fileHandle else {
            lock.unlock()
            return
        }
        Self.appendInt16Samples(from: pcm16, to: &uplinkPending)
        if uplinkPending.count >= 640 && downlinkPending.isEmpty {
            let count = 320
            let upSlice = Array(uplinkPending.prefix(count))
            uplinkPending.removeFirst(count)
            totalWrittenSamples += count
            chunkToWrite = Self.encodeLittleEndian(upSlice)
            targetHandle = handle
        } else if uplinkPending.count > 4_800 {
            uplinkPending.removeFirst(uplinkPending.count - 1_600)
        }
        lock.unlock()
        if let chunkToWrite, let targetHandle {
            ioQueue.async {
                try? targetHandle.write(contentsOf: chunkToWrite)
            }
        }
    }

    func stop() -> (url: URL, durationSeconds: Double, fileSizeBytes: Int64)? {
        lock.lock()
        guard active, let handle = fileHandle, let url = fileURL else {
            lock.unlock()
            return nil
        }
        active = false
        let remainingDown = downlinkPending
        let remainingUp = downlinkOnly ? [] : uplinkPending
        downlinkPending.removeAll()
        uplinkPending.removeAll()
        var tailData: Data?
        let tailCount = max(remainingDown.count, remainingUp.count)
        if tailCount > 0 {
            var mixed = [Int16](repeating: 0, count: tailCount)
            for i in 0..<tailCount {
                let d = i < remainingDown.count ? Int32(remainingDown[i]) : 0
                let u = i < remainingUp.count ? Int32(remainingUp[i]) : 0
                mixed[i] = Self.softMix(d, u)
            }
            totalWrittenSamples += tailCount
            tailData = Self.encodeLittleEndian(mixed)
        }
        let samples = totalWrittenSamples
        fileHandle = nil
        fileURL = nil
        lock.unlock()

        ioQueue.sync {
            if let tailData, !tailData.isEmpty {
                try? handle.write(contentsOf: tailData)
            }
            let dataBytes = UInt32(min(Int(UInt32.max - 44), samples * 2))
            let patchedHeader = Self.makeWavHeader(dataBytes: dataBytes, sampleRate: Self.sampleRate)
            try? handle.seek(toOffset: 0)
            try? handle.write(contentsOf: patchedHeader)
            try? handle.synchronize()
            try? handle.close()
        }

        let duration = Double(samples) / Double(Self.sampleRate)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? Int64(samples * 2 + 44)
        return (url, duration, bytes)
    }

    private static func softMix(_ a: Int32, _ b: Int32) -> Int16 {
        let sum = a + b
        if sum > Int32(Int16.max) { return Int16.max }
        if sum < Int32(Int16.min) { return Int16.min }
        return Int16(sum)
    }

    private static func appendInt16Samples(from data: Data, to array: inout [Int16]) {
        let count = data.count / 2
        guard count > 0 else { return }
        array.reserveCapacity(array.count + count)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let bits = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
                array.append(Int16(bitPattern: bits))
            }
        }
    }

    private static func encodeLittleEndian(_ samples: [Int16]) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            for i in 0..<samples.count {
                let bits = UInt16(bitPattern: samples[i])
                dst[i * 2] = UInt8(bits & 0xFF)
                dst[i * 2 + 1] = UInt8((bits >> 8) & 0xFF)
            }
        }
        return data
    }

    static func makeWavHeader(dataBytes: UInt32, sampleRate: UInt32) -> Data {
        var header = Data(capacity: 44)
        func appendLE32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendLE32(36 &+ dataBytes)
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(sampleRate)
        appendLE32(sampleRate * 2)
        appendLE16(2)
        appendLE16(16)
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendLE32(dataBytes)
        return header
    }
}

// MARK: - MainActor Call Recording Manager

@MainActor
final class CallRecordingEngine: ObservableObject {
    static let shared = CallRecordingEngine()

    @Published private(set) var isRecording = false
    @Published private(set) var activeKind: CallRecordingEntry.Kind = .callRecording
    @Published private(set) var activeDurationSeconds: Double = 0
    @Published private(set) var entries: [CallRecordingEntry] = []

    private nonisolated static let sharedAudioCore = CallRecordingAudioCore()
    private var audioCore: CallRecordingAudioCore { Self.sharedAudioCore }
    private var activeMeta: (id: String, fileName: String, kind: CallRecordingEntry.Kind, callerName: String, phoneNumber: String, direction: String, startedAt: Date, simLabel: String?)?
    private var durationTimer: Task<Void, Never>?

    var unreadVoicemailCount: Int {
        entries.filter { $0.kind == .voicemail && $0.isUnread }.count
    }

    private init() {
        loadIndex()
    }

    static func storageDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("iTamasRecordings", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static var indexURL: URL {
        storageDirectory().appendingPathComponent("index.json")
    }

    func fileURL(for entry: CallRecordingEntry) -> URL {
        Self.storageDirectory().appendingPathComponent(entry.fileName)
    }

    nonisolated static func feedDownlinkPCM(_ pcm16: Data) {
        sharedAudioCore.feedDownlink(pcm16)
    }

    nonisolated static func feedUplinkPCM(_ pcm16: Data) {
        sharedAudioCore.feedUplink(pcm16)
    }

    nonisolated func feedDownlinkPCM(_ pcm16: Data) {
        Self.sharedAudioCore.feedDownlink(pcm16)
    }

    nonisolated func feedUplinkPCM(_ pcm16: Data) {
        Self.sharedAudioCore.feedUplink(pcm16)
    }

    @discardableResult
    func startRecording(
        kind: CallRecordingEntry.Kind,
        callerName: String,
        phoneNumber: String,
        direction: String,
        simLabel: String?
    ) -> Bool {
        if isRecording {
            _ = stopRecording()
        }
        let id = UUID().uuidString.lowercased()
        let prefix = kind == .voicemail ? "vm" : "rec"
        let fileName = "\(prefix)-\(id.prefix(12)).wav"
        let url = Self.storageDirectory().appendingPathComponent(fileName)
        guard audioCore.start(at: url, downlinkOnly: kind == .voicemail) else {
            return false
        }
        let cleanName = callerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNum = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        activeMeta = (
            id: id,
            fileName: fileName,
            kind: kind,
            callerName: cleanName.isEmpty ? (cleanNum.isEmpty ? dashboardText("Unknown", "ناشناس") : cleanNum) : cleanName,
            phoneNumber: cleanNum,
            direction: direction,
            startedAt: Date(),
            simLabel: simLabel
        )
        activeKind = kind
        activeDurationSeconds = 0
        isRecording = true
        durationTimer?.cancel()
        durationTimer = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.isRecording, let meta = self.activeMeta else { break }
                self.activeDurationSeconds = Date().timeIntervalSince(meta.startedAt)
            }
        }
        return true
    }

    @discardableResult
    func stopRecording(discardIfShorterThan minSeconds: Double = 0.35) -> CallRecordingEntry? {
        durationTimer?.cancel()
        durationTimer = nil
        guard isRecording, let meta = activeMeta else {
            isRecording = false
            activeDurationSeconds = 0
            return nil
        }
        isRecording = false
        activeDurationSeconds = 0
        activeMeta = nil

        guard let finalized = audioCore.stop() else { return nil }
        if finalized.durationSeconds < minSeconds {
            try? FileManager.default.removeItem(at: finalized.url)
            return nil
        }
        let entry = CallRecordingEntry(
            id: meta.id,
            kind: meta.kind,
            fileName: meta.fileName,
            callerName: meta.callerName,
            phoneNumber: meta.phoneNumber,
            direction: meta.direction,
            startedAt: meta.startedAt,
            durationSeconds: finalized.durationSeconds,
            fileSizeBytes: finalized.fileSizeBytes,
            simLabel: meta.simLabel,
            isUnread: meta.kind == .voicemail
        )
        entries.insert(entry, at: 0)
        saveIndex()
        return entry
    }

    func markRead(_ entry: CallRecordingEntry) {
        guard let idx = entries.firstIndex(where: { $0.id == entry.id }), entries[idx].isUnread else { return }
        entries[idx].isUnread = false
        saveIndex()
    }

    func delete(_ entry: CallRecordingEntry) {
        try? FileManager.default.removeItem(at: fileURL(for: entry))
        entries.removeAll { $0.id == entry.id }
        saveIndex()
    }

    func clearAll(kind: CallRecordingEntry.Kind? = nil) {
        let toRemove = kind == nil ? entries : entries.filter { $0.kind == kind }
        for item in toRemove {
            try? FileManager.default.removeItem(at: fileURL(for: item))
        }
        if let kind {
            entries.removeAll { $0.kind == kind }
        } else {
            entries.removeAll()
        }
        saveIndex()
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: Self.indexURL),
              let decoded = try? JSONDecoder().decode([CallRecordingEntry].self, from: data) else {
            entries = []
            return
        }
        entries = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: Self.indexURL, options: .atomic)
        }
    }
}

// MARK: - Lock-Protected Smart Voicemail Audio Interceptor Core

private final class VoicemailAudioCore: @unchecked Sendable {
    enum ActiveMode {
        case inactive
        case armed
        case playingGreeting
        case recordingMessage
    }

    private let lock = NSLock()
    private var mode: ActiveMode = .inactive
    private var greetingPCM = Data()
    private var greetingOffset = 0
    private var silentScreening = true
    private var listenLive = false
    private var onGreetingFinished: (@Sendable () -> Void)?

    func armBeforeAnswer(silentScreening: Bool, listenLive: Bool) {
        lock.lock()
        self.greetingPCM = Data()
        self.greetingOffset = 0
        self.silentScreening = silentScreening
        self.listenLive = listenLive
        self.onGreetingFinished = nil
        self.mode = .armed
        lock.unlock()
    }

    func beginGreeting(pcm: Data, silentScreening: Bool, listenLive: Bool, onFinished: @escaping @Sendable () -> Void) {
        lock.lock()
        self.greetingPCM = pcm
        self.greetingOffset = 0
        self.silentScreening = silentScreening
        self.listenLive = listenLive
        self.onGreetingFinished = onFinished
        self.mode = .playingGreeting
        lock.unlock()
    }

    func setListenLive(_ value: Bool) {
        lock.lock()
        self.listenLive = value
        lock.unlock()
    }

    func reset() {
        lock.lock()
        self.mode = .inactive
        self.greetingPCM = Data()
        self.greetingOffset = 0
        self.onGreetingFinished = nil
        lock.unlock()
    }

    var isMicSuppressed: Bool {
        lock.lock()
        let suppressed = (mode != .inactive)
        lock.unlock()
        return suppressed
    }

    var shouldMuteLocalPlayback: Bool {
        lock.lock()
        let muted = (mode != .inactive) && silentScreening && !listenLive
        lock.unlock()
        return muted
    }

    func interceptUplinkPCM(_ original: Data) -> Data {
        var finishCallback: (@Sendable () -> Void)?
        var result: Data
        lock.lock()
        switch mode {
        case .inactive:
            result = original
        case .armed:
            result = Data(count: original.count)
        case .playingGreeting:
            let needed = original.count
            if greetingOffset < greetingPCM.count {
                let end = min(greetingPCM.count, greetingOffset + needed)
                var slice = greetingPCM.subdata(in: greetingOffset..<end)
                if slice.count < needed {
                    slice.append(Data(count: needed - slice.count))
                }
                greetingOffset = end
                result = slice
                if greetingOffset >= greetingPCM.count {
                    mode = .recordingMessage
                    finishCallback = onGreetingFinished
                    onGreetingFinished = nil
                }
            } else {
                mode = .recordingMessage
                finishCallback = onGreetingFinished
                onGreetingFinished = nil
                result = Data(count: needed)
            }
        case .recordingMessage:
            result = Data(count: original.count)
        }
        lock.unlock()
        finishCallback?()
        return result
    }
}

// MARK: - Smart Voicemail Controller

@MainActor
final class SmartVoicemailController: ObservableObject {
    static let shared = SmartVoicemailController()

    enum Phase: Equatable {
        case idle
        case armed
        case playingGreeting
        case recordingMessage
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var activeCallID: String?
    @Published private(set) var callerName: String = ""
    @Published private(set) var phoneNumber: String = ""
    @Published private(set) var listenLive: Bool = false
    @Published private(set) var recordingElapsed: Int = 0
    @Published private(set) var hasCustomGreeting: Bool = false
    @Published private(set) var customGreetingDuration: Double = 0
    @Published private(set) var isRecordingCustomGreeting: Bool = false
    @Published private(set) var customGreetingRecordElapsed: Int = 0
    @Published private(set) var isPreviewingGreeting: Bool = false

    var isScreeningActive: Bool {
        phase == .playingGreeting || phase == .recordingMessage
    }

    var onRequestAutoAnswer: ((String) async -> Void)?
    var onRequestHangup: (() async -> Void)?
    var onTakeOverCall: (() -> Void)?

    private nonisolated static let sharedAudioCore = VoicemailAudioCore()
    private var audioCore: VoicemailAudioCore { Self.sharedAudioCore }
    private var pendingAutoAnswerCallID: String?
    private var ringTimerTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var activeSIMLabel: String?
    private var currentCallTrackedIDs: Set<String> = []
    private var voicemailHandledCallIDs: Set<String> = []
    private var voicemailHandledOrder: [String] = []
    private var greetingRecorder: AVAudioRecorder?
    private var greetingRecordTimer: Task<Void, Never>?
    private var greetingPreviewPlayer: AVAudioPlayer?

    private init() {
        refreshCustomGreetingMetadata()
    }

    static var customGreetingURL: URL {
        CallRecordingEngine.storageDirectory().appendingPathComponent("voicemail-greeting.wav")
    }

    nonisolated static func interceptUplinkPCM(_ original: Data) -> Data {
        sharedAudioCore.interceptUplinkPCM(original)
    }

    nonisolated static var isMicSuppressed: Bool {
        sharedAudioCore.isMicSuppressed
    }

    nonisolated static var shouldMuteLocalPlayback: Bool {
        sharedAudioCore.shouldMuteLocalPlayback
    }

    nonisolated func interceptUplinkPCM(_ original: Data) -> Data {
        Self.sharedAudioCore.interceptUplinkPCM(original)
    }

    nonisolated var shouldMuteLocalPlayback: Bool {
        Self.sharedAudioCore.shouldMuteLocalPlayback
    }

    func isArmed(for callID: String) -> Bool {
        guard phase == .armed else { return false }
        return activeCallID == callID
            || currentCallTrackedIDs.contains(callID)
            || activeCallID?.isEmpty != false
    }

    func registerCallIDs(_ ids: [String?]) {
        for raw in ids {
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { continue }
            currentCallTrackedIDs.insert(trimmed)
            if voicemailHandledCallIDs.insert(trimmed).inserted {
                voicemailHandledOrder.append(trimmed)
            }
        }
        while voicemailHandledOrder.count > 64 {
            let oldest = voicemailHandledOrder.removeFirst()
            voicemailHandledCallIDs.remove(oldest)
        }
    }

    func wasHandledByVoicemail(callIDs: [String?]) -> Bool {
        if phase == .armed || isScreeningActive {
            for raw in callIDs {
                let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !trimmed.isEmpty, trimmed == activeCallID || currentCallTrackedIDs.contains(trimmed) {
                    return true
                }
            }
        }
        for raw in callIDs {
            let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, voicemailHandledCallIDs.contains(trimmed) {
                return true
            }
        }
        return false
    }

    func handleIncomingCallRinging(
        callID: String,
        callerName: String,
        phoneNumber: String,
        isKnownContact: Bool,
        simLabel: String?
    ) {
        guard !callID.isEmpty, phase == .idle else { return }
        guard SmartVoicemailPreferences.shouldAutoAnswer(isKnownContact: isKnownContact) else { return }
        if pendingAutoAnswerCallID == callID && ringTimerTask != nil { return }
        cancelPendingAutoAnswer()
        pendingAutoAnswerCallID = callID
        let delay = SmartVoicemailPreferences.ringDelaySeconds
        ringTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  self.pendingAutoAnswerCallID == callID,
                  self.phase == .idle else { return }
            self.pendingAutoAnswerCallID = nil
            self.ringTimerTask = nil
            self.armForCall(callID: callID, callerName: callerName, phoneNumber: phoneNumber, simLabel: simLabel)
            await self.onRequestAutoAnswer?(callID)
        }
    }

    func cancelPendingAutoAnswer() {
        ringTimerTask?.cancel()
        ringTimerTask = nil
        pendingAutoAnswerCallID = nil
    }

    func updateCaller(number: String, name: String?) {
        guard phase == .armed, !number.isEmpty else { return }
        phoneNumber = number
        callerName = name ?? number
    }

    func armForCall(
        callID: String,
        callerName: String,
        phoneNumber: String,
        simLabel: String?,
        additionalIDs: [String?] = []
    ) {
        cancelPendingAutoAnswer()
        self.activeCallID = callID
        self.callerName = callerName
        self.phoneNumber = phoneNumber
        self.activeSIMLabel = simLabel
        self.listenLive = !SmartVoicemailPreferences.silentScreening
        self.recordingElapsed = 0
        self.currentCallTrackedIDs.removeAll()
        registerCallIDs([callID] + additionalIDs)
        // Arm the lock-protected audio core IMMEDIATELY (before answer() starts any audio engine)
        // so iPhone microphone is never opened and caller audio never leaks locally during startup!
        audioCore.armBeforeAnswer(
            silentScreening: SmartVoicemailPreferences.silentScreening,
            listenLive: self.listenLive
        )
        self.phase = .armed
    }

    @discardableResult
    func beginScreeningIfArmed(callID: String, additionalIDs: [String?] = []) -> Bool {
        guard phase == .armed,
              (activeCallID == callID
                || currentCallTrackedIDs.contains(callID)
                || activeCallID?.isEmpty != false) else {
            cancelPendingAutoAnswer()
            return false
        }
        activeCallID = callID
        registerCallIDs([callID] + additionalIDs)
        phase = .playingGreeting
        recordingElapsed = 0
        let greetingPCM = buildGreetingPlusBeepPCM()
        let silent = SmartVoicemailPreferences.silentScreening
        audioCore.beginGreeting(pcm: greetingPCM, silentScreening: silent, listenLive: listenLive) {
            Task { @MainActor in
                SmartVoicemailController.shared.transitionToRecordingMessage()
            }
        }
        return true
    }

    private func transitionToRecordingMessage() {
        guard phase == .playingGreeting else { return }
        phase = .recordingMessage
        recordingElapsed = 0
        _ = CallRecordingEngine.shared.startRecording(
            kind: .voicemail,
            callerName: callerName,
            phoneNumber: phoneNumber,
            direction: "incoming",
            simLabel: activeSIMLabel
        )
        let limit = SmartVoicemailPreferences.maxDurationSeconds
        maxDurationTask?.cancel()
        maxDurationTask = Task { @MainActor [weak self] in
            for sec in 1...limit {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.phase == .recordingMessage else { return }
                self.recordingElapsed = sec
            }
            guard !Task.isCancelled, let self, self.phase == .recordingMessage else { return }
            await self.onRequestHangup?()
        }
    }

    func toggleListenLive() {
        listenLive.toggle()
        audioCore.setListenLive(listenLive)
    }

    func takeOverCall() {
        cancelPendingAutoAnswer()
        maxDurationTask?.cancel()
        maxDurationTask = nil
        let wasRecording = (phase == .recordingMessage)
        // User explicitly took over the call -> no longer a missed voicemail call.
        for id in currentCallTrackedIDs {
            voicemailHandledCallIDs.remove(id)
        }
        if let activeCallID {
            voicemailHandledCallIDs.remove(activeCallID)
        }
        currentCallTrackedIDs.removeAll()
        audioCore.reset()
        phase = .idle
        activeCallID = nil
        recordingElapsed = 0
        if wasRecording {
            _ = CallRecordingEngine.shared.stopRecording(discardIfShorterThan: 1.0)
        }
        onTakeOverCall?()
    }

    func handleCallEnded() {
        cancelPendingAutoAnswer()
        maxDurationTask?.cancel()
        maxDurationTask = nil
        let wasRecordingVoicemail = (phase == .recordingMessage)
        let savedName = callerName.isEmpty ? phoneNumber : callerName
        audioCore.reset()
        phase = .idle
        activeCallID = nil
        currentCallTrackedIDs.removeAll()
        recordingElapsed = 0
        if wasRecordingVoicemail {
            if let saved = CallRecordingEngine.shared.stopRecording(discardIfShorterThan: 0.9) {
                postNewVoicemailNotification(callerName: savedName, duration: Int(round(saved.durationSeconds)))
            }
        }
    }

    private func postNewVoicemailNotification(callerName: String, duration: Int) {
        let content = UNMutableNotificationContent()
        content.title = dashboardText("New Voicemail", "پیام صوتی جدید")
        content.body = dashboardText(
            "\(callerName) left a \(duration)s voicemail message.",
            "\(callerName) یک پیام صوتی \(duration) ثانیه‌ای برای شما گذاشت."
        )
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .active
        }
        let req = UNNotificationRequest(
            identifier: "itamas.voicemail.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Greeting PCM Synthesis & Custom Recording

    func refreshCustomGreetingMetadata() {
        let url = Self.customGreetingURL
        guard FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url) else {
            hasCustomGreeting = false
            customGreetingDuration = 0
            return
        }
        hasCustomGreeting = true
        customGreetingDuration = Double(file.length) / max(1, file.processingFormat.sampleRate)
    }

    func startRecordingCustomGreeting() throws {
        stopPreviewGreeting()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 8_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let url = Self.customGreetingURL
        try? FileManager.default.removeItem(at: url)
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.prepareToRecord()
        guard recorder.record(forDuration: 25.0) else {
            throw NSError(domain: "Voicemail", code: 1, userInfo: [
                NSLocalizedDescriptionKey: dashboardText("Microphone recording failed.", "شروع ضبط میکروفون ناموفق بود.")
            ])
        }
        greetingRecorder = recorder
        isRecordingCustomGreeting = true
        customGreetingRecordElapsed = 0
        greetingRecordTimer?.cancel()
        greetingRecordTimer = Task { @MainActor [weak self] in
            for sec in 1...25 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isRecordingCustomGreeting else { return }
                self.customGreetingRecordElapsed = sec
            }
            self?.stopRecordingCustomGreeting()
        }
    }

    func stopRecordingCustomGreeting() {
        greetingRecordTimer?.cancel()
        greetingRecordTimer = nil
        greetingRecorder?.stop()
        greetingRecorder = nil
        isRecordingCustomGreeting = false
        customGreetingRecordElapsed = 0
        refreshCustomGreetingMetadata()
    }

    func importCustomGreeting(from sourceURL: URL) throws {
        stopPreviewGreeting()
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let inputFile = try AVAudioFile(forReading: sourceURL)
        let targetSR: Double = 8_000
        let maxFrames = AVAudioFrameCount(targetSR * 25.0)
        guard let targetFloat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetSR, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inputFile.processingFormat, to: targetFloat) else {
            throw NSError(domain: "Voicemail", code: 2, userInfo: [
                NSLocalizedDescriptionKey: dashboardText("Could not convert audio file.", "تبدیل فایل صوتی ممکن نشد.")
            ])
        }
        let destURL = Self.customGreetingURL
        try? FileManager.default.removeItem(at: destURL)
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSR,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let outFile = try AVAudioFile(forWriting: destURL, settings: outSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var written: AVAudioFrameCount = 0
        var eof = false
        while written < maxFrames && !eof {
            let desired = min(AVAudioFrameCount(4096), maxFrames - written)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFloat, frameCapacity: desired) else { break }
            var err: NSError?
            let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
                guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFile.processingFormat, frameCapacity: 4096) else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try inputFile.read(into: inBuf)
                    if inBuf.frameLength == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuf
                } catch {
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let err { throw err }
            if outBuf.frameLength > 0 {
                try outFile.write(from: outBuf)
                written += outBuf.frameLength
            }
            if status == .endOfStream || outBuf.frameLength == 0 { eof = true }
        }
        refreshCustomGreetingMetadata()
    }

    func deleteCustomGreeting() {
        stopPreviewGreeting()
        try? FileManager.default.removeItem(at: Self.customGreetingURL)
        refreshCustomGreetingMetadata()
    }

    func previewGreeting() {
        stopPreviewGreeting()
        let pcm = buildGreetingPlusBeepPCM()
        var wav = CallRecordingAudioCore.makeWavHeader(dataBytes: UInt32(pcm.count), sampleRate: 8_000)
        wav.append(pcm)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: wav)
            player.volume = 0.95
            player.prepareToPlay()
            player.play()
            greetingPreviewPlayer = player
            isPreviewingGreeting = true
            let dur = player.duration
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((dur + 0.15) * 1000)))
                guard let self, self.greetingPreviewPlayer === player else { return }
                self.isPreviewingGreeting = false
                self.greetingPreviewPlayer = nil
            }
        } catch {
            isPreviewingGreeting = false
        }
    }

    func stopPreviewGreeting() {
        greetingPreviewPlayer?.stop()
        greetingPreviewPlayer = nil
        isPreviewingGreeting = false
    }

    private func buildGreetingPlusBeepPCM() -> Data {
        var result = Data()
        // Brief 0.25s lead-in silence so Android/carrier TX is fully open before the first syllable
        result.append(Data(count: 4_000))
        if let customPCM = load8kMonoPCM(from: Self.customGreetingURL), !customPCM.isEmpty {
            result.append(customPCM)
        } else {
            // Pleasant 3-note warm welcome chime when no personal greeting is recorded yet
            result.append(Self.synthesizeTonePCM(frequency: 523.25, duration: 0.22, amplitude: 0.38))
            result.append(Data(count: 800))
            result.append(Self.synthesizeTonePCM(frequency: 659.25, duration: 0.22, amplitude: 0.38))
            result.append(Data(count: 800))
            result.append(Self.synthesizeTonePCM(frequency: 783.99, duration: 0.34, amplitude: 0.40))
        }
        // 0.30s pause + unmistakable classic 1000 Hz voicemail beep (0.45s) + 0.10s tail
        result.append(Data(count: 4_800))
        result.append(Self.synthesizeTonePCM(frequency: 1_000.0, duration: 0.45, amplitude: 0.48))
        result.append(Data(count: 1_600))
        return result
    }

    private func load8kMonoPCM(from url: URL) -> Data? {
        guard FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8_000, channels: 1, interleaved: true) else {
            return nil
        }
        let estimated = AVAudioFrameCount(min(Double(file.length) * (8_000.0 / max(1, file.processingFormat.sampleRate)) + 1024, 8_000.0 * 26.0))
        guard estimated > 0,
              let outBuf = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: estimated) else { return nil }
        if file.processingFormat.sampleRate == 8_000 && file.processingFormat.channelCount == 1
            && file.processingFormat.commonFormat == .pcmFormatInt16 {
            try? file.read(into: outBuf)
        } else if let converter = AVAudioConverter(from: file.processingFormat, to: target) {
            var err: NSError?
            var consumed = false
            _ = converter.convert(to: outBuf, error: &err) { _, status in
                if consumed {
                    status.pointee = .endOfStream
                    return nil
                }
                consumed = true
                let cap = AVAudioFrameCount(min(file.length, 48_000 * 26))
                guard cap > 0, let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: cap) else {
                    status.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: inBuf)
                    status.pointee = inBuf.frameLength > 0 ? .haveData : .endOfStream
                    return inBuf.frameLength > 0 ? inBuf : nil
                } catch {
                    status.pointee = .endOfStream
                    return nil
                }
            }
        }
        guard outBuf.frameLength > 0, let ch = outBuf.int16ChannelData?[0] else { return nil }
        return Data(bytes: ch, count: Int(outBuf.frameLength) * 2)
    }

    private static func synthesizeTonePCM(frequency: Double, duration: Double, amplitude: Double) -> Data {
        let sr = 8_000.0
        let count = max(1, Int(sr * duration))
        let fade = min(count / 4, 80)
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sr
            var env = 1.0
            if i < fade { env = Double(i) / Double(max(1, fade)) }
            else if i > count - fade { env = Double(count - i) / Double(max(1, fade)) }
            let val = sin(2.0 * .pi * frequency * t) * amplitude * env
            samples[i] = Int16(max(-32767.0, min(32767.0, val * 32767.0)))
        }
        var data = Data(count: count * 2)
        data.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let bits = UInt16(bitPattern: samples[i])
                dst[i * 2] = UInt8(bits & 0xFF)
                dst[i * 2 + 1] = UInt8((bits >> 8) & 0xFF)
            }
        }
        return data
    }
}

// MARK: - SwiftUI Views: Recordings & Voicemail Inbox

struct CallRecordingsAndVoicemailView: View {
    @EnvironmentObject private var model: AppModel
    enum Scope {
        case recordings
        case voicemail
    }

    let scope: Scope
    @ObservedObject private var engine = CallRecordingEngine.shared
    @AppStorage(CallRecordingPreferences.modeKey) private var recordModeRaw = CallRecordingMode.manual.rawValue
    @State private var playingID: String?
    @State private var player: AVAudioPlayer?
    @State private var playbackProgress: Double = 0
    @State private var playbackTimer: Task<Void, Never>?
    @State private var showingClearAlert = false

    init(scope: Scope = .recordings) {
        self.scope = scope
    }

    private var filteredEntries: [CallRecordingEntry] {
        switch scope {
        case .recordings: return engine.entries.filter { $0.kind == .callRecording }
        case .voicemail: return engine.entries.filter { $0.kind == .voicemail }
        }
    }

    var body: some View {
        List {
            if scope == .recordings {
                Section {
                    Picker(dashboardText("Auto-Record Calls", "ضبط خودکار مکالمات"), selection: $recordModeRaw) {
                        ForEach(CallRecordingMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                } header: {
                    Text(dashboardText("Two-Way Call Recording", "ضبط مکالمه دوطرفه"))
                } footer: {
                    Text(dashboardText(
                        "Records both sides of the call clearly on your iPhone. You can also tap Record anytime on the active call screen.",
                        "صدای هر دو طرف مکالمه را به‌صورت شفاف روی خود آیفون ذخیره می‌کند. همچنین در حین مکالمه هر لحظه می‌توانید دکمه ضبط را بزنید."
                    ))
                }
            }

            Section {
                if filteredEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: scope == .voicemail ? "recordingtape" : "waveform.circle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(scope == .voicemail
                            ? dashboardText("No voicemail messages yet", "هنوز پیام صوتی‌ای ثبت نشده است")
                            : dashboardText("No call recordings yet", "هنوز مکالمه‌ای ضبط نشده است"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(filteredEntries) { entry in
                        recordingRow(entry)
                    }
                    .onDelete { offsets in
                        for index in offsets.sorted(by: >) where filteredEntries.indices.contains(index) {
                            let target = filteredEntries[index]
                            if playingID == target.id { stopPlayback() }
                            engine.delete(target)
                        }
                    }
                }
            } header: {
                Text(scope == .voicemail
                    ? dashboardText("Voicemail Messages", "پیام‌های صوتی")
                    : dashboardText("Saved Audio", "فایل‌های ذخیره‌شده"))
            }
        }
        .phoneReadingColumn()
        .navigationTitle(scope == .voicemail
            ? dashboardText("Voicemail Inbox", "صندوق پیام‌های صوتی")
            : dashboardText("Recordings", "ضبط مکالمات"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !filteredEntries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(dashboardText("Clear", "پاک کردن"), role: .destructive) {
                        showingClearAlert = true
                    }
                }
            }
        }
        .alert(dashboardText("Delete all items in this list?", "حذف همه فایل‌های این بخش؟"), isPresented: $showingClearAlert) {
            Button(dashboardText("Delete", "حذف"), role: .destructive) {
                stopPlayback()
                engine.clearAll(kind: scope == .voicemail ? .voicemail : .callRecording)
            }
            Button(dashboardText("Cancel", "انصراف"), role: .cancel) {}
        }
        .onDisappear { stopPlayback() }
    }

    private func callerTitle(for entry: CallRecordingEntry) -> String {
        guard entry.kind == .voicemail else { return entry.callerName }
        let number = entry.phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        if !number.isEmpty, let name = model.contacts.contact(for: number)?.name, !name.isEmpty {
            return name
        }
        let saved = entry.callerName.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["", "unknown", "unknown number", "ناشناس"].contains(saved.lowercased()) {
            return number.isEmpty ? dashboardText("Unknown", "ناشناس") : number
        }
        return saved
    }

    @ViewBuilder
    private func recordingRow(_ entry: CallRecordingEntry) -> some View {
        let isPlaying = (playingID == entry.id)
        let url = engine.fileURL(for: entry)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 11) {
                Button {
                    togglePlayback(for: entry)
                } label: {
                    Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(entry.kind == .voicemail ? .purple : .red)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if entry.isUnread {
                            Circle().fill(.blue).frame(width: 8, height: 8)
                        }
                        Text(callerTitle(for: entry))
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        Text(entry.kind == .voicemail
                            ? dashboardText("Voicemail", "منشی")
                            : dashboardText("Call", "مکالمه"))
                            .font(.caption2.bold())
                            .foregroundStyle(entry.kind == .voicemail ? .purple : .red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((entry.kind == .voicemail ? Color.purple : Color.red).opacity(0.12), in: Capsule())
                    }
                    HStack(spacing: 6) {
                        Text(Self.formatDate(entry.startedAt))
                        Text("·")
                        Text(Self.formatDuration(entry.durationSeconds)).monospacedDigit()
                        if let sim = entry.simLabel, !sim.isEmpty {
                            Text("·")
                            Text(sim)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body)
                        .foregroundStyle(.blue)
                        .padding(6)
                }
                .buttonStyle(.plain)
            }

            if isPlaying {
                ProgressView(value: playbackProgress)
                    .tint(entry.kind == .voicemail ? .purple : .red)
            }
        }
        .padding(.vertical, 4)
    }

    private func togglePlayback(for entry: CallRecordingEntry) {
        if playingID == entry.id {
            stopPlayback()
            return
        }
        stopPlayback()
        engine.markRead(entry)
        let url = engine.fileURL(for: entry)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(contentsOf: url)
            p.volume = 1.0
            p.prepareToPlay()
            p.play()
            player = p
            playingID = entry.id
            playbackProgress = 0
            playbackTimer = Task { @MainActor [weak p] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let p, p.isPlaying else { break }
                    playbackProgress = p.duration > 0 ? min(1, p.currentTime / p.duration) : 0
                }
                if playingID == entry.id {
                    stopPlayback()
                }
            }
        } catch {
            stopPlayback()
        }
    }

    private func stopPlayback() {
        playbackTimer?.cancel()
        playbackTimer = nil
        player?.stop()
        player = nil
        playingID = nil
        playbackProgress = 0
    }

    private static func formatDuration(_ sec: Double) -> String {
        let total = max(0, Int(round(sec)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func formatDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: L10n.effectiveLanguage == .fa ? "fa_IR" : "en_US")
        fmt.dateStyle = .short
        fmt.timeStyle = .short
        return fmt.string(from: date)
    }
}

// MARK: - SwiftUI View: Smart Voicemail Settings

struct SmartVoicemailSettingsView: View {
    @ObservedObject private var vm = SmartVoicemailController.shared
    @ObservedObject private var recorder = CallRecordingEngine.shared
    @AppStorage(SmartVoicemailPreferences.enabledKey) private var enabled = false
    @AppStorage(SmartVoicemailPreferences.ringDelayKey) private var ringDelay = 18
    @AppStorage(SmartVoicemailPreferences.maxDurationKey) private var maxDuration = 45
    @AppStorage(SmartVoicemailPreferences.filterModeKey) private var filterModeRaw = VoicemailFilterMode.allIncoming.rawValue
    @AppStorage(SmartVoicemailPreferences.silentScreeningKey) private var silentScreening = true
    @State private var showingImporter = false
    @State private var greetingError: String?

    var body: some View {
        List {
            Section {
                Toggle(isOn: $enabled) {
                    Label(
                        dashboardText("Auto-Answer with Voicemail", "پاسخ‌گویی خودکار منشی تلفنی"),
                        systemImage: "recordingtape"
                    )
                }
                if enabled {
                    Picker(dashboardText("Answer Calls From", "پاسخ‌گویی به تماس‌های"), selection: $filterModeRaw) {
                        ForEach(VoicemailFilterMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    Picker(dashboardText("Answer After Ringing", "پاسخ خودکار پس از"), selection: $ringDelay) {
                        Text(dashboardText("10 seconds", "۱۰ ثانیه")).tag(10)
                        Text(dashboardText("15 seconds", "۱۵ ثانیه")).tag(15)
                        Text(dashboardText("18 seconds", "۱۸ ثانیه")).tag(18)
                        Text(dashboardText("25 seconds", "۲۵ ثانیه")).tag(25)
                        Text(dashboardText("30 seconds", "۳۰ ثانیه")).tag(30)
                    }
                }
                Picker(dashboardText("Max Voicemail Length", "حداکثر مدت پیام صوتی"), selection: $maxDuration) {
                    Text(dashboardText("30 seconds", "۳۰ ثانیه")).tag(30)
                    Text(dashboardText("45 seconds", "۴۵ ثانیه")).tag(45)
                    Text(dashboardText("60 seconds", "۶۰ ثانیه")).tag(60)
                }
                Toggle(isOn: $silentScreening) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dashboardText("Silent Screening", "ضبط بی‌صدا روی آیفون"))
                        Text(dashboardText(
                            "Keep iPhone silent while recording a voicemail. You can still tap Listen Live or Take Over on screen.",
                            "هنگام ضبط پیغام توسط منشی، صدای تماس‌گیرنده از آیفون پخش نشود. هر لحظه می‌توانید «گوش دادن زنده» یا «برداشتن تماس» را بزنید."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(dashboardText("Voicemail", "منشی تلفنی"))
            } footer: {
                Text(dashboardText(
                    "Even when Auto-Answer is off, you can always tap «Send to Voicemail» manually on any incoming call screen.",
                    "حتی وقتی پاسخ‌گویی خودکار خاموش باشد، روی صفحهٔ هر تماس ورودی می‌توانید به‌صورت دستی دکمه «ارسال به منشی تلفنی» را بزنید."
                ))
            }

            Section {
                Button {
                    greetingError = nil
                    if vm.isRecordingCustomGreeting {
                        vm.stopRecordingCustomGreeting()
                    } else {
                        do {
                            try vm.startRecordingCustomGreeting()
                        } catch {
                            greetingError = error.localizedDescription
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        DashboardIcon(
                            symbol: vm.isRecordingCustomGreeting ? "stop.fill" : "mic.fill",
                            color: vm.isRecordingCustomGreeting ? .red : .purple
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.isRecordingCustomGreeting
                                ? dashboardText("Stop Recording (\(vm.customGreetingRecordElapsed)s)", "توقف ضبط (\(vm.customGreetingRecordElapsed) ثانیه)")
                                : (vm.hasCustomGreeting
                                    ? dashboardText("Re-record Your Voice Greeting", "ضبط مجدد پیام با صدای خودتان")
                                    : dashboardText("Record Your Voice Greeting", "ضبط پیام خوش‌آمدگویی با صدای خودتان")))
                                .foregroundStyle(vm.isRecordingCustomGreeting ? .red : .primary)
                            Text(vm.hasCustomGreeting
                                ? dashboardText(String(format: "Saved personal greeting (%.1fs) + voicemail beep", vm.customGreetingDuration),
                                                String(format: "پیام شخصی ذخیره شد (%.1f ثانیه) + بوق منشی", vm.customGreetingDuration))
                                : dashboardText("Using default welcome chime + beep", "فعلاً صدای پیش‌فرض + بوق منشی پخش می‌شود"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button {
                    if vm.isPreviewingGreeting {
                        vm.stopPreviewGreeting()
                    } else {
                        vm.previewGreeting()
                    }
                } label: {
                    Label(
                        vm.isPreviewingGreeting
                            ? dashboardText("Stop Preview", "توقف پیش‌شنیدن")
                            : dashboardText("Preview Greeting & Beep", "پیش‌شنیدن پیام خوش‌آمدگویی و بوق"),
                        systemImage: vm.isPreviewingGreeting ? "stop.circle" : "play.circle"
                    )
                }
                .disabled(vm.isRecordingCustomGreeting)

                Button {
                    greetingError = nil
                    showingImporter = true
                } label: {
                    Label(
                        dashboardText("Choose Greeting Audio from Files", "انتخاب فایل پیام خوش‌آمدگویی از Files"),
                        systemImage: "folder.badge.plus"
                    )
                }
                .disabled(vm.isRecordingCustomGreeting)

                if vm.hasCustomGreeting {
                    Button(role: .destructive) {
                        vm.deleteCustomGreeting()
                    } label: {
                        Label(
                            dashboardText("Delete Personal Greeting", "حذف پیام شخصی (بازگشت به پیش‌فرض)"),
                            systemImage: "trash"
                        )
                    }
                    .disabled(vm.isRecordingCustomGreeting)
                }

                if let greetingError {
                    Text(greetingError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text(dashboardText("Voicemail Greeting", "پیام خوش‌آمدگویی منشی"))
            }

            Section {
                NavigationLink {
                    CallRecordingsAndVoicemailView(scope: .voicemail)
                } label: {
                    HStack(spacing: 12) {
                        DashboardIcon(symbol: "tray.full.fill", color: .purple)
                        Text(dashboardText("Voicemail Inbox", "صندوق پیام‌های صوتی"))
                            .foregroundStyle(.primary)
                        Spacer()
                        let vmCount = recorder.entries.filter { $0.kind == .voicemail }.count
                        if vmCount > 0 {
                            Text("\(vmCount)")
                                .font(.caption.bold())
                                .foregroundStyle(.purple)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.purple.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
        }
        .phoneReadingColumn()
        .navigationTitle(dashboardText("Voicemail", "منشی تلفنی"))
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    try vm.importCustomGreeting(from: url)
                } catch {
                    greetingError = error.localizedDescription
                }
            case .failure(let error):
                greetingError = error.localizedDescription
            }
        }
        .onDisappear {
            vm.stopRecordingCustomGreeting()
            vm.stopPreviewGreeting()
        }
    }
}
