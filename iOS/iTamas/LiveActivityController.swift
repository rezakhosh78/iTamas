import ActivityKit
import AVFoundation
import UIKit

enum LiveActivityCreationPolicy {
    static func pushType(localModeEnabled: Bool) -> PushType? {
        localModeEnabled ? nil : .token
    }

    static func shouldCreate(
        appIsActive: Bool,
        moduleOnline: Bool,
        hasActivity: Bool
    ) -> Bool {
        !hasActivity && appIsActive
    }
}

enum LiveActivityAgentOrder {
    static let orderKey = "airsim.live-activity-agent-order"
    static let pinnedKey = "airsim.live-activity-pinned-agents"

    static func ordered(
        _ agents: [AndroidAgentPresentation],
        defaults: UserDefaults = .standard
    ) -> [AndroidAgentPresentation] {
        let pinned = Set(defaults.stringArray(forKey: pinnedKey) ?? [])
        let order = defaults.stringArray(forKey: orderKey) ?? []
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return agents.sorted { left, right in
            let leftPinned = pinned.contains(left.id)
            let rightPinned = pinned.contains(right.id)
            if leftPinned != rightPinned { return leftPinned }
            let leftRank = rank[left.id] ?? Int.max
            let rightRank = rank[right.id] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            return left.deviceName.localizedCaseInsensitiveCompare(right.deviceName) == .orderedAscending
        }
    }

    static func isPinned(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        Set(defaults.stringArray(forKey: pinnedKey) ?? []).contains(id)
    }

    static func togglePin(_ id: String, defaults: UserDefaults = .standard) {
        var pinned = Set(defaults.stringArray(forKey: pinnedKey) ?? [])
        if pinned.contains(id) { pinned.remove(id) } else { pinned.insert(id) }
        defaults.set(Array(pinned).sorted(), forKey: pinnedKey)
    }

    /// Moves one row within the currently visible order and persists the full
    /// normalized order so later additions append instead of reshuffling.
    static func move(
        _ id: String,
        by delta: Int,
        agents: [AndroidAgentPresentation],
        defaults: UserDefaults = .standard
    ) {
        var ids = ordered(agents, defaults: defaults).map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = index + delta
        guard ids.indices.contains(target) else { return }
        ids.swapAt(index, target)
        defaults.set(ids, forKey: orderKey)
    }
}

struct LiveActivityAgentSnapshot: Equatable {
    let deviceName: String?
    let phoneNumber: String?
    let agentKind: String?
    let pairedAgentCount: Int
    let vowlanOnline: Bool
    let bluetoothOnline: Bool
    let cloudOnline: Bool
    let bluetoothSignalLevel: Int?
    let bluetoothRSSI: Int?
    let cellLevels: [Int]
    let cellularSIMs: [iTamasCallActivityAttributes.ContentState.CellularSIM]
    let batteryPercent: Int?
    let batteryCharging: Bool?
    let agents: [iTamasCallActivityAttributes.ContentState.AgentSummary]
    let page: Int
    let missedCallCount: Int?
    let latestSMSName: String?
    let latestSMSSnippet: String?
    let missedCallNames: [String]?
    let lastEvent: iTamasCallActivityAttributes.ContentState.BridgeEvent?

    init(
        agent: AndroidAgentPresentation?,
        pairedAgentCount: Int,
        agents: [AndroidAgentPresentation] = [],
        currentID: String? = nil,
        bluetoothSignalLevel: Int? = nil,
        bluetoothRSSI: Int? = nil,
        cellLevels: [Int] = [],
        cellularSIMs: [iTamasCallActivityAttributes.ContentState.CellularSIM] = [],
        batteryPercentByAgentID: [String: Int] = [:],
        batteryChargingByAgentID: [String: Bool] = [:],
        page: Int = 0,
        missedCallCount: Int? = nil,
        latestSMSName: String? = nil,
        latestSMSSnippet: String? = nil,
        missedCallNames: [String]? = nil,
        lastEvent: iTamasCallActivityAttributes.ContentState.BridgeEvent? = nil
    ) {
        let current = agent
            ?? agents.first(where: { $0.id == currentID })
            ?? agents.first(where: \.isCurrent)
            ?? agents.first
        deviceName = current?.deviceName
        phoneNumber = current?.phoneNumber
        agentKind = current?.agentKind
        self.pairedAgentCount = pairedAgentCount
        vowlanOnline = current?.vowlanOnline == true
        bluetoothOnline = current?.bluetoothOnline == true
        cloudOnline = current?.cloudOnline == true
        self.bluetoothSignalLevel = bluetoothSignalLevel
        self.bluetoothRSSI = bluetoothRSSI
        batteryPercent = current.flatMap { batteryPercentByAgentID[$0.id] }
        batteryCharging = current.flatMap { batteryChargingByAgentID[$0.id] }
        self.cellLevels = cellLevels
        self.cellularSIMs = cellularSIMs
        self.page = max(0, page)
        self.missedCallCount = missedCallCount
        self.latestSMSName = latestSMSName
        self.latestSMSSnippet = latestSMSSnippet
        self.missedCallNames = missedCallNames
        self.lastEvent = lastEvent
        self.agents = agents.map { value in
            iTamasCallActivityAttributes.ContentState.AgentSummary(
                id: value.id,
                name: value.deviceName,
                phoneNumber: value.phoneNumber,
                batteryPercent: batteryPercentByAgentID[value.id],
                batteryCharging: batteryChargingByAgentID[value.id],
                bluetoothSignalLevel: value.id == current?.id ? bluetoothSignalLevel : nil,
                agentKind: value.agentKind,
                vowlanOnline: value.vowlanOnline,
                bluetoothOnline: value.bluetoothOnline,
                cloudOnline: value.cloudOnline,
                isCurrent: value.id == current?.id
            )
        }
    }
}

enum LiveActivityStateBuilder {
    static func make(
        call: CallRecord?,
        callerName: String?,
        moduleOnline: Bool,
        cloudOnline: Bool = false,
        transport: iTamasCallActivityAttributes.ContentState.Transport? = nil,
        radio: ModemStatus?,
        agent: LiveActivityAgentSnapshot? = nil,
        idleStartedAt: Date,
        downloadBytesPerSecond: Double? = nil,
        uploadBytesPerSecond: Double? = nil
    ) -> iTamasCallActivityAttributes.ContentState {
        // VoWLAN local control, Relay heartbeat, VoBLE can be viewed as Agent online.
        // When the Wi-Fi is disconnected in dual channel, but BLE is still connected, you can not falsely declare the entire agent offline.
        // When a paired device is selected, its verified channels are authoritative.
        // A global/previous-device flag must not contradict the device rows.
        let localOnline = agent.map { $0.vowlanOnline || $0.bluetoothOnline } ?? moduleOnline
        let relayOnline = agent?.cloudOnline ?? cloudOnline
        let languageCode = L10n.effectiveLanguage.rawValue
        guard localOnline || relayOnline else {
            let zeroedCellLevels = agent?.cellLevels.map { _ in 0 }
            let zeroedSIMs = agent?.cellularSIMs.map { sim in
                iTamasCallActivityAttributes.ContentState.CellularSIM(
                    name: sim.name, mode: "", dbm: nil, level: 0
                )
            }
            return iTamasCallActivityAttributes.ContentState(
                callID: "",
                number: "",
                displayName: "Agent is offline",
                phase: .offline,
                startedAt: idleStartedAt,
                bluetoothSignalLevel: nil,
                bluetoothRSSI: nil,
                agentDeviceName: agent?.deviceName,
                agentPhoneNumber: agent?.phoneNumber,
                agentBatteryPercent: agent?.batteryPercent,
                agentBatteryCharging: agent?.batteryCharging,
                agentKind: agent?.agentKind,
                pairedAgentCount: agent?.pairedAgentCount,
                vowlanOnline: false,
                bluetoothOnline: false,
                cloudOnline: false,
                agents: agent?.agents,
                agentPage: agent?.page,
                cellLevels: zeroedCellLevels,
                cellularSIMs: zeroedSIMs,
                missedCallCount: agent?.missedCallCount,
                latestSMSName: agent?.latestSMSName,
                latestSMSSnippet: agent?.latestSMSSnippet,
                missedCallNames: agent?.missedCallNames,
                lastEvent: agent?.lastEvent,
                languageCode: languageCode
            )
        }
        // Calls are managed exclusively by CallKit; the Live Activity is an Agent-status
        // surface only. Never publish incoming/active/held phases or call action buttons.
        let cloudOnly = relayOnline && !localOnline
        return iTamasCallActivityAttributes.ContentState(
            callID: "",
            number: "",
            displayName: cloudOnly ? "Public network relay is connected" : "Wait for the agent to call.",
            phase: cloudOnly ? .cloudStandby : .standby,
            startedAt: idleStartedAt,
            transport: cloudOnly ? .cloud : transport,
            bluetoothSignalLevel: agent?.bluetoothSignalLevel,
            bluetoothRSSI: agent?.bluetoothRSSI,
            signalDBM: radio?.signalDBM,
            operatorName: radio?.operatorName,
            networkMode: agent?.cellularSIMs.first(where: { !$0.mode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?.mode ?? radio?.networkMode,
            radioBand: radio?.radioBand,
            downloadBytesPerSecond: nil,
            uploadBytesPerSecond: nil,
            agentDeviceName: agent?.deviceName,
            agentPhoneNumber: agent?.phoneNumber,
            agentBatteryPercent: agent?.batteryPercent,
            agentBatteryCharging: agent?.batteryCharging,
            agentKind: agent?.agentKind,
            pairedAgentCount: agent?.pairedAgentCount,
            vowlanOnline: agent?.vowlanOnline,
            bluetoothOnline: agent?.bluetoothOnline,
            cloudOnline: agent?.cloudOnline,
            agents: agent?.agents,
            agentPage: agent?.page,
            cellLevels: agent?.cellLevels,
            cellularSIMs: agent?.cellularSIMs,
            missedCallCount: agent?.missedCallCount,
            latestSMSName: agent?.latestSMSName,
            latestSMSSnippet: agent?.latestSMSSnippet,
            missedCallNames: agent?.missedCallNames,
            lastEvent: agent?.lastEvent,
            languageCode: languageCode
        )
    }
}

struct LiveActivityEntry {
    let id: String
    let state: iTamasCallActivityAttributes.ContentState
    let isRunning: Bool
    let isStale: Bool

    init(
        id: String,
        state: iTamasCallActivityAttributes.ContentState,
        isRunning: Bool,
        isStale: Bool = false
    ) {
        self.id = id
        self.state = state
        self.isRunning = isRunning
        self.isStale = isStale
    }
}

/// Keep the system boundary injectable so restart, duplicate and suspended-update
/// races can be exercised without creating real lock-screen activities in tests.
@MainActor
protocol LiveActivityStore: AnyObject {
    var available: Bool { get }
    var onActivityAdded: (() -> Void)? { get set }
    func entries() -> [LiveActivityEntry]
    func create(_ state: iTamasCallActivityAttributes.ContentState) throws -> String
    func update(_ id: String, state: iTamasCallActivityAttributes.ContentState) async
    func end(_ id: String) async
    func createdAt(for id: String) -> Date?
}

extension LiveActivityStore {
    func createdAt(for id: String) -> Date? { nil }
}

@MainActor
final class SystemLiveActivityStore: LiveActivityStore {
    var onActivityAdded: (() -> Void)?
    private var handles: [String: Activity<iTamasCallActivityAttributes>] = [:]
    private var lastScheduleAttempt = Date.distantPast
    private var observation: Task<Void, Never>?
    private var authorizationObservation: Task<Void, Never>?
    private var stateObservations: [String: Task<Void, Never>] = [:]
    private static let createdAtDefaultsKey = "itamas.live-activity.created-at"
    var available: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    init() {
        observation = Task { @MainActor [weak self] in
            for await activity in Activity<iTamasCallActivityAttributes>.activityUpdates {
                guard !Task.isCancelled, let self else { return }
                self.observeState(activity)
                self.onActivityAdded?()
            }
        }
        authorizationObservation = Task { @MainActor [weak self] in
            for await _ in ActivityAuthorizationInfo().activityEnablementUpdates {
                guard !Task.isCancelled else { return }
                self?.onActivityAdded?()
            }
        }
    }

    deinit {
        observation?.cancel()
        authorizationObservation?.cancel()
        stateObservations.values.forEach { $0.cancel() }
    }

    func createdAt(for id: String) -> Date? {
        let map = UserDefaults.standard.dictionary(forKey: Self.createdAtDefaultsKey) as? [String: TimeInterval]
        return map?[id].map(Date.init(timeIntervalSince1970:))
    }

    private func recordCreatedAt(_ date: Date, for id: String) {
        var map = (UserDefaults.standard.dictionary(forKey: Self.createdAtDefaultsKey) as? [String: TimeInterval]) ?? [:]
        map[id] = date.timeIntervalSince1970
        let liveIDs = Set(Activity<iTamasCallActivityAttributes>.activities.map(\.id)).union([id])
        map = map.filter { liveIDs.contains($0.key) }
        UserDefaults.standard.set(map, forKey: Self.createdAtDefaultsKey)
    }

    private func removeCreatedAt(for id: String) {
        var map = (UserDefaults.standard.dictionary(forKey: Self.createdAtDefaultsKey) as? [String: TimeInterval]) ?? [:]
        map.removeValue(forKey: id)
        UserDefaults.standard.set(map, forKey: Self.createdAtDefaultsKey)
    }

    private func observeState(_ activity: Activity<iTamasCallActivityAttributes>) {
        handles[activity.id] = activity
        guard stateObservations[activity.id] == nil else { return }
        stateObservations[activity.id] = Task { @MainActor [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled, let self else { return }
                if state == .active { self.onActivityAdded?() }
                if state == .ended {
                    // iOS automatically ends Live Activities after 8 hours; dismiss cleanly
                    // so frozen ended cards never pile up on the Lock Screen.
                    await activity.end(nil, dismissalPolicy: .immediate)
                    self.handles.removeValue(forKey: activity.id)
                    self.stateObservations.removeValue(forKey: activity.id)
                    self.removeCreatedAt(for: activity.id)
                    self.onActivityAdded?()
                    return
                }
                if state == .dismissed {
                    self.handles.removeValue(forKey: activity.id)
                    self.stateObservations.removeValue(forKey: activity.id)
                    self.removeCreatedAt(for: activity.id)
                    self.onActivityAdded?()
                    return
                }
            }
        }
    }

    func entries() -> [LiveActivityEntry] {
        // Include .ended activities too (not just .active/.stale) so drain()
        // immediately dismisses any expired lock-screen cards instead of leaving them stacked.
        for activity in Activity<iTamasCallActivityAttributes>.activities
            where activity.activityState != .dismissed {
            observeState(activity)
        }
        handles = handles.filter { $0.value.activityState != .dismissed }
        return handles.values.map {
            .init(id: $0.id, state: $0.content.state,
                  isRunning: $0.activityState == .active || $0.activityState == .stale,
                  isStale: $0.activityState == .stale)
        }
    }

    func isScheduled(_ id: String) -> Bool {
        if #available(iOS 26.0, *) { return handles[id]?.activityState == .pending }
        return false
    }

    // Only schedule while foregrounded. Never reuse stale signal or call data.
    func scheduleSuccessor(for id: String) async {
        guard #available(iOS 26.0, *), available,
              UIApplication.shared.applicationState == .active,
              let created = createdAt(for: id) else { return }
        let start = created.addingTimeInterval(8 * 3600 + 2)
        guard start > Date() else { return }
        let pending = handles.values.filter { $0.activityState == .pending }
        if pending.contains(where: { abs((createdAt(for: $0.id) ?? .distantPast).timeIntervalSince(start)) < 1 }) { return }
        guard Date().timeIntervalSince(lastScheduleAttempt) > 30 else { return }
        lastScheduleAttempt = Date()
        for old in pending { await end(old.id) }
        guard handles[id]?.activityState == .active || handles[id]?.activityState == .stale,
              UIApplication.shared.applicationState == .active else { return }
        let initial = LiveActivityStateBuilder.make(call: nil, callerName: nil, moduleOnline: false,
            radio: nil, idleStartedAt: start)
        do {
            let next = try Activity<iTamasCallActivityAttributes>.request(
                attributes: .init(moduleName: "iTamas"),
                content: ActivityContent(state: initial, staleDate: nil, relevanceScore: -100),
                pushType: nil, style: .standard,
                alertConfiguration: .init(title: "iTamas", body: "Live status resumed", sound: .default),
                startDate: start)
            recordCreatedAt(start, for: next.id)
            observeState(next)
        } catch {
            #if DEBUG
            print("Live Activity scheduling failed: \(error)")
            #endif
        }
    }

    private static func relevanceScore(for state: iTamasCallActivityAttributes.ContentState) -> Double {
        switch state.phase {
        case .incoming, .active, .held:
            return 100.0
        case .standby, .cloudStandby:
            // Strictly below ActivityKit's default 0.0 so Music, Timer, Navigation, or any
            // other Dynamic Island app takes the main pill while iOS places iTamas in the
            // detached circular minimal bubble (antenna only).
            return -100.0
        case .offline:
            return -100.0
        }
    }

    static func staleDate(for state: iTamasCallActivityAttributes.ContentState, from now: Date = Date()) -> Date? {
        if state.phase == .standby, state.bluetoothOnline == true, state.vowlanOnline != true {
            return now.addingTimeInterval(40)
        }
        if state.phase == .cloudStandby,
           state.cloudOnline == true,
           state.bluetoothOnline != true,
           state.vowlanOnline != true {
            return now.addingTimeInterval(65)
        }
        return nil
    }

    func create(_ state: iTamasCallActivityAttributes.ContentState) throws -> String {
        let attributes = iTamasCallActivityAttributes(moduleName: "iTamas")
        let content = ActivityContent(
            state: state,
            staleDate: Self.staleDate(for: state),
            relevanceScore: Self.relevanceScore(for: state)
        )
        let pushType = LiveActivityCreationPolicy.pushType(localModeEnabled: !CloudModePreference.isEnabled())
        let activity: Activity<iTamasCallActivityAttributes>
        do {
            activity = try Activity.request(attributes: attributes, content: content, pushType: pushType)
        } catch {
            guard pushType != nil else { throw error }
            activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
        }
        recordCreatedAt(Date(), for: activity.id)
        observeState(activity)
        VoIPPushController.shared.observeLiveActivity(activity)
        return activity.id
    }

    func update(_ id: String, state: iTamasCallActivityAttributes.ContentState) async {
        guard let activity = Activity<iTamasCallActivityAttributes>.activities.first(where: { $0.id == id })
            ?? handles[id],
              activity.activityState == .active || activity.activityState == .stale else { return }
        handles[id] = activity
        VoIPPushController.shared.observeLiveActivity(activity)
        // Guard ActivityKit IPC with a short background task so iOS never suspends
        // a background BLE wake mid-update before SpringBoard renders the new state.
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = UIApplication.shared.beginBackgroundTask(withName: "iTamas.LiveActivityUpdate") {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        defer {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        let computedStaleDate = Self.staleDate(for: state)
        await activity.update(ActivityContent(
            state: state,
            staleDate: computedStaleDate,
            relevanceScore: Self.relevanceScore(for: state)
        ))
        let isBg = UIApplication.shared.applicationState != .active
        let phaseLabel = state.phase.rawValue
        let cloudLabel = String(state.cloudOnline == true)
        let bleLabel = String(state.bluetoothOnline == true)
        let cellsLabel = (state.cellLevels ?? []).map(String.init).joined(separator: ",")
        let staleLabel = computedStaleDate.map { "\(Int($0.timeIntervalSinceNow.rounded()))s" } ?? "none"
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "live_activity", phase: "live_activity_pushed",
                title: "Dynamic Island updated",
                fields: [
                    "phase": phaseLabel,
                    "cloud": cloudLabel,
                    "ble": bleLabel,
                    "cells": cellsLabel.isEmpty ? "none" : cellsLabel,
                    "bg": String(isBg),
                    "stale": staleLabel
                ]
            )
        }
    }

    func end(_ id: String) async {
        let activity = handles[id] ?? Activity<iTamasCallActivityAttributes>.activities.first { $0.id == id }
        if let activity {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        handles.removeValue(forKey: id)
        stateObservations.removeValue(forKey: id)?.cancel()
        removeCreatedAt(for: id)
    }
}

/// One aggregate status activity for all paired devices. Serialize ActivityKit
/// mutations: @MainActor alone does not prevent reentrancy across await.
@MainActor
final class LiveActivityController {
    private struct Request {
        let state: iTamasCallActivityAttributes.ContentState
        let appIsActive: Bool
        let force: Bool
    }
    private let store: any LiveActivityStore
    private let coalesceUpdates: Bool
    private var selectedID: String?
    private var desired: Request?
    private var revision = 0
    private var needsSync = false
    private var syncing = false
    private var lastUpdateAt: Date = .distantPast
    private var deferredSyncTask: Task<Void, Never>?
    private let idleStartedAt = Date()
    private var enabled = true

    init(store: (any LiveActivityStore)? = nil) {
        self.coalesceUpdates = store == nil
        self.store = store ?? SystemLiveActivityStore()
        self.store.onActivityAdded = { [weak self] in
            guard let self, self.desired != nil || !self.enabled else { return }
            self.needsSync = true
            Task { await self.drain() }
        }
    }

    /// System activity is immediately cleaned when the user turns off the switch; after re-opening is created on demand by next round of module state synchronization.
    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled {
            desired = nil
            revision &+= 1
            needsSync = true
            Task { [weak self] in await self?.drain() }
        }
    }

    func update(
        call: CallRecord?,
        callerName: String?,
        moduleOnline: Bool,
        cloudOnline: Bool = false,
        transport: iTamasCallActivityAttributes.ContentState.Transport? = nil,
        radio: ModemStatus?,
        agent: LiveActivityAgentSnapshot? = nil,
        appIsActive: Bool,
        downloadBytesPerSecond: Double? = nil,
        uploadBytesPerSecond: Double? = nil,
        force: Bool = false
    ) async {
        guard enabled else { return }
        desired = Request(state: LiveActivityStateBuilder.make(
            call: call, callerName: callerName, moduleOnline: moduleOnline, cloudOnline: cloudOnline,
            transport: transport, radio: radio, agent: agent, idleStartedAt: idleStartedAt,
            downloadBytesPerSecond: downloadBytesPerSecond, uploadBytesPerSecond: uploadBytesPerSecond),
            appIsActive: appIsActive, force: force)
        revision &+= 1
        needsSync = true
        await drain()
    }

    func markOffline(agent: LiveActivityAgentSnapshot? = nil, appIsActive: Bool) async {
        await update(
            call: nil,
            callerName: nil,
            moduleOnline: false,
            radio: nil,
            agent: agent,
            appIsActive: appIsActive
        )
    }

    /// Best-effort synchronous-bounded update when the process is about to terminate.
    /// With AccessorySetupKit + CoreBluetooth state restoration, iOS keeps the BLE link
    /// alive and relaunches the app in the background even after swiping away from Recent Apps.
    /// Preserve the live standby state and refresh staleDate when BLE is ready; only mark
    /// offline if BLE was already disconnected.
    nonisolated static func prepareForTermination(bluetoothReady: Bool) {
        let active = Activity<iTamasCallActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        guard !active.isEmpty else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            for activity in active {
                let current = activity.content.state
                guard current.vowlanOnline != true else { continue }
                // Only preserve live standby across termination when Bluetooth (AccessorySetupKit +
                // CoreBluetooth state restoration) is actually connected. Remote Server WebSockets
                // terminate with the process, so cloud-only activities MUST flip to `.offline`!
                let keepLiveOverBLE = bluetoothReady && current.bluetoothOnline == true
                if keepLiveOverBLE {
                    if current.phase == .standby {
                        await activity.update(ActivityContent(
                            state: current,
                            staleDate: min(activity.content.staleDate ?? .distantFuture,
                                           Date().addingTimeInterval(40)),
                            relevanceScore: -100.0
                        ))
                    }
                } else if current.phase != .offline {
                    let zeroedCellLevels = current.cellLevels?.map { _ in 0 }
                    let zeroedSIMs = current.cellularSIMs?.map { sim in
                        iTamasCallActivityAttributes.ContentState.CellularSIM(
                            name: sim.name, mode: "", dbm: nil, level: 0
                        )
                    }
                    let offline = iTamasCallActivityAttributes.ContentState(
                        callID: "",
                        number: "",
                        displayName: "Agent is offline",
                        phase: .offline,
                        startedAt: current.startedAt,
                        transport: current.transport,
                        bluetoothSignalLevel: nil,
                        bluetoothRSSI: nil,
                        agentDeviceName: current.agentDeviceName,
                        agentPhoneNumber: current.agentPhoneNumber,
                        agentBatteryPercent: current.agentBatteryPercent,
                        agentBatteryCharging: current.agentBatteryCharging,
                        agentKind: current.agentKind,
                        pairedAgentCount: current.pairedAgentCount,
                        vowlanOnline: false,
                        bluetoothOnline: false,
                        cloudOnline: false,
                        agents: current.agents,
                        agentPage: current.agentPage,
                        cellLevels: zeroedCellLevels,
                        cellularSIMs: zeroedSIMs,
                        missedCallCount: current.missedCallCount,
                        latestSMSName: current.latestSMSName,
                        latestSMSSnippet: current.latestSMSSnippet,
                        missedCallNames: current.missedCallNames,
                        lastEvent: current.lastEvent,
                        languageCode: current.languageCode
                    )
                    await activity.update(ActivityContent(
                        state: offline,
                        staleDate: nil,
                        relevanceScore: -100.0
                    ))
                }
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(450))
    }

    func stop() async {
        desired = nil
        revision &+= 1
        needsSync = true
        await drain()
    }

    private func drain() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        while needsSync {
            needsSync = false
            let currentRevision = revision
            let entries = store.entries()
            guard enabled, let request = desired else {
                selectedID = nil
                for entry in entries {
                    guard revision == currentRevision else { break }
                    await store.end(entry.id)
                }
                continue
            }
            let running = entries.filter(\.isRunning).sorted { $0.id < $1.id }
            let selected = running.first { $0.id == selectedID } ?? running.first
            selectedID = selected?.id
            // End both duplicates and lingering ended cards immediately without
            // aborting on frequent RSSI/metric revision bumps.
            for entry in entries where entry.id != selectedID {
                if (store as? SystemLiveActivityStore)?.isScheduled(entry.id) == true { continue }
                await store.end(entry.id)
            }
            guard revision == currentRevision else { continue }
            if let selected {
                // iOS enforces a hard 8-hour lifetime on every Live Activity and forbids
                // creating a replacement in the background. Whenever the user brings the app
                // to the foreground and the current activity is >= 1 hour old (or untracked
                // from an older build), seamlessly rotate it to reset the 8-hour clock.
                if coalesceUpdates, request.appIsActive, store.available {
                    let age = store.createdAt(for: selected.id).map { Date().timeIntervalSince($0) } ?? .infinity
                    // Avoid recreating the Live Activity frequently (especially while Music or other
                    // media is active in Dynamic Island), because creating a new Live Activity can
                    // temporarily promote iTamas into the main pill ahead of other apps.
                    let otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
                    let rotationThreshold: TimeInterval = otherAudioPlaying ? 14_400 : 3_600
                    if age >= rotationThreshold {
                        do {
                            let replacementID = try store.create(request.state)
                            selectedID = replacementID
                            lastUpdateAt = Date()
                            await store.end(selected.id)
                            needsSync = true
                            continue
                        } catch {
#if DEBUG
                            print(String(describing: "[iTamas LiveActivity] rotate_failed error=\(error)"))
#endif
                        }
                    }
                }
                if request.appIsActive, let system = store as? SystemLiveActivityStore {
                    await system.scheduleSuccessor(for: selected.id)
                    guard revision == currentRevision else { continue }
                }
                // Compare actual ActivityKit content, not a cache of our last write.
                // Never fire redundant identical IPC updates on foreground return (`force` only
                // bypasses coalescing when the content actually changed or is stale), so iTamas
                // does not bump its recency above Music / Timer / other Dynamic Island apps.
                let stateChanged = selected.state != request.state
                // Renew from the latest snapshot, never replay a previous connected request.
                let renewBLE = coalesceUpdates && request.state.phase == .standby
                    && request.state.bluetoothOnline == true && request.state.vowlanOnline != true
                    && Date().timeIntervalSince(lastUpdateAt) >= 10
                let renewRemote = coalesceUpdates && request.state.phase == .cloudStandby
                    && request.state.cloudOnline == true && Date().timeIntervalSince(lastUpdateAt) >= 25
                let keepaliveRefresh = renewRemote || renewBLE
                if selected.isStale || stateChanged || keepaliveRefresh {
                    if coalesceUpdates, !selected.isStale, !keepaliveRefresh {
                        let now = Date()
                        let elapsed = now.timeIntervalSince(lastUpdateAt)
                        let previousAgents = selected.state.agents ?? []
                        let nextAgents = request.state.agents ?? []
                        let linksChanged = !previousAgents.elementsEqual(nextAgents) { old, new in
                            old.id == new.id && old.isCurrent == new.isCurrent
                                && old.vowlanOnline == new.vowlanOnline
                                && old.bluetoothOnline == new.bluetoothOnline
                                && old.cloudOnline == new.cloudOnline
                        }
                        let phaseChanged = selected.state.phase != request.state.phase
                            || selected.state.vowlanOnline != request.state.vowlanOnline
                            || linksChanged
                            || selected.state.bluetoothOnline != request.state.bluetoothOnline
                            || selected.state.cloudOnline != request.state.cloudOnline
                            || selected.state.transport != request.state.transport
                        let hydratingMissingMetrics =
                            (selected.state.agentBatteryPercent == nil && request.state.agentBatteryPercent != nil)
                            || ((selected.state.cellularSIMs?.isEmpty ?? true) && !(request.state.cellularSIMs?.isEmpty ?? true))
                        let oldServiceMask = (selected.state.cellularSIMs ?? []).map { ($0.level ?? 0) > 0 }
                        let newServiceMask = (request.state.cellularSIMs ?? []).map { ($0.level ?? 0) > 0 }
                        let oldCellMask = (selected.state.cellLevels ?? []).map { $0 > 0 }
                        let newCellMask = (request.state.cellLevels ?? []).map { $0 > 0 }
                        let serviceAvailabilityChanged = oldServiceMask != newServiceMask
                            || oldCellMask != newCellMask
                            || selected.state.networkMode != request.state.networkMode
                        // Android already coalesces signal changes. Deliver the latest
                        // bar count in this BLE wake, before iOS suspends the app.
                        let barsChanged = request.state.bluetoothOnline == true
                            && (selected.state.cellLevels != request.state.cellLevels
                                || selected.state.cellularSIMs?.map(\.level) != request.state.cellularSIMs?.map(\.level))
                        let criticalChange = request.force
                            || barsChanged
                            || phaseChanged
                            || hydratingMissingMetrics
                            || serviceAvailabilityChanged
                            || selected.state.agentBatteryCharging != request.state.agentBatteryCharging
                            || selected.state.missedCallCount != request.state.missedCallCount
                            || selected.state.latestSMSName != request.state.latestSMSName
                            || selected.state.lastEvent != request.state.lastEvent
                            || selected.state.agentPage != request.state.agentPage
                        // Keep cellular signal and battery updates responsive while ignoring noisy
                        // BLE RSSI / bar micro-fluctuations that would repeatedly ping SpringBoard.
                        let meaningfulMetricChange =
                            selected.state.agentBatteryPercent != request.state.agentBatteryPercent
                            || selected.state.cellLevels != request.state.cellLevels
                            || selected.state.cellularSIMs?.map(\.mode) != request.state.cellularSIMs?.map(\.mode)
                            || selected.state.cellularSIMs?.map(\.name) != request.state.cellularSIMs?.map(\.name)
                            || selected.state.cellularSIMs?.map(\.level) != request.state.cellularSIMs?.map(\.level)
                        if !request.appIsActive && !criticalChange && !meaningfulMetricChange {
                            continue
                        }
                        // Instant (0s) for online/offline/charging/SMS/missed-call/initial-hydration;
                        // smooth coalescing for cellular signal/battery; slow 15s throttle for RSSI-only updates.
                        let minInterval: TimeInterval = criticalChange ? 0.0
                            : (meaningfulMetricChange ? (request.appIsActive ? 0.4 : 1.0) : 15.0)
                        if minInterval > 0 && elapsed < minInterval {
                            let wait = minInterval - elapsed
                            deferredSyncTask?.cancel()
                            deferredSyncTask = Task { @MainActor [weak self] in
                                final class DeferredBGToken: @unchecked Sendable {
                                    var id: UIBackgroundTaskIdentifier = .invalid
                                    @MainActor func endIfNeeded() {
                                        if id != .invalid {
                                            UIApplication.shared.endBackgroundTask(id)
                                            id = .invalid
                                        }
                                    }
                                }
                                let bgToken = DeferredBGToken()
                                if UIApplication.shared.applicationState != .active {
                                    bgToken.id = UIApplication.shared.beginBackgroundTask(withName: "iTamas.LiveActivityDeferred") {
                                        Task { @MainActor in bgToken.endIfNeeded() }
                                    }
                                }
                                defer { bgToken.endIfNeeded() }
                                try? await Task.sleep(for: .seconds(wait))
                                guard !Task.isCancelled, let self else { return }
                                self.deferredSyncTask = nil
                                self.needsSync = true
                                await self.drain()
                            }
                            continue
                        }
                    }
                    deferredSyncTask?.cancel()
                    deferredSyncTask = nil
                    lastUpdateAt = Date()
                    await store.update(selected.id, state: request.state)
                }
            } else if request.appIsActive, store.available {
                do {
                    let id = try store.create(request.state)
                    selectedID = id
                    if let system = store as? SystemLiveActivityStore { await system.scheduleSuccessor(for: id) }
                }
                catch {
#if DEBUG
                    print(String(describing: "[iTamas LiveActivity] create_failed error=\(error)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
                }
            }
        }
    }

}
