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
    /// Where it is, or where it will be once it has arrived: so it stays the same picture.
    public let url: URL
    public let date: Date
    /// False until it's in the picture folder.
    public let isHere: Bool
    /// What can be read: in the picture folder, or among the opened ones, which nobody has chosen to keep yet.
    public let file: URL?
    /// It will be downloaded without anyone opening it.
    public let isComing: Bool
    /// In bytes; nil until it's known.
    public let size: Int64?
    public var id: URL { url }
    public var name: String { url.lastPathComponent }
    public var isVideo: Bool { url.pathExtension == "mp4" }

    /// Opened, and neither kept nor discarded.
    public var isOpened: Bool { !isHere && file != nil }

    public init(url: URL, date: Date, isHere: Bool = true, opened: URL? = nil, isComing: Bool = false, size: Int64? = nil) {
        self.url = url; self.date = date; self.isHere = isHere; self.size = size
        file = isHere ? url : opened
        self.isComing = isComing && !isHere
    }
}

public struct PictureDay: Identifiable, Equatable, Sendable {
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

    /// Takes a copy of a file from another folder, perhaps on another disk, and reads it back before giving it its name.
    /// The one it comes from stays: someone may be watching it.
    public func adopt(_ file: URL) throws {
        guard isAvailable else { throw CollectError.folderMissing }
        let files = FileManager.default, name = file.lastPathComponent, target = url.appending(path: name)
        guard !files.fileExists(atPath: target.path) else { return }
        let part = url.appending(path: ".\(name).\(UUID().uuidString.prefix(8)).part")
        defer { try? files.removeItem(at: part) }
        do { try files.copyItem(at: file, to: part) } catch CocoaError.fileWriteOutOfSpace { throw CollectError.noRoom }
        guard let copy = Incoming.hash(of: part), copy == Incoming.hash(of: file) else { throw CollectError.copyDiffers }
        try files.moveItem(at: part, to: target)
    }

    public func size(of name: String) -> Int64? {
        // A new URL each time: the values of an old one are remembered.
        (try? url.appending(path: name).resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    func names() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] }

    /// In a folder that belongs to this app alone, before any download.
    public func removeParts() { for name in names() where name.hasPrefix(".") && name.hasSuffix(".part") { try? FileManager.default.removeItem(at: url.appending(path: name)) } }

    /// What an interrupted download left behind. Call it before any other: on the Mac, only what's old enough not to belong
    /// to another one that shares the folder.
    public func cleanUp() {
        for name in names() where name.hasPrefix(".") && name.hasSuffix(".part") && PictureName.isFromCamera(String(name.dropFirst().prefix(23))) {
            let part = url.appending(path: name)
            #if os(macOS)
            guard let date = try? part.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date.timeIntervalSinceNow < -3600 else { continue }
            #endif
            try? FileManager.default.removeItem(at: part)
        }
    }

    /// Everything here and everything on the camera, each once. Newest day first, and within a day newest picture first.
    /// The opened ones too, even if the camera can't be reached or has them no longer.
    public func days(with onCamera: [RemoteFile] = [], opened: PictureFolder? = nil, coming: Set<String>? = nil, sizes known: [RemoteFile: Int64] = [:]) -> [PictureDay] {
        let here = sizes(), looked = opened?.sizes() ?? [:], away = Dictionary(onCamera.map { ($0.name, known[$0]) }, uniquingKeysWith: { first, _ in first })
        let pictures = Set(here.keys).union(looked.keys).union(away.keys).compactMap { name in
            PictureName.date(name).map { date in
                BirdPicture(url: url.appending(path: name), date: date, isHere: here[name] != nil, opened: looked[name].flatMap { _ in opened?.url.appending(path: name) },
                            isComing: coming?.contains(name) ?? true, size: here[name] ?? looked[name] ?? away[name] ?? nil)
            }
        }
        return Dictionary(grouping: pictures) { Calendar.current.startOfDay(for: $0.date) }
            .map { PictureDay(day: $0.key, pictures: $0.value.sorted { ($0.date, $0.url.path) > ($1.date, $1.url.path) }) }
            .sorted { $0.day > $1.day }
    }
}
