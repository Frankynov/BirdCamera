import CryptoKit
import Foundation

public enum CollectError: LocalizedError {
    case folderMissing, copyDiffers
    public var errorDescription: String? {
        switch self {
        case .folderMissing: "The picture folder isn't available. If it's on a network drive, connect to it first. Otherwise, choose it again in Settings."
        case .copyDiffers: "A copy didn't match the original, so the picture stays on the camera."
        }
    }
}

/// Copies files from the camera, reads each copy back, and only then deletes the original.
public actor Collector {
    public struct Result: Equatable, Sendable {
        public var collected = 0, waiting = 0
        public init(collected: Int = 0, waiting: Int = 0) { self.collected = collected; self.waiting = waiting }
    }

    private var firstSeen: [RemoteFile: Date] = [:]
    private var done: Set<RemoteFile> = []
    private var attempts: [RemoteFile: Int] = [:]
    /// Too large to be a picture or a clip: never asked for again.
    private var refused: Set<RemoteFile> = []
    /// The camera lists a picture while it's still writing it and its thumbnail.
    private let settleTime: TimeInterval

    public init(settleTime: TimeInterval = 5) { self.settleTime = settleTime }

    public func collect(_ files: [RemoteFile], from camera: CameraClient, into folder: PictureFolder, deleteFromCamera: Bool,
                        now: Date = .now, onCollected: @Sendable (Int) async -> Void = { _ in }) async throws -> Result {
        let listed = Set(files)
        firstSeen = firstSeen.filter { listed.contains($0.key) }
        done.formIntersection(listed)
        attempts = attempts.filter { listed.contains($0.key) }
        guard !files.isEmpty else { return Result() }
        guard folder.isAvailable else { throw CollectError.folderMissing }

        var result = Result()
        for file in files {
            try Task.checkCancellation()
            if refused.contains(file) { continue }
            // Pictures stay on the camera and this one is here: a copy only gets its name once verified, so don't ask about it.
            if !deleteFromCamera, Self.isStored(file.name, in: folder) { continue }
            if firstSeen[file] == nil { firstSeen[file] = now }
            if now.timeIntervalSince(firstSeen[file]!) < settleTime { result.waiting += 1; continue }
            // Collected earlier, when pictures stayed on the camera: no need to fetch it again before deleting it there.
            if !done.contains(file), let here = folder.size(of: file.name), let there = try? await camera.size(of: file), here == there { done.insert(file) }
            if !done.contains(file) {
                let data: Data
                // Gone since the list was made: another device has just collected it.
                do { data = try await camera.download(file) } catch CameraError.badAnswer(404) { continue } catch CameraError.tooLarge { refused.insert(file); continue }
                guard Self.isComplete(data, name: file.name) else { result.waiting += 1; continue }
                try Self.store(data, name: file.name, in: folder)
                done.insert(file)
                result.collected += 1
                await onCollected(result.collected)
            }
            // The server can report an error although the file is gone: the next list tells. Three tries at most.
            if deleteFromCamera, attempts[file, default: 0] < 3 {
                attempts[file, default: 0] += 1
                do { try await camera.delete(file) } catch is CameraError {}
            }
        }
        return result
    }

    /// Deletes pictures from the camera, and nothing here. One that has a copy here goes only if both are as long;
    /// one that has none goes only if it's `unwanted`. Answers with how many were kept.
    public static func delete(_ files: [RemoteFile], from camera: CameraClient, copiesIn folder: PictureFolder, unwanted: Set<String>,
                              onDeleted: @Sendable (RemoteFile) async -> Void = { _ in }) async throws -> Int {
        var kept = 0
        for file in files {
            try Task.checkCancellation()
            do {
                if let here = folder.size(of: file.name) {
                    guard try await camera.size(of: file) == here else { kept += 1; continue }
                } else if !unwanted.contains(file.name) { kept += 1; continue }
                try await camera.delete(file)
            } catch CameraError.badAnswer(404) {  // another device was faster
            } catch is CameraError { kept += 1; continue }
            await onDeleted(file)
        }
        return kept
    }

    static func isStored(_ name: String, in folder: PictureFolder) -> Bool {
        FileManager.default.fileExists(atPath: folder.url.appending(path: name).path)
    }

    static func store(_ data: Data, name: String, in folder: PictureFolder) throws {
        let files = FileManager.default, wanted = SHA256.hash(data: data)
        let part = folder.url.appending(path: ".\(name).part")
        defer { try? files.removeItem(at: part) }
        // In a shared folder, someone could have left a link of that name, leading to another file.
        try? files.removeItem(at: part)
        try data.write(to: part, options: .withoutOverwriting)
        let handle = try FileHandle(forUpdating: part)
        try handle.synchronize()
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        let copy = try handle.readToEnd() ?? Data()
        try handle.close()
        guard SHA256.hash(data: copy) == wanted else { throw CollectError.copyDiffers }

        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var target = folder.url.appending(path: name), number = 2
        while files.fileExists(atPath: target.path) {
            if let existing = try? Data(contentsOf: target), SHA256.hash(data: existing) == wanted { return }
            target = folder.url.appending(path: "\(stem)_\(number).\(ext)")
            number += 1
        }
        try files.moveItem(at: part, to: target)
    }

    static func isComplete(_ data: Data, name: String) -> Bool {
        if name.hasSuffix(".jpg") {
            return data.count > 4 && data.starts(with: [0xFF, 0xD8]) && data.suffix(2).elementsEqual([0xFF, 0xD9])
        }
        // mp4: a chain of blocks that must end exactly at the end of the file.
        let bytes = [UInt8](data)
        var position = 0, kinds: Set<String> = []
        func number(_ at: Int, _ count: Int) -> UInt64 { bytes[at..<at + count].reduce(0) { $0 << 8 | UInt64($1) } }
        while position < bytes.count {
            guard position + 8 <= bytes.count else { return false }
            var length = number(position, 4)
            if length == 1 {
                guard position + 16 <= bytes.count else { return false }
                length = number(position + 8, 8)
            } else if length == 0 { length = UInt64(bytes.count - position) }
            guard length >= 8, length <= UInt64(bytes.count - position) else { return false }
            kinds.insert(String(decoding: bytes[position + 4..<position + 8], as: UTF8.self))
            position += Int(length)
        }
        return kinds.isSuperset(of: ["moov", "mdat"])
    }
}
