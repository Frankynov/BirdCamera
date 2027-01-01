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

/// The web API of My Naturewatch Camera 1.7. The Pi Zero has one slow core: originals come one at a time (the
/// collector sees to it), and on a line of their own, so that the small answers never wait behind a video.
public final class CameraClient: Sendable {
    public let base: URL
    private let session: URLSession
    private let originals: URLSession

    public static func url(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard let url = URL(string: text), url.host() != nil, ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }

    public init(address: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        guard let url = Self.url(from: address) else { throw CameraError.badAddress }
        base = url
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 900
        session = URLSession(configuration: configuration)
        configuration.httpMaximumConnectionsPerHost = 1
        originals = URLSession(configuration: configuration)
    }

    deinit {
        session.finishTasksAndInvalidate()
        originals.finishTasksAndInvalidate()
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

    /// The small picture (320 × 180, about 20 KB) that the camera makes of each photo and video.
    public func preview(of file: RemoteFile) async throws -> Data {
        try await send("data/\(file.kind.rawValue)/thumb_\((file.name as NSString).deletingPathExtension).jpg", limit: 1 << 20)
    }

    /// An original, as it arrives. With the `tag` of what's here already, it goes on from `offset`, unless the file has changed.
    func original(_ file: RemoteFile, from offset: Int64 = 0, tag: String? = nil) -> AsyncThrowingStream<Arrival.Part, any Error> {
        var request = URLRequest(url: base.appending(path: "data/\(file.kind.rawValue)/\(file.name)"))
        if offset > 0, let tag {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(tag, forHTTPHeaderField: "If-Range")
        }
        return AsyncThrowingStream { parts in
            let task = originals.dataTask(with: request)
            task.delegate = Arrival(parts, limit: 512 << 20, resumedAt: offset)
            parts.onTermination = { _ in task.cancel() }
            task.resume()
        }
    }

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

/// Hands over an original piece by piece, with the same caution.
final class Arrival: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Part: Sendable {
        /// Where the pieces that follow belong: 0 when the camera sends everything again.
        case start(at: Int64, length: Int64?, tag: String?)
        case bytes(Data)
    }

    private let parts: AsyncThrowingStream<Part, any Error>.Continuation
    private let limit: Int64, resumedAt: Int64
    /// Only used on the session's own queue.
    private var position: Int64 = 0, end: Int64?

    init(_ parts: AsyncThrowingStream<Part, any Error>.Continuation, limit: Int64, resumedAt: Int64) {
        self.parts = parts; self.limit = limit; self.resumedAt = resumedAt
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let http = response as? HTTPURLResponse, length = response.expectedContentLength
        switch http?.statusCode {
        case 200: position = 0
        case 206:
            // "bytes 500-999/1000". Anything else than what was asked for would put the pieces in the wrong place.
            guard http?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(resumedAt)-") == true else { return refuse(URLError(.badServerResponse)) }
            position = resumedAt
        case let code: return refuse(CameraError.badAnswer(code ?? 0))
        }
        end = length >= 0 ? position + length : nil
        guard end ?? 0 <= limit else { return refuse(CameraError.tooLarge) }
        parts.yield(.start(at: position, length: end, tag: http?.value(forHTTPHeaderField: "ETag")))
        return .allow
    }

    private func refuse(_ error: any Error) -> URLSession.ResponseDisposition { parts.finish(throwing: error); return .cancel }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        position += Int64(data.count)
        guard position <= end ?? limit else { parts.finish(throwing: CameraError.tooLarge); return dataTask.cancel() }
        parts.yield(.bytes(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { parts.finish(throwing: error) }
        else if let end, position != end { parts.finish(throwing: URLError(.networkConnectionLost)) }
        else { parts.finish() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
