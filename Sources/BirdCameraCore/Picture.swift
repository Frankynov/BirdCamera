import Foundation

/// The camera names its files after the time they were taken: 2026-12-31-09-26-36.jpg
/// That time is always UTC, whatever the time zone set on the Pi (utcfromtimestamp in its ChangeDetector.py).
public enum PictureName {
    public static func isFromCamera(_ name: String) -> Bool { name.wholeMatch(of: #/[0-9]{4}(-[0-9]{2}){5}\.(jpg|mp4)/#) != nil }

    /// Also accepts the "_2" added when two different pictures have the same name.
    public static func date(_ name: String) -> Date? {
        guard let m = name.wholeMatch(of: #/([0-9]{4})-([0-9]{2})-([0-9]{2})-([0-9]{2})-([0-9]{2})-([0-9]{2})(_[0-9]+)?\.(jpg|mp4)/#) else { return nil }
        let parts = DateComponents(timeZone: .gmt, year: Int(m.1), month: Int(m.2), day: Int(m.3), hour: Int(m.4), minute: Int(m.5), second: Int(m.6))
        return Calendar.current.date(from: parts)
    }
}

public struct BirdPicture: Identifiable, Hashable, Sendable {
    public let url: URL
    public let date: Date
    public var id: URL { url }
    public var isVideo: Bool { url.pathExtension == "mp4" }
}

public struct PictureDay: Identifiable, Sendable {
    public let day: Date
    public let pictures: [BirdPicture]
    public var id: Date { day }
}

/// The folder on the Mac or the NAS.
public struct PictureFolder: Sendable {
    public let url: URL
    public init(_ url: URL) { self.url = url }

    /// False when the NAS is disconnected: macOS can leave an empty /Volumes/Name behind, which is no place for pictures.
    public var isAvailable: Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return false }
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return true }
        let volume = try? url.resourceValues(forKeys: [.volumeURLKey]).volume
        return volume.map { $0.path != "/" } ?? false
    }

    public func sizes() -> [String: Int64] {
        let files = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return Dictionary(files.compactMap { file in
            (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { (file.lastPathComponent, Int64($0)) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func size(of name: String) -> Int64? {
        // A new URL each time: the values of an old one are remembered.
        (try? url.appending(path: name).resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    /// Newest day first, and within a day newest picture first.
    public func days() -> [PictureDay] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        let pictures = names.compactMap { name in PictureName.date(name).map { BirdPicture(url: url.appending(path: name), date: $0) } }
        return Dictionary(grouping: pictures) { Calendar.current.startOfDay(for: $0.date) }
            .map { PictureDay(day: $0.key, pictures: $0.value.sorted { ($0.date, $0.url.path) > ($1.date, $1.url.path) }) }
            .sorted { $0.day > $1.day }
    }
}
