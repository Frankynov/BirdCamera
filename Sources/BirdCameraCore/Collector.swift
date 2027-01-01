import Foundation

public enum CollectError: LocalizedError {
    case folderMissing, copyDiffers, noRoom
    public var errorDescription: String? {
        switch self {
        case .folderMissing: "The picture folder isn't available. If it's on a network drive, connect to it first. Otherwise, choose it again in Settings."
        case .copyDiffers: "A copy didn't match the original, so the picture stays on the camera."
        case .noRoom: "There's no room left here for more pictures. The others stay on the camera."
        }
    }
}

/// Copies originals from the camera one at a time, reads each copy back, and only then deletes the original.
/// What someone is waiting for goes first: the one on its way is put aside and goes on later from where it was.
public actor Collector {
    public struct Result: Equatable, Sendable {
        public var collected = 0, waiting = 0
        public init(collected: Int = 0, waiting: Int = 0) { self.collected = collected; self.waiting = waiting }
    }

    public struct Progress: Equatable, Sendable {
        public let file: RemoteFile
        public let received: Int64
        public let length: Int64?
        /// This one included.
        public let left: Int
        public var fraction: Double { length.map { $0 > 0 ? min(1, Double(received) / Double($0)) : 0 } ?? 0 }
    }

    private var firstSeen: [RemoteFile: Date] = [:]
    private var done: Set<RemoteFile> = []
    private var attempts: [RemoteFile: Int] = [:]
    /// Not asked for again: too large to be a picture or a clip, or it failed three times.
    private var refused: Set<RemoteFile> = []
    private var failures: [RemoteFile: Int] = [:]
    /// Came whole, but isn't a whole video: the length it had.
    private var cut: [RemoteFile: Int64] = [:]
    /// Where its transfer broke off the last time.
    private var broken: [RemoteFile: Int64] = [:]
    /// The camera lists its newest picture while it's still writing it.
    private let settleTime: TimeInterval

    /// Still to be looked at, in order.
    private var queue: [RemoteFile] = []
    private var settling = 0
    /// What was here when the queue was made: those only have to be checked and deleted on the camera.
    private var local: Set<String> = []
    private var deletes = false
    /// The names to bring into the picture folder; nil for everything. Others come only for someone who opens them,
    /// into the folder of the opened ones, and never count as collected.
    private var fetching: Set<String>?
    /// Begun and then left: the last ones can go on from where they were.
    private var paused: [RemoteFile] = []
    /// Deleted on the camera by the collecting.
    private var gone: Set<RemoteFile> = []
    /// What someone is waiting for, the last asked for first.
    private var wanted: [RemoteFile] = []
    private var incoming: [RemoteFile: Incoming] = [:]
    private var current: RemoteFile?
    private var transfer: Task<Void, any Error>?

    public init(settleTime: TimeInterval = 5) { self.settleTime = settleTime }

    // MARK: What to collect

    /// What the camera has now. While collecting is going on, this changes what comes next.
    public func offer(_ files: [RemoteFile], into folder: PictureFolder, deleteFromCamera: Bool, fetching: Set<String>? = nil, now: Date = .now) {
        let listed = Set(files), here = Set(folder.names())
        local = here
        deletes = deleteFromCamera
        self.fetching = fetching
        if let current, !isDesired(current) { transfer?.cancel() }
        firstSeen = firstSeen.filter { listed.contains($0.key) }
        done.formIntersection(listed)
        attempts = attempts.filter { listed.contains($0.key) }
        for (file, one) in incoming where !listed.contains(file) && file != current { one.abandon(); incoming[file] = nil }
        wanted.removeAll { !listed.contains($0) }

        // It writes one at a time, so only the newest of each kind can be unfinished.
        let newest = Set(MediaKind.allCases.compactMap { kind in files.filter { $0.kind == kind }.max { $0.name < $1.name } })
        settling = 0
        // Photos first: they're twenty times smaller. Then the newest first, as in the window.
        queue = files.sorted { ($0.kind == .photos ? 1 : 0, $0.name) > ($1.kind == .photos ? 1 : 0, $1.name) }.filter { file in
            if refused.contains(file) || file == current { return false }
            // Pictures stay on the camera and this one is here: a copy only gets its name once verified, so don't ask about it.
            if !deleteFromCamera, here.contains(file.name) { return false }
            if !here.contains(file.name), !isDesired(file) { return false }
            if newest.contains(file), PictureName.date(file.name).map({ now.timeIntervalSince($0) < 60 }) ?? true {
                if firstSeen[file] == nil { firstSeen[file] = now }
                if now.timeIntervalSince(firstSeen[file]!) < settleTime { settling += 1; return false }
            }
            return true
        }
    }

    private func isDesired(_ file: RemoteFile) -> Bool { fetching?.contains(file.name) ?? true || wanted.contains(file) }

    /// For someone who opens it now. Nil if it can't be written here.
    public func want(_ file: RemoteFile, in folder: PictureFolder) -> Incoming? {
        guard !refused.contains(file), folder.size(of: file.name) == nil, let one = try? arriving(file, in: folder) else { return nil }
        wanted.removeAll { $0 == file }
        wanted.insert(file, at: 0)
        // Each one that has begun keeps a file open, and there's a limit: only the latest go on from where they were.
        for old in wanted.dropFirst(8) where old != current { incoming.removeValue(forKey: old)?.abandon() }
        paused.removeAll { $0 == file }
        if file != current {
            if !queue.contains(file) { queue.append(file) }
            transfer?.cancel()
        }
        return one
    }

    /// Nobody watches it any more. It stops, unless it's to be collected anyway.
    public func leave(_ file: RemoteFile) {
        guard let fetching, !fetching.contains(file.name) else { return }
        wanted.removeAll { $0 == file }
        queue.removeAll { $0 == file }
        if file == current { transfer?.cancel() } else { pause(file) }
    }

    private func pause(_ file: RemoteFile) {
        guard incoming[file] != nil else { return }
        paused = [file] + paused.filter { $0 != file }
        while paused.count > 3 { incoming.removeValue(forKey: paused.removeLast())?.abandon() }
    }

    /// Before the others, in this order, but after what's on its way. `keeping`: for the picture folder, not only to look at.
    public func prefer(_ files: [RemoteFile], keeping: Bool = true) {
        if keeping { fetching?.formUnion(files.map(\.name)) }
        wanted = files + wanted.filter { !files.contains($0) }
        queue += files.filter { $0 != current && !queue.contains($0) && !refused.contains($0) }
    }

    /// It was deleted here: what has arrived goes, and it isn't fetched again.
    public func forget(_ files: [RemoteFile]) {
        for file in files {
            queue.removeAll { $0 == file }
            wanted.removeAll { $0 == file }
            incoming.removeValue(forKey: file)?.abandon()
            if file == current { transfer?.cancel() }
        }
    }

    /// Makes room here: deletes the copies of what the camera still has. Answers with the names that are gone.
    /// Never one it's busy with, or has deleted on the camera: that copy may be the only one.
    public func release(_ files: [RemoteFile], in folder: PictureFolder) -> [String] {
        files.filter { file in
            guard file != current, !gone.contains(file) else { return false }
            guard (try? FileManager.default.removeItem(at: folder.url.appending(path: file.name))) != nil else { return false }
            queue.removeAll { $0 == file }
            wanted.removeAll { $0 == file }
            done.remove(file)
            local.remove(file.name)
            return true
        }.map(\.name)
    }

    private func arriving(_ file: RemoteFile, in folder: PictureFolder) throws -> Incoming {
        if let one = incoming[file] { return one }
        let one = try Incoming(file, in: folder)
        incoming[file] = one
        return one
    }

    private var toFetch: Int { queue.count { !local.contains($0.name) } }

    private func next() -> RemoteFile? {
        let file = wanted.first(where: queue.contains) ?? queue.first
        queue.removeAll { $0 == file }
        return file
    }

    // MARK: Collecting

    public func collect(_ files: [RemoteFile], from camera: CameraClient, into folder: PictureFolder, deleteFromCamera: Bool,
                        fetching: Set<String>? = nil, opened: PictureFolder? = nil, now: Date = .now,
                        onProgress: @escaping @Sendable (Progress) async -> Void = { _ in },
                        onCollected: @Sendable (RemoteFile) async -> Void = { _ in }, onOpened: @Sendable (RemoteFile) async -> Void = { _ in }, onDeleted: @Sendable (RemoteFile) async -> Void = { _ in }) async throws -> Result {
        guard !files.isEmpty || !queue.isEmpty else { return Result() }
        guard folder.isAvailable else { throw CollectError.folderMissing }
        offer(files, into: folder, deleteFromCamera: deleteFromCamera, fetching: fetching, now: now)

        var result = Result()
        var trouble: CollectError?
        defer { current = nil }
        while let file = next() {
            try Task.checkCancellation()
            current = file
            let here = folder.size(of: file.name)
            // Taken away since, in the Finder for instance: the camera has the only one left, so it's as new.
            if here == nil { done.remove(file) }
            // Collected earlier, when pictures stayed on the camera: no need to fetch it again before deleting it there.
            if !done.contains(file), let here, let there = try? await camera.size(of: file), here == there { done.insert(file) }
            let isGuest = here == nil && !(self.fetching?.contains(file.name) ?? true)
            // Opened before: there's nothing to fetch, even if it's to be kept now.
            if here == nil, opened?.size(of: file.name) != nil {
                wanted.removeAll { $0 == file }
                if !isGuest { await onOpened(file) }
                continue
            }
            var place = folder
            if !done.contains(file) {
                do {
                    place = try incoming[file]?.folder ?? arriving(file, in: isGuest ? opened ?? folder : folder).folder
                    guard try await fetch(file, from: camera, into: place, onProgress: onProgress) else { result.waiting += 1; continue }
                } catch CameraError.badAnswer(404) {  // gone since the list was made: another device has just collected it
                    incoming.removeValue(forKey: file)?.abandon()
                    continue
                } catch CameraError.badAnswer(416) {  // shorter than what had arrived: start again next time
                    incoming.removeValue(forKey: file)?.abandon()
                    result.waiting += 1
                    failed(file)
                    continue
                } catch CameraError.tooLarge {
                    refused.insert(file)
                    incoming.removeValue(forKey: file)?.abandon()
                    continue
                } catch let error where error is CameraError || (error as? CollectError) == .copyDiffers {  // the others still can
                    incoming.removeValue(forKey: file)?.abandon()
                    if failed(file) { trouble = error as? CollectError } else { result.waiting += 1 }
                    continue
                } catch is CancellationError where !Task.isCancelled {  // something more urgent, or deleted meanwhile
                    guard isDesired(file) else { pause(file); continue }
                    if incoming[file] != nil, !queue.contains(file) { queue.insert(file, at: 0) }
                    continue
                }
                // Only to look at: whoever opened it decides what becomes of it.
                if place.url != folder.url { wanted.removeAll { $0 == file }; await onOpened(file); continue }
                done.insert(file)
                result.collected += 1
                await onCollected(file)
            }
            wanted.removeAll { $0 == file }
            // The server can report an error although the file is gone: the next list tells. Three tries at most.
            if deletes, attempts[file, default: 0] < 3 {
                attempts[file, default: 0] += 1
                do { try await camera.delete(file); gone.insert(file); await onDeleted(file) } catch is CameraError {}
            }
        }
        if let trouble { throw trouble }
        result.waiting += settling
        return result
    }

    /// True once it's given up, until the app starts again.
    @discardableResult private func failed(_ file: RemoteFile) -> Bool {
        failures[file, default: 0] += 1
        guard failures[file]! >= 3 else { return false }
        refused.insert(file)
        wanted.removeAll { $0 == file }
        return true
    }

    /// False if the camera hadn't finished writing it.
    private func fetch(_ file: RemoteFile, from camera: CameraClient, into folder: PictureFolder, onProgress: @escaping @Sendable (Progress) async -> Void) async throws -> Bool {
        let one = try arriving(file, in: folder)
        // Asked for while this one was being looked at.
        if let first = wanted.first, first != file, queue.contains(first) { throw CancellationError() }
        // A task of its own, which `want` can stop without stopping the collecting.
        let task = Task.detached { [weak self] in
            var told = ContinuousClock.now - .seconds(1)
            guard one.length.map({ one.received < $0 }) ?? true else { return }  // stopped just as the last piece came
            for try await part in camera.original(file, from: one.received, tag: one.tag) {
                switch part {
                case .start(let offset, let length, let tag): try one.begin(at: offset, length: length, tag: tag)
                case .bytes(let data): try one.append(data)
                }
                if ContinuousClock.now - told > .milliseconds(100) {
                    told = .now
                    await onProgress(Progress(file: file, received: one.received, length: one.length, left: (self?.toFetch ?? 0) + 1))
                }
            }
            try Task.checkCancellation()
        }
        transfer = task
        defer { transfer = nil }
        do { try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } } catch {
            // A stream that is cancelled ends quietly, and a request with its own error.
            if task.isCancelled { throw CancellationError() }
            // No room, or the disk went away for a moment: this one can't be written to any more.
            if !(error is URLError), !(error is CameraError) { incoming.removeValue(forKey: file)?.abandon() }
            // At the same place as before, although the camera answers: it can't read the rest of it. The others still can come.
            if error is URLError, broken.updateValue(one.received, forKey: file) == one.received, (try? await camera.size(of: file)) != nil {
                throw CameraError.badAnswer(200)
            }
            throw error
        }
        defer { if incoming[file] === one { incoming[file] = nil } }
        do {
            if try await Task.detached(operation: { try one.finish(in: folder) }).value { return true }
            // The same length as before: a battery that died while the camera was writing leaves such a file, which will never be whole.
            if cut.updateValue(one.received, forKey: file) == one.received { failed(file) }
            return false
        } catch {
            if one.state == .abandoned, !(error is CollectError) { throw CancellationError() }  // deleted here at the last moment
            one.abandon()  // whoever watches it asks again
            throw error
        }
    }

    // MARK: Emptying the card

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
            } catch is CameraError {
                // It can report an error although the file is gone.
                guard case CameraError.badAnswer(404)? = await error(of: { _ = try await camera.size(of: file) }) else { kept += 1; continue }
            }
            await onDeleted(file)
        }
        return kept
    }

    private static func error(of action: () async throws -> Void) async -> (any Error)? { do { try await action(); return nil } catch { return error } }
}
