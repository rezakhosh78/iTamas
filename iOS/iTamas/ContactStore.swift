import Contacts
import Foundation

enum ContactAuthorizationState: Equatable {
    case notDetermined
    case authorized
    case limited
    case denied
}

enum ContactAccessAction: Equatable {
    case request
    case load
    case waitForUser
    case blocked
}

enum ContactAccessPolicy {
    static func action(
        for state: ContactAuthorizationState,
        userInitiated: Bool
    ) -> ContactAccessAction {
        switch state {
        case .authorized, .limited: return .load
        case .notDetermined: return userInitiated ? .request : .waitForUser
        case .denied: return .blocked
        }
    }
}

protocol ContactFetching: Sendable {
    func authorizationState() -> ContactAuthorizationState
    func requestAccess() async throws -> Bool
    func fetchAll() throws -> [ContactStore.Contact]
}

/// Non-main thread contact reader, avoid holding CNContactStore across threads under Swift 6.
struct ContactFetcher: ContactFetching {
    func authorizationState() -> ContactAuthorizationState {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .authorized { return .authorized }
        if #available(iOS 18.0, *), status == .limited { return .limited }
        return status == .notDetermined ? .notDetermined : .denied
    }

    func requestAccess() async throws -> Bool {
        try await CNContactStore().requestAccess(for: .contacts)
    }

    func fetchAll() throws -> [ContactStore.Contact] {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor,
            CNContactIdentifierKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault
        var contacts: [ContactStore.Contact] = []
        try store.enumerateContacts(with: request) { contact, _ in
            if let value = Self.contact(from: contact) { contacts.append(value) }
        }
        return contacts
    }

    func displayName(for number: String) throws -> String? {
        let state = authorizationState()
        guard state == .authorized || state == .limited else { return nil }
        let target = ContactStore.normalized(number)
        guard !target.isEmpty else { return nil }
        // Fast indexed phone-number lookup (microseconds, no thumbnail photos!)
        let store = CNContactStore()
        let nameKeys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
        ]
        let predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number))
        if let matches = try? store.unifiedContacts(matching: predicate, keysToFetch: nameKeys) {
            for match in matches {
                let name = (CNContactFormatter.string(from: match, style: .fullName) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { return name }
            }
        }
        // Lightweight fallback without thumbnail photo loading for non-standard formats (e.g. +98 vs 09)
        let lightKeys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor
        ]
        let request = CNContactFetchRequest(keysToFetch: lightKeys)
        let suffix = target.count >= 7 ? target.suffix(7) : nil
        var suffixHit: String?
        var exactHit: String?
        try store.enumerateContacts(with: request) { contact, stop in
            for entry in contact.phoneNumbers {
                let norm = ContactStore.normalized(entry.value.stringValue)
                if norm == target {
                    let name = (CNContactFormatter.string(from: contact, style: .fullName) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        exactHit = name
                        stop.pointee = true
                        return
                    }
                } else if suffixHit == nil, let suffix, norm.count >= 7, norm.hasSuffix(suffix) {
                    let name = (CNContactFormatter.string(from: contact, style: .fullName) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { suffixHit = name }
                }
            }
        }
        return exactHit ?? suffixHit
    }

    static func contact(from contact: CNContact) -> ContactStore.Contact? {
        let name = (CNContactFormatter.string(from: contact, style: .fullName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var phones: [String] = []
        var phoneLabels: [String] = []
        var seen: Set<String> = []
        for entry in contact.phoneNumbers {
            let normalized = ContactStore.normalized(entry.value.stringValue)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            let rawLabel = entry.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
            let cleanedLabel = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            phones.append(normalized)
            phoneLabels.append(cleanedLabel.isEmpty ? "mobile" : cleanedLabel)
        }
        guard !name.isEmpty, !phones.isEmpty else { return nil }
        return .init(id: contact.identifier, name: name, phones: phones,
                     phoneLabels: phoneLabels,
                     emails: contact.emailAddresses.map { $0.value as String },
                     photoData: contact.thumbnailImageData)
    }
}

@MainActor
final class ContactStore: ObservableObject {
    struct Contact: Codable, Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let phones: [String]
        var phoneLabels: [String]? = nil
        let emails: [String]
        let photoData: Data?

        init(id: String, name: String, phones: [String], phoneLabels: [String]? = nil,
             emails: [String], photoData: Data?) {
            self.id = id
            self.name = name
            self.phones = phones
            self.phoneLabels = phoneLabels
            self.emails = emails
            self.photoData = photoData
        }

        func phoneLabel(at index: Int) -> String {
            if let labels = phoneLabels, labels.indices.contains(index) {
                let value = labels[index].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
            return "mobile"
        }
    }

    @Published private(set) var contacts: [Contact] = []
    @Published private(set) var isAuthorized = false
    @Published private(set) var isLimitedAccess = false
    @Published private(set) var authorizationState: ContactAuthorizationState = .notDetermined
    @Published var errorMessage: String?
    private let cache: ContactCacheStore
    private let fetcher: any ContactFetching
    private var contactsObserver: NSObjectProtocol?
    private var exactPhoneIndex: [String: Contact] = [:]
    private var suffix7PhoneIndex: [String: Contact] = [:]
    private var coldCacheLoadedOnce = false
    private var unresolvedColdNumbers: Set<String> = []
    private var pendingDeletedIDs: Set<String> = []
    private var suppressChangeNotificationsUntil: Date = .distantPast
    private var changeRefreshTask: Task<Void, Never>?
    private var refreshInFlight = false
    private var pendingForceRefresh = false

    init(fileManager: FileManager = .default, fetcher: any ContactFetching = ContactFetcher(),
         cache: ContactCacheStore? = nil) {
        self.cache = cache ?? ContactCacheStore(fileManager: fileManager)
        self.fetcher = fetcher
        // Contacts belong to mobile phone data. Show a native copy when the module is offline or the system contact database is not readable.
        contacts = self.cache.load()
        rebuildPhoneIndex()
        let state = fetcher.authorizationState()
        authorizationState = state
        isAuthorized = state == .authorized || state == .limited
        isLimitedAccess = state == .limited
        contactsObserver = NotificationCenter.default.addObserver(
            forName: .CNContactStoreDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleExternalStoreChangeRefresh()
            }
        }
    }

    private func scheduleExternalStoreChangeRefresh() {
        // Ignore self-triggered notifications immediately after local deleteContact(id:)
        if Date() < suppressChangeNotificationsUntil { return }
        changeRefreshTask?.cancel()
        changeRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            if Date() < self.suppressChangeNotificationsUntil { return }
            await self.refresh(force: true)
        }
    }

    deinit {
        if let contactsObserver {
            NotificationCenter.default.removeObserver(contactsObserver)
        }
    }

    nonisolated static func normalized(_ phone: String) -> String {
        var ascii = ""
        ascii.reserveCapacity(phone.count)
        for scalar in phone.unicodeScalars {
            if scalar.value >= 0x06F0 && scalar.value <= 0x06F9 {
                ascii.append(Character(UnicodeScalar(0x30 + (scalar.value - 0x06F0))!))
            } else if scalar.value >= 0x0660 && scalar.value <= 0x0669 {
                ascii.append(Character(UnicodeScalar(0x30 + (scalar.value - 0x0660))!))
            } else {
                ascii.append(Character(scalar))
            }
        }
        var value = ascii.filter { $0.isNumber || $0 == "+" }
        if value.hasPrefix("+86") {
            value.removeFirst(3)
        } else if value.hasPrefix("86"), value.count > 11 {
            value.removeFirst(2)
        }
        return value
    }

    func loadIfAuthorized(force: Bool = false) async {
        await refresh(userInitiated: false, force: force)
    }

    func requestAccessAndLoad() async {
        await refresh(userInitiated: true, force: true)
    }

    private func refresh(userInitiated: Bool = false, force: Bool = false) async {
        if refreshInFlight {
            if force || userInitiated { pendingForceRefresh = true }
            return
        }
        refreshInFlight = true
        defer {
            refreshInFlight = false
            if pendingForceRefresh {
                pendingForceRefresh = false
                Task { @MainActor [weak self] in
                    await self?.refresh(force: true)
                }
            }
        }
        do {
            // Only reload disk cache if memory is empty (avoids decoding large JSON + photos on MainActor every tab switch).
            if contacts.isEmpty {
                let cacheURL = cache.storageURL
                let loaded = await Task.detached(priority: .userInitiated) {
                    ContactCacheStore.readFromDisk(url: cacheURL)
                }.value
                if !loaded.contacts.isEmpty {
                    contacts = loaded.contacts
                    cache.updateNeedsNameRefresh(loaded.needsNameRefresh)
                    rebuildPhoneIndex()
                }
            }

            let fetcher = self.fetcher
            var state = await Task.detached(priority: .userInitiated) {
                fetcher.authorizationState()
            }.value
            authorizationState = state
            isLimitedAccess = state == .limited

            switch ContactAccessPolicy.action(for: state, userInitiated: userInitiated) {
            case .request:
                let granted = try await Task.detached(priority: .userInitiated) {
                    try await fetcher.requestAccess()
                }.value
                state = granted ? .authorized : .denied
                authorizationState = state
                guard granted else {
                    isAuthorized = false
                    errorMessage = "Not getting address book access"
                    return
                }
            case .load:
                break
            case .waitForUser:
                isAuthorized = false
                errorMessage = nil
                return
            case .blocked:
                isAuthorized = false
                errorMessage = "Contacts permissions are off, please enable in system settings"
                return
            }

            isAuthorized = true
            isLimitedAccess = authorizationState == .limited
            // Priority use of recovered cache when non-user active refresh; contact change notifications and contact pages
            // Force when entering, making sure new contacts are not blocked by old cache.
            guard force || userInitiated || contacts.isEmpty || cache.needsNameRefresh else {
                errorMessage = nil
                return
            }
            let fetched = try await Task.detached(priority: .userInitiated) {
                try fetcher.fetchAll()
            }.value
            // Never let a stale in-flight fetch resurrect a contact currently being deleted.
            let cleaned = pendingDeletedIDs.isEmpty
                ? fetched
                : fetched.filter { !pendingDeletedIDs.contains($0.id) }
            contacts = cleaned
            rebuildPhoneIndex()
            let cacheURL = cache.storageURL
            let saved = await Task.detached(priority: .utility) {
                ContactCacheStore.writeToDisk(cleaned, url: cacheURL)
            }.value
            if saved {
                cache.updateNeedsNameRefresh(false)
                errorMessage = nil
            } else {
                errorMessage = "Contacts read, but saving to native failed"
            }
        } catch {
            isAuthorized = false
            isLimitedAccess = false
            errorMessage = error.localizedDescription
        }
    }

    private func rebuildPhoneIndex() {
        var exact: [String: Contact] = [:]
        var suffix7: [String: Contact] = [:]
        exact.reserveCapacity(contacts.count * 2)
        suffix7.reserveCapacity(contacts.count * 2)
        for contact in contacts {
            for phone in contact.phones {
                if exact[phone] == nil { exact[phone] = contact }
                if phone.count >= 7 {
                    let s = String(phone.suffix(7))
                    if suffix7[s] == nil { suffix7[s] = contact }
                }
            }
        }
        exactPhoneIndex = exact
        suffix7PhoneIndex = suffix7
        unresolvedColdNumbers.removeAll()
    }

    /// O(1) pure in-memory contact lookup — safe for SwiftUI 120Hz scrolling!
    func contact(for number: String) -> Contact? {
        let target = Self.normalized(number)
        guard !target.isEmpty else { return nil }
        if let exact = exactPhoneIndex[target] { return exact }
        guard target.count >= 7 else { return nil }
        return suffix7PhoneIndex[String(target.suffix(7))]
    }

    func deleteContact(id: String) async throws {
        guard isAuthorized else { return }
        // Optimistic instant removal so the contact disappears from ContactsView on the very next frame (0ms).
        let removedEntries: [(index: Int, contact: Contact)] = contacts.enumerated().compactMap {
            $0.element.id == id ? ($0.offset, $0.element) : nil
        }
        pendingDeletedIDs.insert(id)
        suppressChangeNotificationsUntil = Date().addingTimeInterval(2.5)
        contacts.removeAll { $0.id == id }
        rebuildPhoneIndex()

        do {
            try await Task.detached(priority: .userInitiated) {
                let store = CNContactStore()
                let cn: CNContact
                do {
                    cn = try store.unifiedContact(
                        withIdentifier: id,
                        keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor]
                    )
                } catch let error as CNError where error.code == .recordDoesNotExist {
                    return
                }
                guard let mutable = cn.mutableCopy() as? CNMutableContact else { return }
                let req = CNSaveRequest()
                req.delete(mutable)
                try store.execute(req)
            }.value
            // Extend suppression briefly so the trailing CNContactStoreDidChange from our own delete
            // doesn't trigger an unnecessary full-database re-enumeration; persist cache asynchronously.
            suppressChangeNotificationsUntil = Date().addingTimeInterval(1.5)
            pendingDeletedIDs.remove(id)
            let updatedSnapshot = contacts
            let cacheURL = cache.storageURL
            Task.detached(priority: .utility) {
                _ = ContactCacheStore.writeToDisk(updatedSnapshot, url: cacheURL)
            }
        } catch {
            pendingDeletedIDs.remove(id)
            suppressChangeNotificationsUntil = .distantPast
            // Roll back optimistic removal if iOS Contacts rejected the deletion (e.g. read-only account).
            for entry in removedEntries where !contacts.contains(where: { $0.id == entry.contact.id }) {
                let targetIndex = min(entry.index, contacts.count)
                contacts.insert(entry.contact, at: targetIndex)
            }
            rebuildPhoneIndex()
            errorMessage = error.localizedDescription
            throw error
        }
    }

    /// Used ONLY for incoming CallKit caller ID presentation (not SwiftUI list rows).
    /// Checks O(1) memory index first, and only queries CNContactStore via fast phone predicate on cold launch.
    func resolvedCallerName(for number: String?) -> String? {
        guard let number, !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let cached = contact(for: number)?.name, !cached.isEmpty {
            return cached
        }
        if contacts.isEmpty && !coldCacheLoadedOnce {
            coldCacheLoadedOnce = true
            let reloaded = cache.load()
            if !reloaded.isEmpty {
                contacts = reloaded
                rebuildPhoneIndex()
                if let hit = contact(for: number)?.name, !hit.isEmpty { return hit }
            }
        }
        let key = Self.normalized(number)
        guard !key.isEmpty, !unresolvedColdNumbers.contains(key) else { return nil }
        if contacts.isEmpty, let live = try? ContactFetcher().displayName(for: number), !live.isEmpty {
            return live
        }
        if unresolvedColdNumbers.count < 256 { unresolvedColdNumbers.insert(key) }
        return nil
    }

    /// Pure O(1) in-memory lookup for SwiftUI rows (Recents, Messages, Contacts, Search) — zero disk or CNContactStore I/O!
    func displayName(for number: String?) -> String {
        guard let number, !number.isEmpty else { return "Unknown number" }
        return contact(for: number)?.name ?? number
    }
}

/// Contacts cache is only saved in the App sandbox and is not uploaded to modules or Push Relay.
final class ContactCacheStore {
    private struct Snapshot: Codable {
        let nameFormatVersion: Int
        let contacts: [ContactStore.Contact]
    }
    private static let nameFormatVersion = 3
    private(set) var needsNameRefresh = true
    private let fileManager: FileManager
    private let fileURL: URL
    var storageURL: URL { fileURL }

    func updateNeedsNameRefresh(_ value: Bool) {
        needsNameRefresh = value
    }

    nonisolated static func readFromDisk(url: URL) -> (contacts: [ContactStore.Contact], needsNameRefresh: Bool) {
        guard let data = try? Data(contentsOf: url) else { return ([], true) }
        if let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            return (snapshot.contacts, snapshot.nameFormatVersion != nameFormatVersion)
        }
        if let legacy = try? JSONDecoder().decode([ContactStore.Contact].self, from: data) {
            return (legacy, true)
        }
        return ([], true)
    }

    nonisolated static func writeToDisk(_ contacts: [ContactStore.Contact], url: URL) -> Bool {
        do {
            let data = try JSONEncoder().encode(Snapshot(nameFormatVersion: nameFormatVersion,
                                                       contacts: contacts))
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    init(fileURL: URL) {
        self.fileManager = .default
        self.fileURL = fileURL
    }

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let durableRoot = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Documents", isDirectory: true)
        let directory = durableRoot.appendingPathComponent("iTamas", isDirectory: true)
        fileURL = directory.appendingPathComponent("contacts.json")
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func load() -> [ContactStore.Contact] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        do {
            if let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
                needsNameRefresh = snapshot.nameFormatVersion != Self.nameFormatVersion
                return snapshot.contacts
            }
            needsNameRefresh = true
            return try JSONDecoder().decode([ContactStore.Contact].self, from: data)
        } catch {
            Self.log("Failed to read address cache:\(error.localizedDescription)")
            return []
        }
    }

    @discardableResult
    func save(_ contacts: [ContactStore.Contact]) -> Bool {
        do {
            let data = try JSONEncoder().encode(Snapshot(nameFormatVersion: Self.nameFormatVersion,
                                                       contacts: contacts))
            try data.write(to: fileURL, options: [.atomic])
            needsNameRefresh = false
            return true
        } catch {
            Self.log("Failed to save address cache:\(error.localizedDescription)")
            return false
        }
    }

    private static func log(_ message: String) {
#if DEBUG
        print(String(describing: "[iTamas Contacts] \(message)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }
}
