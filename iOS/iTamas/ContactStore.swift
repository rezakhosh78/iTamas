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
        let contacts = try fetchAll()
        if let exact = contacts.first(where: { $0.phones.contains(target) }) {
            return exact.name
        }
        guard target.count >= 7 else { return nil }
        let suffix = target.suffix(7)
        return contacts.first { contact in
            contact.phones.contains { $0.count >= 7 && $0.hasSuffix(suffix) }
        }?.name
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

    init(fileManager: FileManager = .default, fetcher: any ContactFetching = ContactFetcher(),
         cache: ContactCacheStore? = nil) {
        self.cache = cache ?? ContactCacheStore(fileManager: fileManager)
        self.fetcher = fetcher
        // Contacts belong to mobile phone data. Show a native copy when the module is offline or the system contact database is not readable.
        contacts = self.cache.load()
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
                await self?.refresh(force: true)
            }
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
        do {
            // After the phone restart may read to an empty array first when the data protection is not unlocked; retry disk cache every front desk refresh.
            let cachedContacts = cache.load()
            if !cachedContacts.isEmpty {
                contacts = cachedContacts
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
            contacts = try await Task.detached(priority: .userInitiated) {
                try fetcher.fetchAll()
            }.value
            guard cache.save(contacts) else {
                errorMessage = "Contacts read, but saving to native failed"
                return
            }
            errorMessage = nil
        } catch {
            isAuthorized = false
            isLimitedAccess = false
            errorMessage = error.localizedDescription
        }
    }

    func contact(for number: String) -> Contact? {
        let target = Self.normalized(number)
        guard !target.isEmpty else { return nil }
        if let exact = contacts.first(where: { $0.phones.contains(target) }) { return exact }
        guard target.count >= 7 else { return nil }
        let suffix = target.suffix(7)
        return contacts.first { contact in
            contact.phones.contains { $0.count >= 7 && $0.hasSuffix(suffix) }
        }
    }

    func deleteContact(id: String) async throws {
        guard isAuthorized else { return }
        try await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            let cn = try store.unifiedContact(withIdentifier: id, keysToFetch: [CNContactIdentifierKey as CNKeyDescriptor])
            guard let mutable = cn.mutableCopy() as? CNMutableContact else { return }
            let req = CNSaveRequest()
            req.delete(mutable)
            try store.execute(req)
        }.value
        contacts.removeAll { $0.id == id }
        await loadIfAuthorized(force: true)
    }

    /// Returns the matched contact's display name (or nil if unknown).
    /// Safe to call synchronously during incoming CallKit presentation, even on cold background launch.
    func resolvedCallerName(for number: String?) -> String? {
        guard let number, !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let cached = contact(for: number)?.name, !cached.isEmpty {
            return cached
        }
        if contacts.isEmpty {
            let reloaded = cache.load()
            if !reloaded.isEmpty {
                contacts = reloaded
                if let hit = contact(for: number)?.name, !hit.isEmpty { return hit }
            }
        }
        if let live = try? ContactFetcher().displayName(for: number), !live.isEmpty {
            return live
        }
        return nil
    }

    func displayName(for number: String?) -> String {
        guard let number, !number.isEmpty else { return "Unknown number" }
        return resolvedCallerName(for: number) ?? number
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
