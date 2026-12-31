import Foundation
import Network

public struct FoundCamera: Identifiable, Hashable, Sendable {
    /// What to connect to: its name when it has one, since the router can give it another number later.
    public let address: String
    public let ip: String
    public let capture: CaptureMode?
    public var id: String { ip }
}

/// Looks for cameras on the home network. They don't announce themselves, so each address gets a knock on the web port,
/// and those that open it get the one question only a My Naturewatch camera answers this way.
public struct NetworkScan: Sendable {
    public enum Event: Sendable, Equatable { case progress(Double), found(FoundCamera), notAllowed }

    public let hosts: [String]
    let port: UInt16, patience: Double

    public init(hosts: [String] = Self.localHosts(), port: UInt16 = 80, patience: Double = 2.5) {
        self.hosts = hosts; self.port = port; self.patience = patience
    }

    public func events() -> AsyncStream<Event> {
        AsyncStream { continuation in
            let work = Task {
                await withTaskGroup(of: Bool.self) { group in
                    var next = hosts.makeIterator(), finished = 0, refused = false
                    func add() {
                        guard !Task.isCancelled, let host = next.next() else { return }
                        group.addTask {
                            switch await knock(host) {
                            case .open: if let camera = await ask(host) { continuation.yield(.found(camera)) }
                            case .closed: break
                            case .notAllowed: return true
                            }
                            return false
                        }
                    }
                    for _ in 0..<64 { add() }
                    while let notAllowed = await group.next() {
                        if notAllowed, !refused { refused = true; continuation.yield(.notAllowed) }
                        finished += 1
                        continuation.yield(.progress(Double(finished) / Double(hosts.count)))
                        add()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    enum Answer: Sendable { case open, closed, notAllowed }

    func knock(_ host: String) async -> Answer {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let answers = AsyncStream<Answer> { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.yield(.open)
                case .waiting: continuation.yield(connection.currentPath?.unsatisfiedReason == .localNetworkDenied ? .notAllowed : .closed)
                case .failed: continuation.yield(.closed)
                case .cancelled: continuation.finish()
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
        let limit = Task { try await Task.sleep(for: .seconds(patience)); connection.cancel() }
        defer { limit.cancel(); connection.cancel() }
        return await withTaskCancellationHandler {
            for await answer in answers { return answer }
            return .closed
        } onCancel: { connection.cancel() }
    }

    func ask(_ host: String) async -> FoundCamera? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let suffix = port == 80 ? "" : ":\(port)"
        guard let url = URL(string: "http://\(host)\(suffix)/api/session"),
              let (data, response) = try? await session.data(for: URLRequest(url: url), delegate: NoRedirect()),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONDecoder().decode(CaptureSession.self, from: data),
              answer.mode == "inactive" || answer.capture != nil else { return nil }
        let name = await Task.detached { Self.localName(of: host) }.value
        return FoundCamera(address: (name ?? host) + suffix, ip: host, capture: answer.capture)
    }

    /// Other devices send their visitors to a secure page, or to the internet.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// The usual name of these cameras, if it leads to this one. Networks rarely tell a name from a number, so ask the other way round.
    static func localName(of ip: String, among names: [String] = ["mynaturewatchcamera.local"]) -> String? {
        names.first { addresses(of: $0).contains(ip) }
    }

    static func addresses(of name: String) -> [String] {
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(name, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = [], item = list
        while let current = item?.pointee {
            item = current.ai_next
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.ai_addr, current.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(cString: buffer))
            }
        }
        return found
    }

    /// Every address of the Wi-Fi and wired networks this device is on. No VPN, no phone network.
    public static func localHosts() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var hosts: [String] = [], item = list
        while let current = item?.pointee {
            item = current.ifa_next
            guard String(cString: current.ifa_name).hasPrefix("en"), Int32(current.ifa_flags) & IFF_UP != 0,
                  let address = current.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), let mask = current.ifa_netmask else { continue }
            func number(_ pointer: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            for host in Self.hosts(around: number(address), mask: number(mask)) where !hosts.contains(host) { hosts.append(host) }
        }
        return hosts
    }

    /// In a very large network, only the 254 addresses around this device.
    static func hosts(around address: UInt32, mask: UInt32) -> [String] {
        guard address >> 16 != 0xA9FE else { return [] }  // 169.254: not connected to anything
        let mask = ~mask > 1023 ? 0xFFFF_FF00 : mask
        let first = address & mask, last = first | ~mask
        guard last - first > 2 else { return [] }
        return (first + 1..<last).map { "\($0 >> 24).\($0 >> 16 & 255).\($0 >> 8 & 255).\($0 & 255)" }
    }
}
