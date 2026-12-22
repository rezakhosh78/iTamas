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

    struct CallImportSummary {
        let records: [CallRecord]
        let addedCount: Int
        let updatedCount: Int
        let duplicatesRemoved: Int
    }

    func importCallHistoryWithSummary(
        _ records: [CallRecord],
        maxLiveRecords: Int = 500
    ) -> CallImportSummary? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        _ = readAttentionState()
        guard let existingRecords = readCallHistorySnapshot() else { return nil }

        // First clean up any pre-existing live + imported duplicate call pairs on disk.
        let cleaned = Self.reconcileExistingImportCallDuplicates(existingRecords)
        var merged = cleaned.records
        let duplicatesRemoved = cleaned.removedCount

        // Deduplicate incoming batch by exact ID while preserving richer metadata.
        var incomingByID: [String: CallRecord] = [:]
        for record in records {
            if let prior = incomingByID[record.id] {
                incomingByID[record.id] = Self.mergeImportedCall(into: prior, from: record).record
            } else {
                incomingByID[record.id] = record
            }
        }
        let dedupedIncoming = incomingByID.values.sorted {
            $0.startedAt == $1.startedAt ? $0.id > $1.id : $0.startedAt > $1.startedAt
        }

        // Enforce 1-to-1 matching so distinct real calls to the same number within
        // 2 minutes (separate Android CallLog row IDs) remain distinct.
        var indexByExactID: [String: Int] = [:]
        indexByExactID.reserveCapacity(merged.count)
        for (idx, call) in merged.enumerated() {
            indexByExactID[call.id] = idx
        }
        var matchedIndices = Set<Int>()
        var addedCount = 0
        var updatedCount = 0

        for incoming in dedupedIncoming {
            if let exactIdx = indexByExactID[incoming.id], !matchedIndices.contains(exactIdx) {
                matchedIndices.insert(exactIdx)
                let outcome = Self.mergeImportedCall(into: merged[exactIdx], from: incoming)
                if outcome.changed {
                    merged[exactIdx] = outcome.record
                    updatedCount += 1
                }
                continue
            }

            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude
            for (idx, existing) in merged.enumerated() {
                guard !matchedIndices.contains(idx),
                      Self.isCrossSourceEquivalentCall(existing, incoming) else { continue }
                let delta = abs(existing.startedAt.timeIntervalSince(incoming.startedAt))
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = idx
                }
            }

            if let matchIdx = bestIndex {
                matchedIndices.insert(matchIdx)
                let outcome = Self.mergeImportedCall(into: merged[matchIdx], from: incoming)
                if outcome.changed {
                    merged[matchIdx] = outcome.record
                    updatedCount += 1
                }
            } else {
                let newIndex = merged.count
                merged.append(incoming)
                indexByExactID[incoming.id] = newIndex
                matchedIndices.insert(newIndex)
                addedCount += 1
            }
        }

        let sorted = merged.sorted {
            $0.updatedAt == $1.updatedAt ? $0.id > $1.id : $0.updatedAt > $1.updatedAt
        }
        let retained = Set(sorted.prefix(max(0, maxLiveRecords)).map(\.id))
        let finalRecords = sorted.filter { $0.importedFromAndroid == true || retained.contains($0.id) }
        guard save(finalRecords, to: callHistoryURL) else { return nil }
        return CallImportSummary(
            records: finalRecords,
            addedCount: addedCount,
            updatedCount: updatedCount,
            duplicatesRemoved: duplicatesRemoved
        )
    }

    static func absorbImportedCallDuplicates(
        byID: inout [String: CallRecord],
        incoming: [CallRecord]
    ) -> [CallRecord] {
        guard !incoming.isEmpty, !byID.isEmpty else { return incoming }
        var result = incoming
        var consumedImportedIDs = Set<String>()
        for idx in result.indices {
            let live = result[idx]
            guard !isHistoryImportCall(live) else { continue }
            var bestID: String?
            var bestDelta = Double.greatestFiniteMagnitude
            for (existingID, existing) in byID {
                guard !consumedImportedIDs.contains(existingID),
                      isHistoryImportCall(existing),
                      isCrossSourceEquivalentCall(existing, live) else { continue }
                let delta = abs(existing.startedAt.timeIntervalSince(live.startedAt))
                if delta < bestDelta {
                    bestDelta = delta
                    bestID = existingID
                }
            }
            if let matchID = bestID, let imported = byID[matchID] {
                consumedImportedIDs.insert(matchID)
                // Preserve live identity, timestamps, and outcome while inheriting missing metadata.
                var enriched = live
                if enriched.connectedAt == nil, let importedConnected = imported.connectedAt {
                    enriched.connectedAt = importedConnected
                }
                if enriched.slotIndex.map({ $0 >= 0 }) != true, let importedSlot = imported.slotIndex, importedSlot >= 0 {
                    enriched.slotIndex = importedSlot
                }
                if enriched.slotID.map({ $0 >= 0 }) != true, let importedSub = imported.slotID, importedSub >= 0 {
                    enriched.slotID = importedSub
                }
                if (enriched.sourceAgentID?.isEmpty ?? true), let agent = imported.sourceAgentID, !agent.isEmpty {
                    enriched.sourceAgentID = agent
                }
                result[idx] = enriched
            }
        }
        for id in consumedImportedIDs {
            byID.removeValue(forKey: id)
        }
        return result
    }

    private func readCallHistorySnapshot() -> [CallRecord]? {
        do {
            let data = try Data(contentsOf: callHistoryURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([CallRecord].self, from: data)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            Self.log("Failed to read call history; preserving file instead of overwriting")
            return nil
        }
    }

    static func isHistoryImportCall(_ call: CallRecord) -> Bool {
        call.importedFromAndroid == true
            || call.androidID?.hasPrefix("android-history-call:") == true
            || call.sourceCallID?.hasPrefix("android-history-call:") == true
            || call.id.hasPrefix("android-history-call:")
    }

    private static func normalizedCallNumberKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let digits = value.compactMap { $0.wholeNumberValue }.map(String.init).joined()
        guard !digits.isEmpty,
              value.allSatisfy({ $0.isNumber || "+ -().\u{00a0}".contains($0) }) else {
            return value.lowercased()
        }
        if digits.count == 14, digits.hasPrefix("0098") { return "0" + String(digits.dropFirst(4)) }
        if digits.count == 12, digits.hasPrefix("98") { return "0" + String(digits.dropFirst(2)) }
        if digits.count == 13, digits.hasPrefix("861") { return String(digits.dropFirst(2)) }
        return digits
    }

    private static func isCrossSourceEquivalentCall(_ existing: CallRecord, _ incoming: CallRecord) -> Bool {
        let existingAgent = existing.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingAgent = incoming.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !existingAgent.isEmpty, !incomingAgent.isEmpty, existingAgent != incomingAgent {
            return false
        }
        let existingIsImport = isHistoryImportCall(existing)
        let incomingIsImport = isHistoryImportCall(incoming)
        // Two distinct Android CallLog SQLite rows are genuinely separate calls.
        if existingIsImport && incomingIsImport {
            let existingKey = existing.androidID ?? existing.sourceCallID ?? existing.id
            let incomingKey = incoming.androidID ?? incoming.sourceCallID ?? incoming.id
            if existingKey != incomingKey { return false }
        }
        // Two distinct live call records must also stay distinct.
        if !existingIsImport && !incomingIsImport && existing.id != incoming.id {
            return false
        }
        guard existing.direction == incoming.direction else { return false }
        let existingNum = normalizedCallNumberKey(existing.number)
        let incomingNum = normalizedCallNumberKey(incoming.number)
        guard existingNum == incomingNum else { return false }
        let delta = abs(existing.startedAt.timeIntervalSince(incoming.startedAt))
        let maxDelta: TimeInterval = (existingNum == nil) ? 15 : crossSourceTimestampTolerance
        guard delta <= maxDelta else { return false }
        if existing.missed != incoming.missed {
            // Allow matching rejected incoming calls where Android CallLog sets missed=false
            // and duration=0 while live Telecom reports missed=true with no connect time.
            guard delta <= 10, existing.connectedAt == nil, incoming.connectedAt == nil else {
                return false
            }
        }
        return true
    }

    private static func mergeImportedCall(into existing: CallRecord, from incoming: CallRecord) -> (record: CallRecord, changed: Bool) {
        var updated = existing
        var changed = false
        let existingAgent = updated.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingAgent = incoming.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingAgent.isEmpty, !incomingAgent.isEmpty {
            updated.sourceAgentID = incomingAgent
            changed = true
        }
        if updated.connectedAt == nil, let incomingConnected = incoming.connectedAt {
            updated.connectedAt = incomingConnected
            changed = true
        }
        if updated.slotIndex.map({ $0 >= 0 }) != true, let incomingSlot = incoming.slotIndex, incomingSlot >= 0 {
            updated.slotIndex = incomingSlot
            changed = true
        }
        if updated.slotID.map({ $0 >= 0 }) != true, let incomingSub = incoming.slotID, incomingSub >= 0 {
            updated.slotID = incomingSub
            changed = true
        }
        if updated.direction == "incoming", updated.isTerminal, updated.connectedAt != nil, updated.missed {
            updated.missed = false
            changed = true
        }
        return (updated, changed)
    }

    private static func reconcileExistingImportCallDuplicates(_ records: [CallRecord]) -> (records: [CallRecord], removedCount: Int) {
        var liveCalls: [CallRecord] = []
        var importedCalls: [CallRecord] = []
        for call in records {
            if isHistoryImportCall(call) {
                importedCalls.append(call)
            } else {
                liveCalls.append(call)
            }
        }
        guard !liveCalls.isEmpty, !importedCalls.isEmpty else { return (records, 0) }
        var matchedLive = Set<Int>()
        var keptImported: [CallRecord] = []
        var removedCount = 0
        for imported in importedCalls {
            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude
            for (idx, live) in liveCalls.enumerated() {
                guard !matchedLive.contains(idx), isCrossSourceEquivalentCall(live, imported) else { continue }
                let delta = abs(live.startedAt.timeIntervalSince(imported.startedAt))
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = idx
                }
            }
            if let matchIdx = bestIndex {
                matchedLive.insert(matchIdx)
                liveCalls[matchIdx] = mergeImportedCall(into: liveCalls[matchIdx], from: imported).record
                removedCount += 1
            } else {
                keptImported.append(imported)
            }
        }
        return (liveCalls + keptImported, removedCount)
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
        var normalized = records.map(canonical)
        // If a live delivery arrives for an SMS that was already imported via Android
        // history export (`android-history-sms:...`), replace the imported row cleanly
        // (inheriting its SIM label if missing) so live sync never creates a duplicate.
        var baseMessages = state.messages.map(canonical)
        var consumedImportedIndices = Set<Int>()
        for idx in normalized.indices {
            guard normalized[idx].importedFromAndroid != true,
                  !Self.isHistoryImportID(normalized[idx].deliveryID) else { continue }
            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude
            for (existingIndex, existing) in baseMessages.enumerated() {
                guard !consumedImportedIndices.contains(existingIndex),
                      existing.importedFromAndroid == true || Self.isHistoryImportID(existing.deliveryID),
                      Self.isCrossSourceEquivalent(existing, normalized[idx]) else { continue }
                let delta = abs(existing.timestamp.timeIntervalSince(normalized[idx].timestamp))
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = existingIndex
                }
            }
            if let match = bestIndex {
                consumedImportedIndices.insert(match)
                let existingSlot = baseMessages[match].simSlot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let incomingSlot = normalized[idx].simSlot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if incomingSlot.isEmpty, !existingSlot.isEmpty {
                    normalized[idx].simSlot = existingSlot
                }
            }
        }
        if !consumedImportedIndices.isEmpty {
            baseMessages = baseMessages.enumerated().compactMap { consumedImportedIndices.contains($0.offset) ? nil : $0.element }
        }
        let sorted = SMSHistoryPolicy.deduplicated(baseMessages + normalized)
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


    struct SMSImportSummary {
        let messages: [SMSMessage]
        let addedCount: Int
        let updatedCount: Int
        let duplicatesRemoved: Int
    }

    func importMessages(_ records: [SMSMessage]) -> [SMSMessage]? {
        importMessagesWithSummary(records)?.messages
    }

    func importMessagesWithSummary(_ records: [SMSMessage]) -> SMSImportSummary? {
        Self.messageLock.lock(); defer { Self.messageLock.unlock() }
        guard var state = readMessageState() else { return nil }
        // Explicit Android history import must clear prior local deletion tombstones
        // for the imported records (including tombstones created by "Clear all SMS"
        // in older builds) so the imported SMS history is restored into Messages.
        for message in records {
            let keys = Self.deletionKeys(message).union(Self.visibilityKeys(message))
            state.deletedKeys.subtract(keys)
            state.legacyDeletedKeys?.subtract(keys)
            if message.sourceAgentID?.isEmpty == false {
                var unscoped = message
                unscoped.sourceAgentID = nil
                let unscopedKeys = Self.deletionKeys(unscoped).union(Self.visibilityKeys(unscoped))
                state.deletedKeys.subtract(unscopedKeys)
                state.legacyDeletedKeys?.subtract(unscopedKeys)
            }
        }

        // First clean up any pre-existing live + imported duplicate pairs already on disk.
        let cleaned = Self.reconcileExistingImportDuplicates(state.messages)
        var merged = cleaned.messages
        let duplicatesRemoved = cleaned.removedCount

        // Deduplicate incoming batch by exact ID while preserving non-empty SIM labels.
        let dedupedIncoming = SMSHistoryPolicy.deduplicated(records)
            .sorted { $0.timestamp == $1.timestamp ? $0.id > $1.id : $0.timestamp > $1.timestamp }

        // Index existing exact IDs for fast lookup and enforce 1-to-1 matching so
        // genuinely distinct identical OTPs from Android are never collapsed together.
        var indexByExactID: [String: Int] = [:]
        indexByExactID.reserveCapacity(merged.count)
        for (idx, msg) in merged.enumerated() {
            indexByExactID[msg.id] = idx
        }
        var matchedIndices = Set<Int>()
        var addedCount = 0
        var updatedCount = 0

        for incoming in dedupedIncoming {
            if let exactIdx = indexByExactID[incoming.id], !matchedIndices.contains(exactIdx) {
                matchedIndices.insert(exactIdx)
                let outcome = Self.mergeImported(into: merged[exactIdx], from: incoming)
                if outcome.changed {
                    merged[exactIdx] = outcome.message
                    updatedCount += 1
                }
                continue
            }

            // Match against an existing live incoming SMS (`android-sms-...`), iPhone-sent
            // outgoing SMS (`deliveryID == nil`), or legacy unscoped record from the same
            // device so re-importing updates in place instead of creating duplicates.
            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude
            for (idx, existing) in merged.enumerated() {
                guard !matchedIndices.contains(idx),
                      Self.isCrossSourceEquivalent(existing, incoming) else { continue }
                let delta = abs(existing.timestamp.timeIntervalSince(incoming.timestamp))
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = idx
                }
            }

            if let matchIdx = bestIndex {
                matchedIndices.insert(matchIdx)
                let oldID = merged[matchIdx].id
                let outcome = Self.mergeImported(into: merged[matchIdx], from: incoming)
                if outcome.changed {
                    merged[matchIdx] = outcome.message
                    if outcome.message.id != oldID {
                        indexByExactID.removeValue(forKey: oldID)
                        indexByExactID[outcome.message.id] = matchIdx
                    }
                    updatedCount += 1
                }
            } else {
                let newIndex = merged.count
                merged.append(incoming)
                indexByExactID[incoming.id] = newIndex
                matchedIndices.insert(newIndex)
                addedCount += 1
            }
        }

        // Imported rows are intrinsically read, including immediately after restart.
        state.messages = SMSHistoryPolicy.deduplicated(merged)
            .filter { Self.isVisible($0, in: state) }
            .sorted { $0.timestamp == $1.timestamp ? $0.id > $1.id : $0.timestamp > $1.timestamp }
        guard writeMessageState(state) else { return nil }
        return SMSImportSummary(
            messages: state.messages,
            addedCount: addedCount,
            updatedCount: updatedCount,
            duplicatesRemoved: duplicatesRemoved
        )
    }

    private static let crossSourceTimestampTolerance: TimeInterval = 120

    private static func isAndroidHistoryImportID(_ deliveryID: String?) -> Bool {
        deliveryID?.hasPrefix("android-history-sms:") == true
    }

    private static func isIPhoneHistoryImportID(_ deliveryID: String?) -> Bool {
        deliveryID?.hasPrefix("iphone-history-sms:") == true
    }

    private static func isHistoryImportID(_ deliveryID: String?) -> Bool {
        isAndroidHistoryImportID(deliveryID) || isIPhoneHistoryImportID(deliveryID)
    }

    private static func normalizedSenderKey(_ sender: String) -> String {
        let value = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.compactMap { $0.wholeNumberValue }.map(String.init).joined()
        guard !digits.isEmpty,
              value.allSatisfy({ $0.isNumber || "+ -().\u{00a0}".contains($0) }) else {
            return value.lowercased()
        }
        if digits.count == 14, digits.hasPrefix("0098") { return "0" + String(digits.dropFirst(4)) }
        if digits.count == 12, digits.hasPrefix("98") { return "0" + String(digits.dropFirst(2)) }
        return digits
    }

    private static func normalizedContentKey(_ content: String) -> String {
        content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isCrossSourceEquivalent(_ existing: SMSMessage, _ incoming: SMSMessage) -> Bool {
        let existingAgent = existing.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingAgent = incoming.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !existingAgent.isEmpty, !incomingAgent.isEmpty, existingAgent != incomingAgent {
            return false
        }
        // Two distinct rows from the SAME history export DB (both Android or both iPhone)
        // are genuine separate SMS messages (e.g. identical OTPs sent twice) and must stay
        // distinct. Cross-source imports (Android history vs iPhone Messages) CAN match!
        let existingIsAndroidImport = isAndroidHistoryImportID(existing.deliveryID)
        let incomingIsAndroidImport = isAndroidHistoryImportID(incoming.deliveryID)
        let existingIsIPhoneImport = isIPhoneHistoryImportID(existing.deliveryID)
        let incomingIsIPhoneImport = isIPhoneHistoryImportID(incoming.deliveryID)
        if existingIsAndroidImport && incomingIsAndroidImport && existing.deliveryID != incoming.deliveryID {
            return false
        }
        if existingIsIPhoneImport && incomingIsIPhoneImport && existing.deliveryID != incoming.deliveryID {
            return false
        }
        let existingIsImport = existingIsAndroidImport || existingIsIPhoneImport
        let incomingIsImport = incomingIsAndroidImport || incomingIsIPhoneImport
        // Two distinct live delivery IDs (neither from Android history export) must also stay distinct.
        let existingHasLiveID = !(existing.deliveryID ?? "").isEmpty && !existingIsImport
        let incomingHasLiveID = !(incoming.deliveryID ?? "").isEmpty && !incomingIsImport
        if existingHasLiveID && incomingHasLiveID && existing.deliveryID != incoming.deliveryID {
            return false
        }
        guard existing.isOutgoing == incoming.isOutgoing else { return false }
        guard abs(existing.timestamp.timeIntervalSince(incoming.timestamp)) <= crossSourceTimestampTolerance else {
            return false
        }
        guard normalizedSenderKey(existing.sender) == normalizedSenderKey(incoming.sender) else {
            return false
        }
        return normalizedContentKey(existing.content) == normalizedContentKey(incoming.content)
    }

    private static func mergeImported(into existing: SMSMessage, from incoming: SMSMessage) -> (message: SMSMessage, changed: Bool) {
        var updated = existing
        var changed = false
        // Upgrade a no-ID record (e.g. iPhone-sent outgoing SMS) to the authoritative Android history ID
        // so future imports match by exact ID; preserve existing live `android-sms-...` delivery IDs.
        if (updated.deliveryID?.isEmpty ?? true), let nextID = incoming.deliveryID, !nextID.isEmpty {
            updated.deliveryID = nextID
            changed = true
        }
        let existingAgent = updated.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingAgent = incoming.sourceAgentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if existingAgent.isEmpty, !incomingAgent.isEmpty {
            updated.sourceAgentID = incomingAgent
            changed = true
        }
        let existingSlot = updated.simSlot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let incomingSlot = incoming.simSlot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !incomingSlot.isEmpty, (existingSlot.isEmpty || (updated.importedFromAndroid == true && existingSlot != incomingSlot)) {
            updated.simSlot = incomingSlot
            changed = true
        }
        return (updated, changed)
    }

    private static func reconcileExistingImportDuplicates(_ messages: [SMSMessage]) -> (messages: [SMSMessage], removedCount: Int) {
        var liveOrSent: [SMSMessage] = []
        var importedOnly: [SMSMessage] = []
        for msg in messages {
            if msg.importedFromAndroid == true || isHistoryImportID(msg.deliveryID) {
                importedOnly.append(msg)
            } else {
                liveOrSent.append(msg)
            }
        }
        guard !liveOrSent.isEmpty, !importedOnly.isEmpty else { return (messages, 0) }
        var matchedLive = Set<Int>()
        var keptImported: [SMSMessage] = []
        var removedCount = 0
        for imported in importedOnly {
            var bestIndex: Int?
            var bestDelta = Double.greatestFiniteMagnitude
            for (idx, live) in liveOrSent.enumerated() {
                guard !matchedLive.contains(idx), isCrossSourceEquivalent(live, imported) else { continue }
                let delta = abs(live.timestamp.timeIntervalSince(imported.timestamp))
                if delta < bestDelta {
                    bestDelta = delta
                    bestIndex = idx
                }
            }
            if let matchIdx = bestIndex {
                matchedLive.insert(matchIdx)
                liveOrSent[matchIdx] = mergeImported(into: liveOrSent[matchIdx], from: imported).message
                removedCount += 1
            } else {
                keptImported.append(imported)
            }
        }
        return (liveOrSent + keptImported, removedCount)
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
            // Only tombstone live deliveries so background sync cannot resurrect them.
            // Imported Android history rows are only added by explicit user import.
            if message.importedFromAndroid != true {
                state.deletedKeys.formUnion(Self.deletionKeys(message))
                if message.deliveryID?.isEmpty != false {
                    state.legacyDeletedKeys = (state.legacyDeletedKeys ?? []).union(Self.deletionKeys(message))
                }
            }
        }
        state.messages = state.messages.filter { !ids.contains($0.id) && Self.isVisible($0, in: state) }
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
