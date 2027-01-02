import Foundation

/// How full the camera's SD card is. The camera doesn't tell, so this is worked out from the size printed on the card
/// and from what its pictures take up. Within about 1 GB.
public struct CardSpace: Equatable, Sendable {
    public enum Level: Int, Comparable, Sendable {
        case fine, low, full
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// In GB, as printed on the card.
    public static let sizes = [8, 16, 32, 64, 128, 256]
    /// The camera's own software: the system part of the My Naturewatch 1.7 image.
    static let system: Int64 = 4_200_000_000
    /// Of the size printed on the card, what's left once it's formatted (96 %, then 98 %), without the 5 % that Linux keeps
    /// for itself and the last 1 %, where the camera stops taking pictures.
    static let usable = 0.88

    /// For pictures, when there are none.
    public let room: Int64
    public let used: Int64

    /// Nil while the size isn't known.
    public init?(gigabytes: Int, used: Int64) {
        guard gigabytes > 0 else { return nil }
        room = max(1, Int64(Double(gigabytes) * 1e9 * Self.usable) - Self.system)
        self.used = used
    }

    public var left: Int64 { max(0, room - used) }
    public var fraction: Double { min(1, Double(used) / Double(room)) }

    /// 2 GB is about 120 videos: a few busy days. Small cards warn later.
    public var level: Level {
        if left < 200_000_000 { .full } else if left < min(2_000_000_000, room * 15 / 100) { .low } else { .fine }
    }

    /// Until one of them has been measured: about what the camera makes.
    static func usual(_ kind: MediaKind) -> Int64 { kind == .videos ? 17_000_000 : 1_000_000 }

    /// What these files take up. Those whose size isn't known count as the average of their kind.
    public static func used(by files: [RemoteFile], sizes: [RemoteFile: Int64]) -> Int64 {
        MediaKind.allCases.reduce(0) { total, kind in
            let all = files.filter { $0.kind == kind }, known = all.compactMap { sizes[$0] }
            return known.isEmpty ? total + Int64(all.count) * usual(kind) : total + known.reduce(0, +) * Int64(all.count) / Int64(known.count)
        }
    }
}
