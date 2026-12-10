import Foundation
import CryptoKit

/// Responsible for keeping call logs and text messages local to your phone, not relying on whether the module is online or not.
final class LocalHistoryStore {
    // Background push persistence and the foreground model use separate store instances.
    private static let messageLock = NSRecursiveLock()
    // Shared by foreground and notification delegates. Rebuild after every committed
    // history change so background BLE delivery can check eligibility without disk I/O.
    private static var alertIndexes: [URL: (ids: Set<String>, deleted: Set<String>, legacy: Set<String>)] = [:]

    private func indexAlerts(_ state: MessageState) {
        Self.alertIndexes[messagesURL] = (Set(state.messages.compactMap(\.deliveryID)),
            state.deletedKeys, state.legacyDeletedKeys ?? [])
    }

    func canNotifyBeforeIngestion(_ message: SMSMessage) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard let index = Self.alertIndexes[messagesURL], let id = message.deliveryID,
              !id.isEmpty, message.sourceAgentID?.isEmpty == false, !index.ids.contains(id) else { return false }
        var legacy = message
        legacy.sourceAgentID = nil
        return [message, legacy].allSatisfy {
            Self.visibilityKeys($0).isDisjoint(with: index.deleted)
                && Self.deletionKeys($0).isDisjoint(with: index.legacy)
        }
    }

    private struct AttentionState: Codable {
        var readMessages: Set<String> = []
        var explicitlyUnreadMessages: Set<String>? = nil
        var legacyReadMessages: Set<String> = []
        var seenCalls: Set<String> = []
        mutating func read(_ messages: [SMSMessage]) {
            for message in messages where !message.isOutgoing {
                let keys = LocalHistoryStore.visibilityKeys(message)
                readMessages.formUnion(keys)
                explicitlyUnreadMessages?.subtract(keys)
                if message.deliveryID?.isEmpty != false {
                    legacyReadMessages.formUnion(LocalHistoryStore.deletionKeys(message))
                }
            }
        }
        mutating func markUnread(_ messages: [SMSMessage]) {
            for message in messages where !message.isOutgoing {
                let keys = LocalHistoryStore.visibilityKeys(message)
                explicitlyUnreadMessages = (explicitlyUnreadMessages ?? []).union(keys)
                readMessages.subtract(keys)
                legacyReadMessages.subtract(LocalHistoryStore.deletionKeys(message))
            }
        }
    }
    private struct MessageState: Codable {
        var messages: [SMSMessage]
        var deletedKeys: Set<String>
        // Genuine no-ID deletions also suppress the same old SMS after an Agent adds delivery IDs.
        var legacyDeletedKeys: Set<String>? = nil
        // Migrated read state commits atomically with scoped records and tombstones.
        var migratedReadKeys: Set<String>? = nil
        // Hash of legacy delivery ID -> proven owner. Used only while the
        // current directory still confirms that unique producer.
        var legacyAliasOwners: [String: String]? = nil
        // Deliveries received without a unique producer remain ambiguous even
        // if the user later removes/re-pairs devices and the directory shrinks.
        var ambiguousLegacyKeys: Set<String>? = nil
    }
    private let fileManager: FileManager
    private let directoryURL: URL
    private let callHistoryURL: URL
    private let messagesURL: URL
    private let attentionURL: URL

    init(fileManager: FileManager = .default, directoryURL: URL? = nil) {
        self.fileManager = fileManager
        let durableRoot = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
        let resolvedDirectoryURL = directoryURL
            ?? durableRoot.appendingPathComponent("iTamas", isDirectory: true)
        self.directoryURL = resolvedDirectoryURL
        callHistoryURL = resolvedDirectoryURL.appendingPathComponent("call-history.json")
        messagesURL = resolvedDirectoryURL.appendingPathComponent("messages.json")
        attentionURL = resolvedDirectoryURL.appendingPathComponent("history-attention.json")

        do {
            try fileManager.createDirectory(
                at: resolvedDirectoryURL,
                withIntermediateDirectories: true,
                attributes: nil
            )
        } catch {
            // Local caching cannot block calls and texts; subsequent writes continue to log if they fail.
            Self.log("Failed to create local history directory:\(error.localizedDescription)")
        }
    }

    func loadCallHistory() -> [CallRecord] {
        load(CallRecord.self, from: callHistoryURL) ?? []
    }

    func loadMessages() -> [SMSMessage] { messageSnapshot() ?? [] }

    /// nil denotes unreadable storage; an empty array is a valid empty inbox.
    func messageSnapshot() -> [SMSMessage]? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard let state = readMessageState() else { return nil }
        if Self.alertIndexes[messagesURL] == nil { indexAlerts(state) }
        return state.messages
    }

    @discardableResult
    func saveCallHistory(_ records: [CallRecord]) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        _ = readAttentionState() // Migrate old history before inserting new records.
        return save(records, to: callHistoryURL)
    }

    struct SMSIngestion {
        let messages: [SMSMessage]
        let newMessages: [SMSMessage]
        let acceptedMessageIDs: Set<String>
        let changed: Bool
    }

    /// The caller holds a current pairing snapshot across this synchronous transaction.
    /// Unknown records gain a scope only beside a matching authenticated delivery.
    func ingestMessages(_ records: [SMSMessage], legacySourceAgentID: String? = nil,
                        recordAmbiguity: Bool = true) -> SMSIngestion? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        let attention = readAttentionState()
        guard var state = readMessageState() else { return nil }
        let before = state.messages
        let combined = state.messages + records
        if recordAmbiguity && legacySourceAgentID == nil {
            for message in records where message.sourceAgentID?.isEmpty != false && message.deliveryID?.isEmpty == false {
                state.ambiguousLegacyKeys = (state.ambiguousLegacyKeys ?? []).union(Self.visibilityKeys(message))
            }
        }
        var scopedDeliveries = Set<String>()
        var aliases = state.legacyAliasOwners
        if let source = legacySourceAgentID, !source.isEmpty, attention != nil,
           !combined.contains(where: { $0.sourceAgentID?.isEmpty == false && $0.sourceAgentID != source }) {
            for message in combined where !message.isOutgoing {
                guard let id = message.deliveryID, !id.isEmpty else { continue }
                var legacy = message; legacy.sourceAgentID = nil
                let key = Self.visibilityKeys(legacy).first!
                guard !(state.ambiguousLegacyKeys ?? []).contains(key) else { continue }
                let previousOwner = aliases?[key]
                guard previousOwner == nil || previousOwner == source else { continue }
                if message.sourceAgentID == source || previousOwner == source {
                    scopedDeliveries.insert(id)
                    if previousOwner == nil {
                        if aliases == nil { aliases = [:] }
                        aliases?[key] = source
                    }
                }
            }
        }
        state.legacyAliasOwners = aliases
        func canonical(_ message: SMSMessage) -> SMSMessage {
            var copy = message
            if !copy.isOutgoing, copy.sourceAgentID?.isEmpty != false,
               let id = copy.deliveryID, scopedDeliveries.contains(id) { copy.sourceAgentID = legacySourceAgentID }
            return copy
        }
        // Include deleted/read legacy records even when their bodies are no longer stored.
        // Only the exact stable delivery key is transferred, never a content fingerprint.
        for message in combined where message.sourceAgentID == legacySourceAgentID && !message.isOutgoing {
            guard let id = message.deliveryID, scopedDeliveries.contains(id) else { continue }
            var legacy = message; legacy.sourceAgentID = nil
            if !state.deletedKeys.isEmpty, !Self.visibilityKeys(legacy).isDisjoint(with: state.deletedKeys) {
                state.deletedKeys.formUnion(Self.visibilityKeys(message))
            }
            if let attention, !attention.readMessages.isEmpty,
               !Self.visibilityKeys(legacy).isDisjoint(with: attention.readMessages) {
                if state.migratedReadKeys == nil { state.migratedReadKeys = [] }
                state.migratedReadKeys?.formUnion(Self.visibilityKeys(message))
            }
        }
        let oldIDs = Set(state.messages.map { canonical($0).id })
        let normalized = records.map(canonical)
        let sorted = SMSHistoryPolicy.deduplicated(combined.map(canonical))
            .filter { Self.isVisible($0, in: state) }.sorted { $0.timestamp > $1.timestamp }
        let recentIDs = Set(sorted.prefix(2_000).map(\.id))
        state.messages = sorted.filter { $0.importedFromAndroid == true || recentIDs.contains($0.id) }
        let retained = Set(state.messages.map(\.id))
        let accepted = Set(zip(records, normalized).compactMap { original, mapped in
            retained.contains(mapped.id) || !Self.isVisible(mapped, in: state) ? original.id : nil
        })
        guard writeMessageState(state) else { return nil }
        let delivered = Set(normalized.map(\.id))
        return SMSIngestion(messages: state.messages,
            newMessages: state.messages.filter { delivered.contains($0.id) && !oldIDs.contains($0.id) },
            acceptedMessageIDs: accepted, changed: before != state.messages)
    }


    func importMessages(_ records: [SMSMessage]) -> [SMSMessage]? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readMessageState() else { return nil }
        // Imported rows are intrinsically read, including immediately after restart.
        state.messages = SMSHistoryPolicy.deduplicated(state.messages + records)
            .filter { Self.isVisible($0, in: state) }.sorted { $0.timestamp > $1.timestamp }
        guard writeMessageState(state) else { return nil }
        return state.messages
    }

    func removeImportedMessages() -> [SMSMessage]? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readMessageState() else { return nil }
        state.messages.removeAll { $0.importedFromAndroid == true }
        guard writeMessageState(state) else { return nil }
        return state.messages
    }

    @discardableResult
    func saveMessages(_ records: [SMSMessage]) -> Bool { ingestMessages(records, recordAmbiguity: false) != nil }

    func visibleMessages(_ records: [SMSMessage]) -> [SMSMessage] {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard let state = readMessageState() else { return [] }
        return records.filter { Self.isVisible($0, in: state) }
    }

    @discardableResult
    func deleteMessages(ids: Set<String>, from records: [SMSMessage]) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readMessageState() else { return false }
        let requested = (records + state.messages).filter { ids.contains($0.id) }
        for message in requested + Self.migratedActionTargets(requested, in: state) {
            state.deletedKeys.formUnion(Self.deletionKeys(message))
            if message.deliveryID?.isEmpty != false {
                state.legacyDeletedKeys = (state.legacyDeletedKeys ?? []).union(Self.deletionKeys(message))
            }
        }
        state.messages = state.messages.filter { Self.isVisible($0, in: state) }
            .sorted { $0.timestamp > $1.timestamp }
        return writeMessageState(state)
    }

    /// A UI action may have captured the legacy row before a background migration.
    /// Do not alias a legacy row that is still present: it may be another producer.
    private static func migratedActionTargets(_ records: [SMSMessage], in state: MessageState) -> [SMSMessage] {
        records.compactMap { message in
            guard message.sourceAgentID?.isEmpty != false, message.deliveryID?.isEmpty == false,
                  !state.messages.contains(where: { $0.id == message.id }),
                  let key = visibilityKeys(message).first, !(state.ambiguousLegacyKeys ?? []).contains(key),
                  let source = state.legacyAliasOwners?[key] else { return nil }
            var scoped = message; scoped.sourceAgentID = source
            return state.messages.first { $0.id == scoped.id }
        }
    }

    private static func deletionKeys(_ message: SMSMessage) -> Set<String> {
        // Hash legacy fingerprints: an SMS id can itself contain the number and complete body.
        let legacy = message.scopedIdentity("\(message.sender)\u{0}\(Int64(message.timestamp.timeIntervalSince1970.rounded(.down)))\u{0}\(message.content)\u{0}\(message.direction?.rawValue ?? "incoming")")
        return Set([message.id, legacy].map {
            hexDigest($0)
        })
    }

    private static func attentionCallKey(_ call: CallRecord) -> String {
        let identity = "\(call.sourceAgentID ?? "")\u{0}\(call.androidID ?? call.sourceCallID ?? call.id)"
        return hexDigest(identity)
    }

    /// Existing history has no read information: baseline it once, before new
    /// push/local deliveries are saved. Never turn a corrupt file into empty state.
    private func readAttentionState() -> AttentionState? {
        do {
            return try JSONDecoder().decode(AttentionState.self, from: Data(contentsOf: attentionURL))
        } catch CocoaError.fileReadNoSuchFile {
            guard let existingMessages = readMessageState()?.messages else { return nil }
            var state = AttentionState()
            state.read(existingMessages)
            state.seenCalls = Set(loadCallHistory().filter { $0.missed && $0.endedAt != nil }.map(Self.attentionCallKey))
            return writeAttentionState(state) ? state : nil
        } catch { return nil }
    }

    private func writeAttentionState(_ state: AttentionState) -> Bool {
        do {
            try JSONEncoder().encode(state).write(to: attentionURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }

    func unreadMessageIDs(in records: [SMSMessage]) -> Set<String> {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard let state = readAttentionState() else { return [] }
        let readKeys = state.readMessages.union(readMessageState()?.migratedReadKeys ?? [])
        return Set(SMSHistoryPolicy.deduplicated(records).filter { message in
            guard !message.isOutgoing else { return false }
            let keys = Self.visibilityKeys(message)
            if !keys.isDisjoint(with: state.explicitlyUnreadMessages ?? []) { return true }
            guard message.importedFromAndroid != true else { return false }
            return keys.isDisjoint(with: readKeys)
                && Self.deletionKeys(message).isDisjoint(with: state.legacyReadMessages)
        }.map(\.id))
    }

    func unseenMissedCallIDs(in records: [CallRecord]) -> Set<String> {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard let state = readAttentionState() else { return [] }
        return Set(records.filter {
            $0.importedFromAndroid != true && $0.missed && $0.direction == "incoming" && $0.endedAt != nil
                && !state.seenCalls.contains(Self.attentionCallKey($0))
        }.map(\.id))
    }

    @discardableResult
    func markMessagesRead(_ records: [SMSMessage]) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readAttentionState() else { return false }
        state.read(records)
        if let messages = readMessageState() { state.read(Self.migratedActionTargets(records, in: messages)) }
        return writeAttentionState(state)
    }

    @discardableResult
    func markMessagesUnread(_ records: [SMSMessage]) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readAttentionState() else { return false }
        state.markUnread(records)
        return writeAttentionState(state)
    }

    @discardableResult
    func markMissedCallsSeen(_ records: [CallRecord]) -> Bool {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readAttentionState() else { return false }
        state.seenCalls.formUnion(records.filter { $0.missed && $0.endedAt != nil }.map(Self.attentionCallKey))
        return writeAttentionState(state)
    }

    private static func hexDigest(_ identity: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        let digest = SHA256.hash(data: Data(identity.utf8))
        var bytes: [UInt8] = []
        bytes.reserveCapacity(64)
        for byte in digest {
            bytes.append(digits[Int(byte >> 4)])
            bytes.append(digits[Int(byte & 0x0f)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func visibilityKeys(_ message: SMSMessage) -> Set<String> {
        if let id = message.deliveryID, !id.isEmpty {
            // A different stable delivery ID always denotes a different SMS, even for identical OTPs.
            return [hexDigest(message.id)]
        }
        return deletionKeys(message)
    }

    private static func isVisible(_ message: SMSMessage, in state: MessageState) -> Bool {
        if !state.deletedKeys.isEmpty, !visibilityKeys(message).isDisjoint(with: state.deletedKeys) {
            return false
        }
        guard let legacyKeys = state.legacyDeletedKeys, !legacyKeys.isEmpty else { return true }
        return deletionKeys(message).isDisjoint(with: legacyKeys)
    }

    private func readMessageState() -> MessageState? {
        do {
            let data = try Data(contentsOf: messagesURL)
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            if let state = try? decoder.decode(MessageState.self, from: data) { return state }
            return MessageState(messages: try decoder.decode([SMSMessage].self, from: data), deletedKeys: [])
        } catch CocoaError.fileReadNoSuchFile {
            return MessageState(messages: [], deletedKeys: [])
        } catch {
            Self.log("Failed to read SMS history; reserved file and not overwrite delete mark")
            return nil
        }
    }

    private func writeMessageState(_ state: MessageState) -> Bool {
        do {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(state).write(to: messagesURL, options: [.atomic])
            indexAlerts(state)
            return true
        } catch {
            Self.log("Writing SMS History Fails")
            return false
        }
    }

    private func load<Element: Decodable>(_ type: Element.Type, from url: URL) -> [Element]? {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([Element].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            Self.log("Read Local History Failed (\(url.lastPathComponent)): \(error.localizedDescription)")
            return nil
        }
    }

    private func save<Element: Encodable>(_ records: [Element], to url: URL) -> Bool {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            // Atoms are written into temporary files and replaced targets, avoiding power failure leaving half a JSON file.
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            Self.log("Write Local History Failed (\(url.lastPathComponent)): \(error.localizedDescription)")
            return false
        }
    }

    private static func log(_ message: String) {
#if DEBUG
        print(String(describing: "[iTamas LocalHistory] \(message)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }
}
