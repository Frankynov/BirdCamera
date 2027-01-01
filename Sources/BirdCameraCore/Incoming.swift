import CryptoKit
import Foundation

/// An original on its way here. It's written to disk as it arrives, so that a video can be watched meanwhile, and so that
/// it can go on from where it was when something more urgent came first.
public final class Incoming: @unchecked Sendable {
    public enum State: Sendable { case arriving, finished, abandoned }

    public let file: RemoteFile
    /// Where it will be.
    let folder: PictureFolder
    private let part: URL
    private let handle: FileHandle
    private let lock = NSLock()
    private var hasher = SHA256()
    private var bytes: Int64 = 0, total: Int64?, mark: String?, now = State.arriving
    private var watchers: [UUID: @Sendable () -> Void] = [:]

    public var received: Int64 { lock.withLock { bytes } }
    /// Nil until the camera has told.
    public var length: Int64? { lock.withLock { total } }
    public var state: State { lock.withLock { now } }
    var tag: String? { lock.withLock { mark } }

    init(_ file: RemoteFile, in folder: PictureFolder) throws {
        self.file = file
        self.folder = folder
        // A name of its own: another Mac, or an older download of the same file, must not write in this one or take it away.
        part = folder.url.appending(path: ".\(file.name).\(UUID().uuidString.prefix(8)).part")
        // In a shared folder, someone could have left a link of that name, leading to another file.
        let descriptor = open(part.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw errno == ENOSPC ? CollectError.noRoom : CocoaError(.fileWriteUnknown) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    deinit { if state != .finished { try? FileManager.default.removeItem(at: part) } }

    // MARK: Watching

    /// Called on any queue, each time more has arrived and at the end.
    public func watch(_ action: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { watchers[id] = action }
        return id
    }
    public func unwatch(_ id: UUID) { lock.withLock { watchers[id] = nil } }

    private func change(_ changes: () -> Void) {
        let told = lock.withLock { changes(); return Array(watchers.values) }
        told.forEach { $0() }
    }

    /// What has already arrived of these bytes. Goes on working once the file has its final name, or after it was deleted.
    public func read(at offset: Int64, count: Int) -> Data? {
        let available = Int(min(Int64(count), received - offset))
        guard offset >= 0, available > 0 else { return nil }
        var data = Data(count: available)
        let read = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, available, off_t(offset)) }
        return read > 0 ? data.prefix(read) : nil
    }

    // MARK: Writing, by the collector only

    func begin(at offset: Int64, length: Int64?, tag: String?) throws {
        if offset != received {  // the camera sends everything again
            guard offset == 0 else { throw URLError(.badServerResponse) }
            try handle.truncate(atOffset: 0)
            hasher = SHA256()
        } else if offset > 0, tag != self.tag || length != self.length {  // it goes on with another file than the one begun
            throw CameraError.badAnswer(416)
        }
        change { bytes = offset; total = length; mark = tag }
    }

    func append(_ data: Data) throws {
        do { try handle.write(contentsOf: data) } catch CocoaError.fileWriteOutOfSpace { throw CollectError.noRoom }
        hasher.update(data: data)
        change { bytes += Int64(data.count) }
    }

    func abandon() {
        change {
            guard now == .arriving else { return }
            now = .abandoned
            try? FileManager.default.removeItem(at: part)
        }
    }

    /// Reads the copy back from the disk, and only then gives it its name. False if the camera hadn't finished writing it.
    func finish(in folder: PictureFolder) throws -> Bool {
        let wanted = hasher.finalize(), files = FileManager.default, name = file.name
        try handle.synchronize()
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        defer { _ = fcntl(handle.fileDescriptor, F_NOCACHE, 0) }
        guard Self.hash({ self.read(at: $0, count: 1 << 20) }) == wanted else { abandon(); throw CollectError.copyDiffers }
        guard Self.isComplete(name, size: received, read: { self.read(at: $0, count: $1) }) else { abandon(); return false }

        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var target = folder.url.appending(path: name), number = 2
        while files.fileExists(atPath: target.path) {
            if Self.hash(of: target) == wanted {
                try? files.removeItem(at: part)
                change { now = .finished }
                return true
            }
            target = folder.url.appending(path: "\(stem)_\(number).\(ext)")
            number += 1
        }
        // Together with the state: nothing can be abandoned between the two.
        try lock.withLock {
            guard now == .arriving else { throw CancellationError() }
            try files.moveItem(at: part, to: target)
            now = .finished
        }
        change {}
        return true
    }

    private static func hash(_ read: (Int64) -> Data?) -> SHA256.Digest {
        var hasher = SHA256(), offset: Int64 = 0
        while let data = read(offset) { hasher.update(data: data); offset += Int64(data.count) }
        return hasher.finalize()
    }

    static func hash(of url: URL) -> SHA256.Digest? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return hash { _ in (try? handle.read(upToCount: 1 << 20)).flatMap { $0.isEmpty ? nil : $0 } }
    }

    static func isComplete(_ name: String, size: Int64, read: (Int64, Int) -> Data?) -> Bool {
        if name.hasSuffix(".jpg") { return size > 4 && read(0, 2) == Data([0xFF, 0xD8]) && read(size - 2, 2) == Data([0xFF, 0xD9]) }
        // mp4: a chain of blocks that must end exactly at the end of the file.
        var position: Int64 = 0, kinds: Set<String> = [], blocks = 0
        while position < size, blocks < 10_000 {
            blocks += 1
            guard let head = read(position, 16).map([UInt8].init), head.count >= 8 else { return false }
            func number(_ bytes: Range<Int>) -> UInt64 { head[bytes].reduce(0) { $0 << 8 | UInt64($1) } }
            var length = number(0..<4)
            if length == 1 {
                guard head.count == 16 else { return false }
                length = number(8..<16)
            } else if length == 0 { length = UInt64(size - position) }
            guard length >= 8, length <= UInt64(size - position) else { return false }
            kinds.insert(String(decoding: head[4..<8], as: UTF8.self))
            position += Int64(length)
        }
        return position == size && kinds.isSuperset(of: ["moov", "mdat"])
    }
}
