import Foundation

public enum MediaKind: String, Sendable, CaseIterable { case photos, videos }

public struct RemoteFile: Hashable, Sendable {
    public let kind: MediaKind
    public let name: String
    public init(kind: MediaKind, name: String) { self.kind = kind; self.name = name }
}

public struct CaptureSession: Decodable, Equatable, Sendable {
    public let mode: String
    /// Empty until the first capture after the camera starts, and kept once a capture is stopped.
    public let timeStarted: Double?
    public var capture: CaptureMode? { CaptureMode(rawValue: mode) }
    public var isCapturing: Bool { mode != "inactive" }
    public var hasJustBooted: Bool { !isCapturing && timeStarted == nil }

    enum CodingKeys: String, CodingKey { case mode, timeStarted = "time_started" }
    public init(mode: String, timeStarted: Double?) { self.mode = mode; self.timeStarted = timeStarted }
}

public enum CameraError: LocalizedError {
    case badAddress, badAnswer(Int), tooLarge
    public var errorDescription: String? {
        switch self {
        case .badAddress: "The camera's address isn't valid."
        case .tooLarge: "The camera sent far more than expected."
        case .badAnswer(let code): "The camera answered with an error (\(code))."
        }
    }
}

/// The web API of My Naturewatch Camera 1.7. The Pi Zero has one slow core, so requests go one at a time.
public final class CameraClient: Sendable {
    public let base: URL
    private let session: URLSession

    public static func url(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), url.host() != nil, ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }

    public init(address: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        guard let url = Self.url(from: address) else { throw CameraError.badAddress }
        base = url
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 900
        session = URLSession(configuration: configuration)
    }

    private func send(_ path: String, method: String = "GET", json: Data? = nil, limit: Int64 = 4 << 20) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        if let json { request.httpBody = json; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let caution = Caution(limit: limit), data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: caution) } catch {
            throw caution.wentOver ? CameraError.tooLarge : error
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw CameraError.badAnswer(code) }
        if response.expectedContentLength >= 0, response.expectedContentLength != Int64(data.count) {
            throw URLError(.networkConnectionLost)
        }
        return data
    }

    public func captureSession() async throws -> CaptureSession {
        try JSONDecoder().decode(CaptureSession.self, from: await send("api/session"))
    }

    public func start(_ mode: CaptureMode) async throws -> CaptureSession {
        try JSONDecoder().decode(CaptureSession.self, from: await send("api/session/start/\(mode.rawValue)", method: "POST"))
    }

    public func settings() async throws -> CameraSettings {
        try JSONDecoder().decode(CameraSettings.self, from: await send("api/settings"))
    }

    /// Answers with what the camera made of them.
    public func apply(_ settings: CameraSettings) async throws -> CameraSettings {
        try JSONDecoder().decode(CameraSettings.self, from: await send("api/settings", method: "POST", json: try JSONEncoder().encode(settings)))
    }

    public func stop() async throws -> CaptureSession {
        try JSONDecoder().decode(CaptureSession.self, from: await send("api/session/stop", method: "POST"))
    }

    public func files() async throws -> [RemoteFile] {
        var files: [RemoteFile] = []
        for kind in MediaKind.allCases {
            let names = try JSONDecoder().decode([String].self, from: await send("data/\(kind.rawValue)"))
            files += names.filter(PictureName.isFromCamera).map { RemoteFile(kind: kind, name: $0) }
        }
        return files.sorted { $0.name < $1.name }
    }

    public func download(_ file: RemoteFile) async throws -> Data { try await send("data/\(file.kind.rawValue)/\(file.name)", limit: 512 << 20) }
    /// Asks for the length only, not the file.
    public func size(of file: RemoteFile) async throws -> Int64 {
        var request = URLRequest(url: base.appending(path: "data/\(file.kind.rawValue)/\(file.name)"))
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request, delegate: Caution(limit: .max))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw CameraError.badAnswer(code) }
        guard response.expectedContentLength >= 0 else { throw URLError(.badServerResponse) }
        return response.expectedContentLength
    }
    public func delete(_ file: RemoteFile) async throws { _ = try await send("data/\(file.kind.rawValue)/\(file.name)", method: "DELETE") }

    /// One small picture (320 × 180). The answer is wrapped in a stream header, so cut the JPEG out.
    public func frame() async throws -> Data {
        let data = try await send("api/frame")
        guard let start = data.range(of: Data([0xFF, 0xD8])), let end = data.range(of: Data([0xFF, 0xD9]), options: .backwards),
              start.lowerBound < end.lowerBound else { throw URLError(.cannotDecodeContentData) }
        return data[start.lowerBound..<end.upperBound]
    }
}

/// Nothing proves that whoever answers is the camera. So: never let it send us to another address, and never take more than expected.
final class Caution: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let limit: Int64
    private let lock = NSLock()
    private var over = false, watch: NSKeyValueObservation?
    var wentOver: Bool { lock.withLock { over } }

    init(limit: Int64) { self.limit = limit }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let watch = task.observe(\.countOfBytesReceived) { [weak self, limit] task, _ in
            guard max(task.countOfBytesReceived, task.countOfBytesExpectedToReceive) > limit, let self else { return }
            lock.withLock { self.over = true }
            task.cancel()
        }
        lock.withLock { self.watch = watch }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
