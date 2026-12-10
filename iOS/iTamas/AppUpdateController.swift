import Foundation
import Combine

struct AppUpdateResult {
    let message: String
    let candidate: AppUpdateCandidate?
}

struct AppUpdateResultInbox {
    private var pending: AppUpdateResult?
    mutating func receive(_ result: AppUpdateResult) { pending = result }
    mutating func takeIfIdle(isActive: Bool, callBusy: Bool, hasModal: Bool) -> AppUpdateResult? {
        guard isActive, !callBusy, !hasModal else { return nil }
        defer { pending = nil }
        return pending
    }
}

@MainActor
final class AppUpdateController: ObservableObject {
    @Published private(set) var checking = false
    @Published private(set) var status = "Not checked for app updates yet"
    @Published private(set) var pendingUpdate: AppUpdateCandidate?
    @Published private(set) var needsNotes: Bool
    let installed: String
    let build: Int
    private let defaults: UserDefaults
    private let fetch: () async throws -> [AppRelease]
    private let now: () -> Date

    init(defaults: UserDefaults = .standard,
         installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         build: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0,
         now: @escaping () -> Date = Date.init,
         fetch: @escaping () async throws -> [AppRelease] = AppReleaseClient.fetch) {
        self.defaults = defaults; self.installed = installed; self.build = build
        self.now = now; self.fetch = fetch
        needsNotes = AppReleasePolicy.needsNotes(installed: "\(installed)#\(build)",
            seen: defaults.string(forKey: "airsim.app-update.notes-seen"))
    }

    func acknowledgeNotes() {
        defaults.set("\(installed)#\(build)", forKey: "airsim.app-update.notes-seen")
        needsNotes = false
    }
    func acknowledgeUpdate(_ candidate: AppUpdateCandidate) {
        defaults.set(candidate.identity, forKey: "airsim.app-update.notified")
        if pendingUpdate == candidate { pendingUpdate = nil }
    }
    func check(manual: Bool) async -> AppUpdateResult? {
        guard AppReleasePolicy.checkDue(lastAttempt: defaults.object(forKey: "airsim.app-update.attempt") as? Date,
            now: now(), manual: manual, checking: checking) else { return nil }
        checking = true
        defaults.set(now(), forKey: "airsim.app-update.attempt") // Failures are throttled too.
        defer { checking = false }
        do {
            let releases = try await fetch()
            try Task.checkCancellation()
            let candidate = AppReleasePolicy.select(releases, installed: installed, build: build)
            pendingUpdate = candidate.flatMap {
                defaults.string(forKey: "airsim.app-update.notified") == $0.identity ? nil : $0
            }
            status = candidate.map { "Discover the app new  \($0.version)(\($0.build))" }
                ?? "No newer public release was found"
            return AppUpdateResult(message: status, candidate: candidate)
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            status = "Check the network or try again later; this does not mean it is the latest version."
            return AppUpdateResult(message: status, candidate: nil)
        }
    }
}

enum AppReleaseClient {
    static func fetch() async throws -> [AppRelease] {
        return []
    }
}
