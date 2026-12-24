import Foundation
import Network
import Darwin

/// Detects whether an address belongs to the iPhone's own Wi-Fi subnet.
enum LocalWiFiSubnet {
    static func contains(_ host: String) -> Bool {
        guard let target = NetworkRoutePreferences.parseIPv4(host) else { return false }
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return false }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.pointee.ifa_netmask else { continue }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if matches(target: target, local: ip, netmask: mask) { return true }
        }
        return false
    }

    static func matches(target: UInt32, local: UInt32, netmask: UInt32) -> Bool {
        guard netmask != 0 else { return false }
        return target & netmask == local & netmask
    }

    static func matches(host: String, local: String, netmask: String) -> Bool {
        guard let target = NetworkRoutePreferences.parseIPv4(host),
              let ip = NetworkRoutePreferences.parseIPv4(local),
              let mask = NetworkRoutePreferences.parseIPv4(netmask) else { return false }
        return matches(target: target, local: ip, netmask: mask)
    }

    /// Local IPv4 addresses are part of the WiFi identity. DHCP can change the
    /// address while the interface/gateway tuple stays identical; without this,
    /// NWPathMonitor would not invalidate a cached VoWLAN LAN host.
    static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard String(cString: entry.pointee.ifa_name).hasPrefix("en") else { continue }
            guard let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(address.pointee.sa_len)
            if getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.append(String(cString: host))
            }
        }
        return result.sorted()
    }
}

/// Shared by the app and its extension; no AppModel/controller dependency.
enum VoWLANNetworkRoutePolicy {
    static func permitsDirectIPv4(_ host: String,
                                  custom: [NetworkRoutePreferences.Prefix] = NetworkRoutePreferences.stored()) -> Bool {
        // Public address is always rejected; built-in private network plus user added net segment in settings page.
        NetworkRoutePreferences.permitsPrivateIPv4(host, custom: custom)
    }
    static func usesSystemRouting(host: String) -> Bool {
        // A LAN address on THIS Wi-Fi subnet must bypass a VPN/Tailscale route that
        // also advertises the same prefix; otherwise local VoWLAN requests time out.
        // Remote LANs, 100.64/10 peers and all off-Wi-Fi cases still use the system route.
        usesSystemRouting(host: host, isLocalSubnet: LocalWiFiSubnet.contains(host))
    }

    static func usesSystemRouting(host: String, isLocalSubnet: Bool) -> Bool {
        // DNS routes are admitted only by the explicit TLS endpoint constructor.
        (NetworkRoutePreferences.parseIPv4(host) == nil || permitsDirectIPv4(host)) && !isLocalSubnet
    }

    /// True only for tailnet/CGNAT addresses. A plain 192.168/10 LAN must not be
    /// labelled as a VPN route just because it travels through the system route.
    static func isOverlayHost(_ host: String) -> Bool {
        guard let value = NetworkRoutePreferences.parseIPv4(host) else { return false }
        return value >> 24 == 100 && (64...127).contains((value >> 16) & 0xFF)
    }
}

/// Module HTTP response; transport layer only retains the fields that are really needed for upper decoding and error handling.
struct WiredHTTPResponse: Sendable {
    let statusCode: Int
    let body: Data
}

/// Fixed network path for VoWLAN requests using Network.framework: local Wi-Fi subnets force Wi-Fi,
/// Remote LAN with 100.64/10 system routing (Tailscale/VPN).
final class WiredHTTPTransport: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.jieden.airsim.wired-http", qos: .userInitiated)

    init() {}

    /// Safe to retry only for callers whose request is idempotent (for example
    /// enabling the audio host). Do not use this for dial/SMS/answer POSTs.
    static func isRetryableTransportFailure(_ error: Error) -> Bool {
        guard let error = error as? WiredHTTPError else { return false }
        switch error {
        case .wiredPathUnavailable, .connectionFailed, .connectionClosed, .timedOut:
            return true
        case .invalidRequest, .sendFailed, .receiveFailed, .responseTooLarge,
             .invalidResponse, .incompleteResponse, .unreadableUpload:
            return false
        }
    }

    /// Permits a read-only operation-status lookup, NEVER replaying a POST.
    static func permitsOperationStatusLookup(after error: Error) -> Bool {
        guard let error = error as? WiredHTTPError else { return false }
        switch error {
        case .invalidRequest, .unreadableUpload: return false
        default: return true
        }
    }

    static func allowsInterfaceFallback(httpMethod: String?) -> Bool {
        switch httpMethod?.uppercased() ?? "GET" {
        case "GET", "HEAD": return true
        default: return false
        }
    }

    static func pathSetupTimeout(systemRouting: Bool, requestTimeout: TimeInterval) -> TimeInterval? {
        // VPN establishment uses the request deadline, not the short Wi-Fi path probe deadline.
        systemRouting ? nil : min(1.5, max(1, requestTimeout))
    }

    func send(_ request: URLRequest, uploadFileURL: URL? = nil) async throws -> WiredHTTPResponse {
        try Task.checkCancellation()
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host,
              let rawPort = UInt16(exactly: url.port ?? (scheme == "https" ? 443 : 80)),
              let port = NWEndpoint.Port(rawValue: rawPort) else {
            throw WiredHTTPError.invalidRequest
        }

        let body: WiredHTTPBody
        if let uploadFileURL {
            let attributes = try FileManager.default.attributesOfItem(atPath: uploadFileURL.path)
            guard let size = attributes[.size] as? NSNumber else {
                throw WiredHTTPError.unreadableUpload
            }
            body = .file(uploadFileURL, size.uint64Value)
        } else if let data = request.httpBody, !data.isEmpty {
            body = .data(data)
        } else {
            body = .none
        }

        if scheme == "https" {
            return try await sendOnce(request, host: NWEndpoint.Host(host), port: port,
                                      body: body, route: .system, tls: true)
        }
        if VoWLANNetworkRoutePolicy.usesSystemRouting(host: host) {
            return try await sendOnce(
                request, host: NWEndpoint.Host(host), port: port, body: body, route: .system)
        }

        do {
            return try await sendOnce(
                request, host: NWEndpoint.Host(host), port: port, body: body, route: .type(.wifi))
        } catch {
            try Task.checkCancellation()
            guard Self.allowsInterfaceFallback(httpMethod: request.httpMethod),
                  (error as? WiredHTTPError)?.isInterfaceFailure == true else { throw error }
            // A local address can also be reached through a VPN when the phone is not on
            // the Wi-Fi subnet; allow the system route as a read-only fallback.
            return try await sendOnce(
                request, host: NWEndpoint.Host(host), port: port, body: body, route: .system)
        }
    }

    private func sendOnce(
        _ request: URLRequest,
        host: NWEndpoint.Host,
        port: NWEndpoint.Port,
        body: WiredHTTPBody,
        route: WiredInterfaceRoute,
        tls: Bool = false
    ) async throws -> WiredHTTPResponse {
        let cancellation = WiredHTTPRequestCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let operation = WiredHTTPRequestOperation(
                    request: request, host: host, port: port, body: body,
                    route: route, tls: tls, queue: queue, continuation: continuation)
                cancellation.install(operation)
            }
        } onCancel: { cancellation.cancel() }
    }
}

/// Cancellation may race installation or a network callback. Operation state
/// and continuation completion remain confined to the operation's serial queue.
private final class WiredHTTPRequestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var operation: WiredHTTPRequestOperation?
    private var cancelled = false

    func install(_ next: WiredHTTPRequestOperation) {
        lock.lock()
        operation = next
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled { next.cancel() } else { next.start() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = operation
        lock.unlock()
        current?.cancel()
    }
}

private enum WiredInterfaceRoute {
    case system
    case type(NWInterface.InterfaceType)

    var usesSystemRouting: Bool {
        if case .system = self { return true }
        return false
    }

    var description: String {
        switch self {
        case .system: return "system-route"
        case let .type(type): return String(describing: type)
        }
    }

    func matches(_ path: NWPath?) -> Bool {
        guard let path else { return false }
        switch self {
        case .system: return path.status == .satisfied
        case let .type(type):
            return path.usesInterfaceType(type)
        }
    }
}

private enum WiredHTTPBody {
    case none
    case data(Data)
    case file(URL, UInt64)

    var length: UInt64 {
        switch self {
        case .none: return 0
        case let .data(data): return UInt64(data.count)
        case let .file(_, length): return length
        }
    }
}

/// Use a separate TCP connection and Connection: close for a single request to avoid multiplexing of the defunct Wi-Fi path after the screen is restored.
private final class WiredHTTPRequestOperation: @unchecked Sendable {
    private static let maximumResponseBytes = 32 * 1_024 * 1_024
    private static let uploadChunkBytes = 64 * 1_024

    private let request: URLRequest
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let body: WiredHTTPBody
    private let route: WiredInterfaceRoute
    private let queue: DispatchQueue
    private let continuation: CheckedContinuation<WiredHTTPResponse, Error>
    private let connection: NWConnection
    private var responseData = Data()
    private var uploadHandle: FileHandle?
    private var keepAlive: WiredHTTPRequestOperation?
    private var requestStarted = false
    private var finished = false

    init(
        request: URLRequest,
        host: NWEndpoint.Host,
        port: NWEndpoint.Port,
        body: WiredHTTPBody,
        route: WiredInterfaceRoute,
        tls: Bool,
        queue: DispatchQueue,
        continuation: CheckedContinuation<WiredHTTPResponse, Error>
    ) {
        self.request = request
        self.host = host
        self.port = port
        self.body = body
        self.route = route
        self.queue = queue
        self.continuation = continuation

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        // Default Network.framework trust evaluation validates the DNS name and
        // certificate chain. Never install a permissive verify block or downgrade.
        let parameters = NWParameters(tls: tls ? NWProtocolTLS.Options() : nil, tcp: tcp)
        switch route {
        case .system: break // Let iOS select the active VPN route, including cellular underlay.
        case let .type(type): parameters.requiredInterfaceType = type
        }
        connection = NWConnection(host: host, port: port, using: parameters)
    }

    func start() {
        queue.async { self.startOnQueue() }
    }

    func cancel() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func startOnQueue() {
        guard !finished else { return }
        // NWConnection callbacks use weak references; self-held by the operation before the request ends, avoiding early release after local variables leave scope.
        keepAlive = self
#if DEBUG
        connection.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let interfaces = path.availableInterfaces.map { "\($0.name):\($0.type)" }.joined(separator: ",")
            print(String(describing: "[iTamas Network] route=\(self.route.description) status=\(path.status) reason=\(path.unsatisfiedReason) available=\(interfaces)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
        }
#endif
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                guard !self.requestStarted else { return }
                guard self.route.matches(self.connection.currentPath) else {
                    self.finish(.failure(WiredHTTPError.wiredPathUnavailable))
                    return
                }
                self.requestStarted = true
                self.receiveNextChunk()
                self.sendRequest()
            case let .failed(error):
                self.finish(.failure(WiredHTTPError.connectionFailed(error.localizedDescription)))
#if DEBUG
            case let .waiting(error):
                print(String(describing: "[iTamas Network] route=\(self.route.description) waiting=\(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            case .cancelled:
                if !self.finished { self.finish(.failure(WiredHTTPError.connectionClosed)) }
            default:
                break
            }
        }
        connection.start(queue: queue)

        // Connections may be waiting when strict paths do not match; requests have not been sent, safe to the upper level to decide whether to fall back.
        if let pathTimeout = WiredHTTPTransport.pathSetupTimeout(
            systemRouting: route.usesSystemRouting, requestTimeout: request.timeoutInterval
        ) {
            queue.asyncAfter(deadline: .now() + pathTimeout) { [weak self] in
                guard let self, !self.finished, !self.requestStarted else { return }
                self.finish(.failure(WiredHTTPError.wiredPathUnavailable))
            }
        }

        let timeout = max(1, request.timeoutInterval)
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, !self.finished else { return }
            self.finish(.failure(WiredHTTPError.timedOut))
        }
    }

    private func sendRequest() {
        do {
            let header = try makeHeader()
            let hasBody = body.length > 0
            connection.send(
                content: header,
                contentContext: .defaultStream,
                // HTTP/1.1 has declared the request body boundary via Content-Length. You can’t put it here
                // NWConnection stream marks completion, otherwise GET turns off TCP half-earlier,
                // The request.Context of the Go long poll is cancelled and returns a 200 empty body.
                isComplete: false,
                completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    if let error {
                        self.finish(.failure(WiredHTTPError.sendFailed(error.localizedDescription)))
                    } else if hasBody {
                        self.sendBody()
                    }
                }
            )
        } catch {
            finish(.failure(error))
        }
    }

    private func makeHeader() throws -> Data {
        guard let url = request.url else { throw WiredHTTPError.invalidRequest }
        let method = request.httpMethod?.uppercased() ?? "GET"
        guard method.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-") }) else {
            throw WiredHTTPError.invalidRequest
        }

        var path = url.path.isEmpty ? "/" : url.path
        if let query = url.query, !query.isEmpty { path += "?" + query }
        guard !path.contains("\r"), !path.contains("\n") else {
            throw WiredHTTPError.invalidRequest
        }

        var headers = request.allHTTPHeaderFields ?? [:]
        headers["Host"] = "\(host):\(port.rawValue)"
        headers["Connection"] = "close"
        headers["Accept"] = "application/json"
        headers["Content-Length"] = String(body.length)

        var lines = ["\(method) \(path) HTTP/1.1"]
        for (name, value) in headers.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
            guard !name.isEmpty,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }),
                  !value.contains("\r"), !value.contains("\n") else {
                throw WiredHTTPError.invalidRequest
            }
            lines.append("\(name): \(value)")
        }
        lines.append("")
        lines.append("")
        guard let data = lines.joined(separator: "\r\n").data(using: .utf8) else {
            throw WiredHTTPError.invalidRequest
        }
        return data
    }

    private func sendBody() {
        switch body {
        case .none:
            break
        case let .data(data):
            send(data)
        case let .file(url, _):
            do {
                uploadHandle = try FileHandle(forReadingFrom: url)
                sendNextFileChunk()
            } catch {
                finish(.failure(WiredHTTPError.unreadableUpload))
            }
        }
    }

    private func sendNextFileChunk() {
        guard let uploadHandle else {
            finish(.failure(WiredHTTPError.unreadableUpload))
            return
        }
        do {
            let data = try uploadHandle.read(upToCount: Self.uploadChunkBytes) ?? Data()
            if data.isEmpty {
                // File length declared via Content-Length, TCP FIN is not sent; server can still
                // Returns the update result on the same connection.
                send(Data())
            } else {
                send(data) { [weak self] in self?.sendNextFileChunk() }
            }
        } catch {
            finish(.failure(WiredHTTPError.unreadableUpload))
        }
    }

    private func send(_ data: Data, completion: (() -> Void)? = nil) {
        connection.send(
            content: data,
            contentContext: .defaultStream,
            isComplete: false,
            completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if let error {
                    self.finish(.failure(WiredHTTPError.sendFailed(error.localizedDescription)))
                } else {
                    completion?()
                }
            }
        )
    }

    private func receiveNextChunk() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                guard self.responseData.count + data.count <= Self.maximumResponseBytes else {
                    self.finish(.failure(WiredHTTPError.responseTooLarge))
                    return
                }
                self.responseData.append(data)
            }
            if let error {
                // Modules occasionally use RST to end connections when executing ATDs; if the full HTTP response has arrived, the response should fail instead of false positives.
                if let response = try? WiredHTTPResponseParser.parse(self.responseData) {
                    self.finish(.success(response))
                } else {
                    self.finish(.failure(WiredHTTPError.receiveFailed(error.localizedDescription)))
                }
            } else if isComplete {
                do {
                    self.finish(.success(try WiredHTTPResponseParser.parse(self.responseData)))
                } catch {
                    self.finish(.failure(error))
                }
            } else {
                self.receiveNextChunk()
            }
        }
    }

    private func finish(_ result: Result<WiredHTTPResponse, Error>) {
        guard !finished else { return }
        finished = true
        try? uploadHandle?.close()
        uploadHandle = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
        keepAlive = nil
    }

}

/// Independently parse HTTP/1.1 responses for network-free testing of Go Agent’s fixed length and block responses.
enum WiredHTTPResponseParser {
    static func parse(_ data: Data) throws -> WiredHTTPResponse {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator),
              let headerText = String(data: data[..<range.lowerBound], encoding: .isoLatin1) else {
            throw WiredHTTPError.invalidResponse
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { throw WiredHTTPError.invalidResponse }
        let statusFields = statusLine.split(separator: " ", maxSplits: 2)
        guard statusFields.count >= 2,
              statusFields[0].hasPrefix("HTTP/"),
              let statusCode = Int(statusFields[1]) else {
            throw WiredHTTPError.invalidResponse
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let encodedBody = Data(data[range.upperBound...])
        let body: Data
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            body = try decodeChunkedBody(encodedBody)
        } else if let lengthText = headers["content-length"], let length = Int(lengthText) {
            guard length >= 0, encodedBody.count >= length else {
                throw WiredHTTPError.incompleteResponse
            }
            body = Data(encodedBody.prefix(length))
        } else {
            body = encodedBody
        }
        return WiredHTTPResponse(statusCode: statusCode, body: body)
    }

    private static func decodeChunkedBody(_ data: Data) throws -> Data {
        let lineBreak = Data("\r\n".utf8)
        var cursor = data.startIndex
        var decoded = Data()

        while cursor < data.endIndex {
            guard let sizeRange = data[cursor...].range(of: lineBreak),
                  let sizeLine = String(data: data[cursor..<sizeRange.lowerBound], encoding: .ascii),
                  let sizeToken = sizeLine.split(separator: ";", maxSplits: 1).first,
                  let size = Int(sizeToken.trimmingCharacters(in: .whitespaces), radix: 16) else {
                throw WiredHTTPError.invalidResponse
            }
            cursor = sizeRange.upperBound
            if size == 0 { return decoded }
            guard size > 0,
                  let chunkEnd = data.index(cursor, offsetBy: size, limitedBy: data.endIndex),
                  data.distance(from: chunkEnd, to: data.endIndex) >= 2,
                  data[chunkEnd..<data.index(chunkEnd, offsetBy: 2)] == lineBreak else {
                throw WiredHTTPError.incompleteResponse
            }
            decoded.append(data[cursor..<chunkEnd])
            cursor = data.index(chunkEnd, offsetBy: 2)
        }
        throw WiredHTTPError.incompleteResponse
    }
}

private enum WiredHTTPError: LocalizedError {
    case invalidRequest
    case wiredPathUnavailable
    case connectionFailed(String)
    case connectionClosed
    case sendFailed(String)
    case receiveFailed(String)
    case timedOut
    case responseTooLarge
    case invalidResponse
    case incompleteResponse
    case unreadableUpload

    var isInterfaceFailure: Bool {
        switch self {
        case .wiredPathUnavailable, .connectionFailed, .connectionClosed, .timedOut:
            return true
        case .invalidRequest, .sendFailed, .receiveFailed, .responseTooLarge,
             .invalidResponse, .incompleteResponse, .unreadableUpload:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidRequest: return "VoWLAN request format is invalid"
        case .wiredPathUnavailable: return "No available VoWLAN network path found"
        case let .connectionFailed(message): return "VoWLAN Connection failed:\(message)"
        case .connectionClosed: return "VoWLAN connection is closed"
        case let .sendFailed(message): return "VoWLAN Request to send failed:\(message)"
        case let .receiveFailed(message): return "VoWLAN Response to Receive Failed:\(message)"
        case .timedOut: return "VoWLAN Request Timeout"
        case .responseTooLarge: return "VoWLAN Response Exceeds Security Size Limit"
        case .invalidResponse: return "Agent returned an invalid HTTP response"
        case .incompleteResponse: return "HTTP response returned by agent is incomplete"
        case .unreadableUpload: return "Unable to read update package"
        }
    }
}
