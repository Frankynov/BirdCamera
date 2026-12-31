import Foundation

public enum CaptureMode: String, CaseIterable, Sendable {
    case photo, video, timelapse
    /// Version 0.1.0 stored "photos" and "videos".
    public init?(stored: String) { self.init(rawValue: stored == "photos" ? "photo" : stored == "videos" ? "video" : stored) }
}

/// Everything the camera can be told, in the shape its web API uses. It only takes them all at once.
public struct CameraSettings: Codable, Equatable, Sendable {
    public enum Sensitivity: String, Codable, CaseIterable, Sendable { case less, normal = "default", more }
    public struct Exposure: Codable, Equatable, Sendable {
        public var mode: String
        public var iso: Int
        /// In microseconds; 0 when the camera chooses.
        public var shutterSpeed: Int
        enum CodingKeys: String, CodingKey { case mode, iso, shutterSpeed = "shutter_speed" }
        public init(mode: String, iso: Int, shutterSpeed: Int) { self.mode = mode; self.iso = iso; self.shutterSpeed = shutterSpeed }
    }
    public struct Timelapse: Codable, Equatable, Sendable {
        public var active: Bool
        public var interval: Int
        public init(active: Bool, interval: Int) { self.active = active; self.interval = interval }
    }

    public var rotation: Bool
    public var exposure: Exposure
    public var sensitivity: Sensitivity
    public var timelapse: Timelapse

    public init(rotation: Bool = false, exposure: Exposure = .init(mode: "auto", iso: 0, shutterSpeed: 0),
                sensitivity: Sensitivity = .normal, timelapse: Timelapse = .init(active: false, interval: 30)) {
        self.rotation = rotation; self.exposure = exposure; self.sensitivity = sensitivity; self.timelapse = timelapse
    }

    public var isManual: Bool {
        get { exposure.mode == "off" }
        set {
            guard newValue != isManual else { return }
            exposure = newValue ? .init(mode: "off", iso: 100, shutterSpeed: 8000) : .init(mode: "auto", iso: 0, shutterSpeed: 0)
        }
    }

    /// 1/30 of a second to 1/4000. The camera films 25 pictures a second, so it can't expose for longer than 1/25.
    public static let shutterFractions = [30, 60, 125, 250, 500, 1000, 2000, 4000]
    public static let isoValues = [100, 200, 400, 800]
    public static let intervals = [10, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]

    /// The nearest choice of the list: another page may have set a value in between.
    public var shutterFraction: Int {
        get {
            guard exposure.shutterSpeed > 0 else { return 125 }
            let wanted = log(1_000_000 / Double(exposure.shutterSpeed))
            return Self.shutterFractions.min { abs(log(Double($0)) - wanted) < abs(log(Double($1)) - wanted) }!
        }
        set { exposure.shutterSpeed = 1_000_000 / newValue }
    }
}
