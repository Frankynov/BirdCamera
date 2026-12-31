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
    case badAddress, badAnswer(Int)
    public var errorDescription: String? {
        switch self {
        case .badAddress: "The camera's address isn't valid."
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
        session = URLSession(configuration: configuration)
    }

    private func send(_ path: String, method: String = "GET", json: Data? = nil) async throws -> Data {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        if let json { request.httpBody = json; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request)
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

    public func download(_ file: RemoteFile) async throws -> Data { try await send("data/\(file.kind.rawValue)/\(file.name)") }
    public func delete(_ file: RemoteFile) async throws { _ = try await send("data/\(file.kind.rawValue)/\(file.name)", method: "DELETE") }

    /// One small picture (320 × 180). The answer is wrapped in a stream header, so cut the JPEG out.
    public func frame() async throws -> Data {
        let data = try await send("api/frame")
        guard let start = data.range(of: Data([0xFF, 0xD8])), let end = data.range(of: Data([0xFF, 0xD9]), options: .backwards),
              start.lowerBound < end.lowerBound else { throw URLError(.cannotDecodeContentData) }
        return data[start.lowerBound..<end.upperBound]
    }
}
