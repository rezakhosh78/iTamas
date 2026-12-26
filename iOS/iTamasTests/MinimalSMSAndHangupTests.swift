import Foundation
import XCTest
import UIKit
@testable import iTamas

final class RecentCallGroupingUpgradeTests: XCTestCase {
    private func record(_ id: String, _ number: String?, _ time: Double) -> CallRecord {
        CallRecord(id: id, index: 0, direction: "incoming", state: "ended", number: number,
            startedAt: Date(timeIntervalSince1970: time), updatedAt: Date(timeIntervalSince1970: time + 30),
            endedAt: Date(timeIntervalSince1970: time + 30), missed: false)
    }
    func testGroupingPreservesEveryRecordAndSortsLatest() {
        let records = [record("a", "+86 138-0013-8000", 1), record("b", "13800138000", 3),
            record("c", "+1 3800138000", 2), record("d", nil, 4), record("e", nil, 5)]
        let groups = RecentCallGroup.grouped(records)
        XCTAssertEqual(groups.count, 4)
        XCTAssertEqual(groups.first?.latest.id, "e")
        XCTAssertEqual(groups.first { $0.id == "13800138000" }?.records.map(\.id), ["b", "a"])
        XCTAssertEqual(Set(groups.flatMap { $0.records.map(\.id) }), Set(records.map(\.id)))
    }
    func testLegacySIMIndexAndMissingUpdatePreserveRecordedSIM() {
        var historical = record("a", "10086", 1)
        historical.slotID = 1
        XCTAssertEqual(historical.recordedSIMLabel(slots: []), "SIM 2")
        var update = record("a", "10086", 1)
        update.slotID = -1
        XCTAssertNil(update.recordedSIMLabel(slots: []))
        XCTAssertEqual(update.preservingHistoryEvidence(from: historical).recordedSIMLabel(slots: []), "SIM 2")
        update.slotIndex = 0
        XCTAssertEqual(update.recordedSIMLabel(slots: []), "SIM 1")
    }

    func testNotificationRoutesByAgentAndCallBeforeNumberFallback() {
        let a = record("shared", "10086", 1).scopedHistory(to: "a")
        let b = record("shared", "10010", 2).scopedHistory(to: "b")
        let target = RecentCallNotificationDestination(["agent_id": "b", "call_id": "shared"])
        XCTAssertNil(target.groupID(in: [a]))
        XCTAssertEqual(target.groupID(in: [a, b]), "10010")
        let fallback = RecentCallNotificationDestination(["agent_id": "a", "number": "10086"])
        XCTAssertEqual(fallback.groupID(in: [a, b]), "10086")
    }

    func testCountryPrefixesAndServiceNumbersAreNeverSuffixMerged() {
        XCTAssertNotEqual(RecentCallGroup.normalizedNumber("+44 20 1234 5678"), RecentCallGroup.normalizedNumber("02012345678"))
        XCTAssertEqual(RecentCallGroup.normalizedNumber("+86 13800138000"), "13800138000")
        XCTAssertNotEqual(RecentCallGroup.normalizedNumber("12345678"), RecentCallGroup.normalizedNumber("87654321"))
        XCTAssertEqual(RecentCallGroup.normalizedNumber("10086#1"), "10086#1")
    }
    @MainActor func testGroupDeletionPersistsWithoutDeletingOtherNumbers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LocalHistoryStore(directoryURL: directory)
        let calls = [record("a", "+86 13800138000", 1), record("b", "13800138000", 2), record("c", "10086", 3)]
        XCTAssertTrue(store.saveCallHistory(calls))
        let model = AppModel(historyStore: store)
        model.callHistory = calls
        let group = try XCTUnwrap(RecentCallGroup.grouped(calls).first { $0.records.count == 2 })
        model.deleteCallHistory(ids: group.recordIDs)
        XCTAssertEqual(model.callHistory.map(\.id), ["c"])
        XCTAssertEqual(LocalHistoryStore(directoryURL: directory).loadCallHistory().map(\.id), ["c"])
    }
    func testScopedHistoryPreservesReliableConnectionTime() {
        var call = record("a", "10086", 1)
        call.connectedAt = Date(timeIntervalSince1970: 11)
        XCTAssertEqual(call.scopedHistory(to: "fixture-agent").connectedDuration, 20)
    }
    func testMissedAndLegacyRecordsNeverInventDuration() {
        var call = record("a", "10086", 1)
        XCTAssertNil(call.connectedDuration)
        call.connectedAt = Date(timeIntervalSince1970: 11)
        XCTAssertEqual(call.connectedDuration, 20)
        let missed = CallRecord(id: "m", index: 0, direction: "incoming", state: "ended", number: nil,
            startedAt: call.startedAt, updatedAt: call.updatedAt, endedAt: call.endedAt, missed: true, connectedAt: call.connectedAt)
        XCTAssertNil(missed.connectedDuration)
    }
}


final class CallbackSIMDialChoiceTests: XCTestCase {
    private var slots: [AndroidSIMSlot] {
        try! JSONDecoder().decode([AndroidSIMSlot].self, from: Data("""
        [{"id":"voice-one","label":"SIM 1","slot_index":0},{"id":"voice-two","label":"SIM 2","slot_index":1}]
        """.utf8))
    }
    func testBothExplicitSlotsKeepOriginalCallbackNumber() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "+8613800138000", slots: slots)
        for slot in slots { XCTAssertTrue(request.permits(agentID: "A", liveSlots: slots, slotID: slot.id, callInProgress: false)) }
        XCTAssertEqual(request.number, "+8613800138000")
    }
    func testRemovedSIMAndDeviceSwitchCannotDialAnotherCard() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "10086", slots: slots)
        XCTAssertFalse(request.permits(agentID: "B", liveSlots: slots, slotID: "voice-two", callInProgress: false))
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: [slots[0]], slotID: "voice-two", callInProgress: false))
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: slots, slotID: "unknown", callInProgress: false))
    }
    func testIncomingCallBlocksPendingCallback() {
        let request = CallbackSIMDialRequest(agentID: "A", number: "10086", slots: slots)
        XCTAssertFalse(request.permits(agentID: "A", liveSlots: slots, slotID: "voice-one", callInProgress: true))
    }
}


final class SMSCodeHighlightTests: XCTestCase {
    func testAutoFillScopedKeysAndExpiry() throws {
        let now = Date()
        let first = SMSMessage(sender: "Bank", content: "OTP: 314159", code: nil, timestamp: now,
                               deliveryID: "one", sourceAgentID: "A")
        var second = first
        second.deliveryID = "two"
        var otherPhone = first
        otherPhone.sourceAgentID = "B"
        XCTAssertEqual(Set([first, second, otherPhone].map { OTPBridge.key($0.id) }).count, 3)
        let entry = try XCTUnwrap(OTPBridge.entry(id: first.id, sender: first.sender,
            body: first.content, hint: nil, date: now))
        XCTAssertTrue(entry.usable(at: now.addingTimeInterval(299)))
        XCTAssertFalse(entry.usable(at: now.addingTimeInterval(300)))
        XCTAssertNil(OTPBridge.entry(id: first.id, sender: first.sender, body: first.content,
            hint: nil, date: now.addingTimeInterval(-360)))
        XCTAssertEqual(OTPBridge.domain("Login\n@site.example #314159", code: "314159"), "site.example")
        XCTAssertNil(OTPBridge.domain("https://site.example/314159", code: "314159"))
        XCTAssertNil(OTPBridge.domain("@site.example #314159", code: "314150"))
    }

    func testMixedOTPMessagesAndFalseHints() {
        XCTAssertEqual(SMSVerificationCodeExtractor.preferred(
            body: "کد پیگیری: ۷۶۵۴۳۲\nرمز پویا: ۰۱ ۲۳ ۴۵\nمبلغ: ۵۰۰۰۰ ریال", hint: "765432"), "012345")
        XCTAssertEqual(SMSVerificationCodeExtractor.extract(from: "کد ورود: ٠ ١ ٢ ٣ ٤ ٥"), "012345")
        XCTAssertEqual(SMSVerificationCodeExtractor.extract(from: "OTP: A7K9M2"), "A7K9M2")
        XCTAssertNil(SMSVerificationCodeExtractor.preferred(body: "شماره سفارش: 123456", hint: "123456"))
        XCTAssertNil(SMSVerificationCodeExtractor.preferred(body: "کد تخفیف 123456", hint: "123456"))
    }

    func testMissingBackendCodeStillHighlightsContextualCode() {
        for text in ["Your verification code:123456, Do Not Leak", "Dynamic code for123456", "Confirmation code 123456", "Your security code: 123456", "123456 It is your captcha", "Your OTP is 123456"] {
            XCTAssertEqual(SMSCodeHighlight.match(in: text)?.code, "123456", text)
        }
    }
    func testOrdersPhonesAndLongNumbersAreNotCodes() {
        for text in ["Order No. 123456", "Logistic single12345678", "Call13800138000", "Verification code12345678901", "Your barcode is 123456", "The verification code has been sent to13800138000", "code for order 123456"] {
            XCTAssertNil(SMSCodeHighlight.match(in: text), text)
        }
        XCTAssertEqual(SMSCodeHighlight.match(in: "Order20261104, Verification code123456")?.code, "123456")
    }
    @MainActor func testRenderedCodeHasHighlightAndCopyLinkWithoutChangingBody() throws {
        let original = "Test the code:123456, Do Not Leak"
        let result = try XCTUnwrap(SMSCodeHighlight.renderedBody(in: original, outgoing: false))
        let range = try XCTUnwrap(SMSCodeHighlight.match(in: original)?.range)
        XCTAssertEqual(result.text.string, original)
        XCTAssertNotNil(result.text.attribute(.backgroundColor, at: range.location, effectiveRange: nil))
        XCTAssertEqual((result.text.attribute(.link, at: range.location, effectiveRange: nil) as? URL)?.absoluteString, "airsim-code://copy/123456")
        XCTAssertNil(SMSCodeHighlight.renderedBody(in: "Order No.123456", outgoing: false))
    }
    func testUnicodeRangePointsToOnlyTheCode() {
        let text = "📩Test the code:654321The link https://example.com"
        let match = SMSCodeHighlight.match(in: text)
        XCTAssertEqual(match.map { (text as NSString).substring(with: $0.range) }, "654321")
    }
}


final class PhoneContentSearchTests: XCTestCase {
    func testSMSMatchesContactNumberAndOlderBody() {
        let messages = [SMSMessage(sender: "+8613800138000", content: "Early Express Pickup Code", code: nil, timestamp: Date(timeIntervalSince1970: 1)),
            SMSMessage(sender: "+8613800138000", content: "Latest SMS", code: nil, timestamp: Date(timeIntervalSince1970: 2))]
        for query in ["Little King", "138 0013", "Express", ""] {
            XCTAssertTrue(PhoneContentSearch.smsMatches(sender: "+8613800138000", contactName: "Little King", messages: messages, query: query))
        }
        XCTAssertFalse(PhoneContentSearch.smsMatches(sender: "+8613800138000", contactName: "Little King", messages: messages, query: "It doesn't exist"))
    }
    func testNumberFormattingAndSearchDoNotMutateRecords() {
        XCTAssertTrue(PhoneContentSearch.numberMatches("13800138000", query: "+86 138-0013"))
        XCTAssertTrue(PhoneContentSearch.numberMatches("+86 138 0013 8000", query: "0013"))
        XCTAssertFalse(PhoneContentSearch.numberMatches("13800138000", query: "Order138"))
        XCTAssertFalse(PhoneContentSearch.numberMatches(nil, query: "138"))
        XCTAssertTrue(PhoneContentSearch.numberMatches(nil, query: "  "))
    }
}


final class PhoneRegionLookupTests: XCTestCase {
    func testBundledOfflineDataAndFormatting() {
        XCTAssertNotNil(PhoneRegionLookup.table, "Offline data must be shipped in the app")
        for number in ["13800138000", "+86 138-0013-8000", "008613800138000", "8613800138000"] {
            XCTAssertEqual(PhoneRegionLookup.region(for: number), "Beijing", number)
        }
        XCTAssertEqual(PhoneRegionLookup.region(for: "01062503000"), "Beijing")
        XCTAssertEqual(PhoneRegionLookup.region(for: "+86 21 68123456"), "Shanghai")
    }
    func testServicesInternationalAndMalformedNumbersRemainUnknown() {
        for number in ["10086", "110", "4001234567", "+864001234567", "+14155552671", "+85221234567", "138001380001234", "13800138000#", "private"] {
            XCTAssertNil(PhoneRegionLookup.region(for: number), number)
        }
        XCTAssertNil(PhoneRegionLookup.region(for: nil))
        XCTAssertNil(PhoneRegionLookup.Table(data: Data("bad".utf8)))
    }
    func testCStyleKeepsUnknownSIMUnknown() {
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "13800138000", slotIndex: 1), "SIM 2")
        XCTAssertNil(PhoneRegionLookup.infoLine(number: "13800138000", slotIndex: nil))
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "10086", slotIndex: 0), "SIM 1")
        XCTAssertNil(PhoneRegionLookup.infoLine(number: "10086", slotIndex: nil))
    }
}

final class PhoneRegion178RegressionTests: XCTestCase {
    func testMissingMobilePrefixAndServiceCategories() {
        XCTAssertEqual(PhoneRegionLookup.region(for: "17800159951"), "Beijing")
        XCTAssertNil(PhoneRegionLookup.infoLine(number: "17800159951", slotIndex: nil))
        XCTAssertEqual(PhoneRegionLookup.infoLine(number: "+86 95588", slotIndex: 0), "SIM 1")
        XCTAssertEqual(PhoneRegionLookup.serviceDescription(for: "008696110"), "Domestic 96 Service number")
        for value in ["911", "999", "912345", "+9595588", "009695588", "955881234567", "95abc"] {
            XCTAssertNil(PhoneRegionLookup.serviceDescription(for: value), value)
        }
    }
}

final class History181Tests: XCTestCase {
    func testHistoryEvidenceSurvivesLegacyRefreshAndSIMScoping() {
        let date = Date(timeIntervalSince1970: 100)
        var observed = CallRecord(id: "a", index: 0, direction: "incoming", state: "ended", number: "10086", startedAt: date, updatedAt: date, endedAt: date, missed: true)
        observed.slotIndex = 1
        let scoped = observed.scopedHistory(to: "device")
        XCTAssertEqual(scoped.slotIndex, 1)
        var legacy = observed; legacy.missed = false; legacy.slotIndex = nil
        let merged = legacy.preservingHistoryEvidence(from: observed)
        XCTAssertTrue(merged.missed); XCTAssertEqual(merged.slotIndex, 1)
        legacy.connectedAt = date
        XCTAssertFalse(legacy.preservingHistoryEvidence(from: observed).missed)
        let store = LocalHistoryStore(directoryURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertTrue(store.saveCallHistory([merged]))
        XCTAssertEqual(store.unseenMissedCallIDs(in: [merged]), [merged.id])
        XCTAssertTrue(store.markMissedCallsSeen([merged]))
        XCTAssertTrue(store.unseenMissedCallIDs(in: [merged]).isEmpty)
        XCTAssertTrue(store.loadCallHistory().first!.missed)
    }
}

final class IncomingSIM183Tests: XCTestCase {
    func testLateSIMMetadataUpdatesSameSessionWithoutSecondRing() throws {
        var registry = DeviceCallRegistry()
        var event = DeviceCallEvent(agentID: "A", callID: "call", state: .ringing, transport: .vowlan, transportEpoch: 1)
        _ = registry.apply(event)
        let key = try XCTUnwrap(registry.key(agentID: "A", callID: "call"))
        event.slotIndex = 1
        XCTAssertEqual(registry.apply(event), [.update(key)])
        XCTAssertEqual(registry.latestEvent(for: key)?.slotIndex, 1)
        XCTAssertEqual(registry.ringing, [key])
        XCTAssertTrue(registry.apply(event).isEmpty)
        event.slotIndex = -1
        XCTAssertTrue(registry.apply(event).isEmpty)
        XCTAssertEqual(registry.latestEvent(for: key)?.slotIndex, 1)
    }
}

final class PresentationSIM184Tests: XCTestCase {
    func testFinalPresentationPreservesBothSIMsAndDevice() throws {
        for slot in [0, 1] {
            var store = CallLifecycleStore()
            let date = Date(), uuid = UUID()
            _ = store.apply(.init(callID: "call", callUUID: uuid, generation: 1, state: .ringing, source: .agent, timestamp: date, traceID: nil, failure: nil))
            var record = CallRecord(id: "call", index: 0, direction: "incoming", state: "incoming", number: nil, startedAt: date, updatedAt: date, endedAt: nil, missed: false)
            record.slotIndex = slot; record.slotID = slot; record.sourceAgentID = "actual-device"
            let rendered = try XCTUnwrap(store.presentationRecord(from: record))
            XCTAssertEqual(rendered.slotIndex, slot)
            XCTAssertEqual(rendered.slotID, slot)
            XCTAssertEqual(rendered.sourceAgentID, "actual-device")
        }
    }
}

final class PR33NotificationTests: XCTestCase {
    func testNotificationIdentityDoesNotCrossDevicesOrGenerations() {
        let base: [AnyHashable: Any] = ["agent_id": "a", "call_id": "call", "generation": 1, "call_uuid": "u"]
        XCTAssertTrue(CallNotificationTruth.matches(base, base))
        for (key, value) in [("agent_id", "b"), ("call_id", "other"), ("call_uuid", "v")] {
            var other = base; other[key] = value
            XCTAssertFalse(CallNotificationTruth.matches(base, other))
        }
        var next = base; next["generation"] = 2
        XCTAssertFalse(CallNotificationTruth.matches(base, next))
        XCTAssertFalse(CallNotificationTruth.matches(["call_id": "call"], base))
        XCTAssertTrue(CallNotificationTruth.matches(["agent_id": "a", "call_id": "call"], base))
    }
    func testOnlyExplicitUnansweredIncomingTerminalIsMissed() {
        let now = Date()
        var call = CallRecord(id: "c", index: 0, direction: "incoming", state: "ended", number: "10086",
            startedAt: now, updatedAt: now, endedAt: now, missed: true)
        XCTAssertTrue(CallNotificationTruth.isMissed(call))
        call.connectedAt = now
        XCTAssertFalse(CallNotificationTruth.isMissed(call))
        XCTAssertFalse(CallNotificationTruth.isMissedPush(["event": "call_owner", "phase": "ended"]))
        XCTAssertTrue(CallNotificationTruth.isMissedPush(["event": "call_owner", "phase": "ended",
            "direction": "incoming", "missed": true, "notification_status": "missed"]))
    }
    func testNoticeIncludesNumberAndSIMWithoutDuplicateName() {
        XCTAssertEqual(CallNotificationTruth.body(number: "10086", callerName: "Operators", slotIndex: 1), "Operators · 10086 · SIM 2")
        XCTAssertEqual(CallNotificationTruth.body(number: "10086", callerName: "10086", slotIndex: -1), "10086")
    }
}

final class PR33CarrierPreferenceTests: XCTestCase {
    func testDefaultUpgradeAndExplicitOptOut() {
        let name = "pr33.preferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(CarrierRingbackPreference.isEnabled(defaults: defaults))
        defaults.set(false, forKey: CarrierRingbackPreference.key)
        XCTAssertFalse(CarrierRingbackPreference.isEnabled(defaults: defaults))
    }
    func testReceiveOnlyNeverAuthorizesAnsweredIncomingOrEndedAudio() {
        for enabled in [false, true] {
            for outgoing in [false, true] {
                for state: CallLifecycleState in [.idle, .ringing, .connecting, .active, .ended, .failed] {
                    XCTAssertEqual(CarrierRingbackPreference.allowsReceiveOnly(enabled: enabled, outgoing: outgoing, state: state),
                        enabled && outgoing && state == .connecting)
                }
            }
        }
    }
}
