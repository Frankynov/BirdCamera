import BirdCameraCore
import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
extension Image { init(platform image: NSImage) { self.init(nsImage: image) } }
#else
import UIKit
typealias PlatformImage = UIImage
extension Image { init(platform image: UIImage) { self.init(uiImage: image) } }
#endif

/// Asks the camera as little as possible: two tiny requests every 15 to 30 seconds while the window is visible,
/// every 2 minutes while it's hidden (on the iPhone: not at all), and nothing once the app is closed.
/// The originals come one at a time, on their own: neither a check nor a hidden window interrupts them.
@MainActor @Observable final class AppModel {
    enum Link { case connecting, online, offline }

    /// Why the camera can't be found, as far as this device can tell.
    enum Absence { case silent, notAllowed, noNetwork }

    private(set) var link = Link.connecting
    private(set) var absence = Absence.silent
    /// What's on the camera is known. Until then, an empty list says nothing about it.
    private(set) var hasListed = false
    private(set) var session: CaptureSession?
    /// Everything here, and everything that's still only on the camera.
    private(set) var days: [PictureDay] = []
    let transfers = Transfers()
    private(set) var lastCollected: Date?
    private(set) var problem: String? {
        didSet { if let problem, problem != oldValue { AccessibilityNotification.Announcement(problem).post() } }
    }
    private(set) var changingCapture = false
    private(set) var liveImage: PlatformImage?
    private(set) var isLive = false
    /// After three minutes: the last picture stays, with a button to go on.
    private(set) var livePaused = false
    /// False until the folder has been read once.
    private(set) var hasLoaded = false
    /// What the camera is set to; nil until it has been asked.
    private(set) var settings: CameraSettings?
    private(set) var savedToPhotos = Set(Settings.savedToPhotos)
    /// Asked for before they were here: added to Photos as they arrive.
    private(set) var savingLater: Set<String> = []
    private(set) var mode = Settings.mode
    /// Every picture on the camera's card, as of the last check.
    private(set) var onCamera: [RemoteFile] = []
    /// What they take up; nil until it has been measured.
    private(set) var cardBytes: Int64?
    /// In GB, as printed on the card; 0 until someone says.
    var cardSize = Settings.cardSize {
        didSet {
            Settings.cardSize = cardSize
            if let card { CardNotice.update(card) }
        }
    }
    /// At the first connection.
    var asksCardSize = false
    /// How many are still to be deleted from the camera, while that's going on.
    private(set) var emptying: Int?
    var selection: Set<URL> = []
    /// The picture in the viewer.
    var preview: URL? {
        didSet { if let oldValue, oldValue != preview { left(oldValue) } }
    }
    /// To be dropped as soon as the viewer has left it. Before, it would only be fetched again.
    @ObservationIgnored var discardsOnLeaving: URL?
    @ObservationIgnored private var adopting: Set<String> = []
    /// What the pictures take on this device; nil until it has been looked at.
    private(set) var storage: Storage?
    /// While the copies here are being deleted.
    private(set) var isFreeing = false
    /// Some of them are only on the camera, so deleting them can't be undone.
    var confirmsDeletion: Set<URL> = []
    var showsSettings = false
    var findsCamera = false
    /// The first start. Nothing is asked of the network before it has been explained.
    private(set) var isWelcoming = false
    #if os(macOS)
    /// Again, from the Help menu.
    var showsWelcome = false
    #endif
    @ObservationIgnored private var hasBegun = false

    #if os(macOS)
    @ObservationIgnored weak var undoManager: UndoManager?
    /// While they're shown as a list: in its own order, which the viewer follows.
    var listed: [BirdPicture]?
    var inOrder: [BirdPicture] { listed ?? pictures }
    #endif
    @ObservationIgnored private(set) var camera: CameraClient?
    @ObservationIgnored private var collector = Collector()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var liveLoop: Task<Void, Never>?
    @ObservationIgnored private var isVisible = true
    @ObservationIgnored private var filesWaiting = false
    /// Counts the button presses, so that a check begun before one can't bring back the old state.
    @ObservationIgnored private var changes = 0
    /// Checks in a row without an answer. One alone can be a busy camera, or the Wi-Fi waking up.
    @ObservationIgnored private var misses = 0
    /// No answer while a picture was coming in: asked again soon.
    @ObservationIgnored private var isUnsure = false
    /// It answers, but its list of pictures doesn't come.
    @ObservationIgnored private var failedLists = 0
    @ObservationIgnored private var lastAnswer = Date.distantPast
    @ObservationIgnored private var checksDone = 0
    @ObservationIgnored private var settingsLoaded = Date.distantPast
    /// It didn't give their size: they count as the average.
    @ObservationIgnored private var unmeasurable: Set<RemoteFile> = []
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var sizes: [RemoteFile: Int64] = [:]
    /// The files `cardBytes` was worked out for, once each size is known.
    @ObservationIgnored private var measured: [RemoteFile]?
    @ObservationIgnored private var deleting: Task<Void, Never>?
    @ObservationIgnored private var deletions = 0
    /// Gone from the camera, until a list made since confirms it.
    @ObservationIgnored private var deletedThere: Set<String> = []
    @ObservationIgnored private var collecting: Task<Void, Never>?
    /// Something was added since the collecting last looked at everything.
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var wasInterrupted = false
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var isStale = false

    var isCapturing: Bool { session?.isCapturing ?? false }
    var pictures: [BirdPicture] { days.flatMap(\.pictures) }
    /// "14 photos, 73 videos"
    var countText: String {
        let all = pictures, videos = all.count(where: \.isVideo)
        return [(all.count - videos, "photo"), (videos, "video")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: ", ")
    }
    var folder: PictureFolder { PictureFolder(URL(filePath: Settings.folder, directoryHint: .isDirectory)) }
    /// What was opened and neither kept nor discarded. The system may empty it when it needs room.
    let openedFolder = PictureFolder(URL.cachesDirectory.appending(path: "Opened", directoryHint: .isDirectory))

    var status: String {
        switch link {
        case .connecting: return "Looking for the camera…"
        case .offline:
            switch absence {
            case .silent: return "Camera not found"
            case .notAllowed: return "No access to your network"
            case .noNetwork: return "Not connected to Wi-Fi"
            }
        case .online:
            switch session?.capture {
            case .photo: return "Taking photos when something moves"
            case .video: return "Recording videos when something moves"
            case .timelapse: return "Taking photos at regular intervals"
            case nil: return isCapturing ? "Capturing" : "Capture is stopped"
            }
        }
    }

    /// Fits under the iPhone's title.
    var shortStatus: String {
        switch session?.capture {
        case _ where link == .connecting: "Connecting…"
        case _ where link != .online: status
        case .photo: "Taking photos"
        case .video: "Recording videos"
        case .timelapse: "Timelapse running"
        case nil: isCapturing ? "Capturing" : "Stopped"
        }
    }

    private func begin() {
        #if os(macOS)
        Settings.openFolder()
        #endif
        if Settings.folder == Settings.defaultFolder {
            try? FileManager.default.createDirectory(atPath: Settings.folder, withIntermediateDirectories: true)
        }
        openedFolder.removeParts()
        #if os(macOS)
        let folder = folder
        Task.detached { folder.cleanUp() }  // a network drive can take its time
        #else
        folder.cleanUp()  // takes everything, so before any download
        // Up to 0.11.1, what was deleted only here was hidden, even while the camera still had it.
        let hidden = Settings.removedHere.subtracting(Settings.unwantedThere)
        if !hidden.isEmpty { Settings.freed.formUnion(hidden); Settings.removedHere.subtract(hidden) }
        #endif
        tidyOpened()
        reload()
        reconnect()
    }

    /// At launch.
    func launch() {
        isVisible = true  // iOS can start the app in the background first
        if Settings.isNew  { isWelcoming = true } else { start() }
    }

    func endWelcome() {
        Settings.welcomed = true
        isWelcoming = false
        start()
    }

    private func start() {
        guard !hasBegun else { return }
        hasBegun = true
        begin()
    }

    /// After a start or a change of settings.
    func reconnect() {
        stopLive()
        stopCollecting()
        collecting = nil
        camera = try? CameraClient(address: Settings.address)
        collector = Collector()
        savingLater = []
        session = nil
        settings = nil
        restored = false
        onCamera = []
        hasListed = false
        misses = 0
        failedLists = 0
        unmeasurable = []
        cardBytes = nil
        sizes = [:]
        measured = nil
        reload()
        link = .connecting
        problem = camera == nil ? CameraError.badAddress.localizedDescription : nil
        checkNow()
    }

    func connect(to address: String) {
        Settings.address = address
        reconnect()
    }

    func checkNow(after delay: Double = 0) {
        let previous = loop
        previous?.cancel()
        loop = Task {
            await previous?.value  // one conversation with the camera at a time
            if delay > 0 { try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(1)) }
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(pause), tolerance: .seconds(2))
            }
        }
    }

    /// Someone pulled the list down: until the camera has answered, or not.
    func refresh() async {
        let before = checksDone
        checkNow()
        for _ in 0..<50 where checksDone == before { do { try await Task.sleep(for: .milliseconds(200)) } catch { return } }
    }

    /// In front again. The reason it wasn't found may just have gone: a permission given, or the Wi-Fi turned on.
    func becameActive() {
        if isVisible { if hasBegun, link != .online { checkNow() } } else { setVisible(true) }
    }

    /// The iPhone app stops all contact in the background.
    func suspend() {
        stopLive()
        loop?.cancel()
        stopCollecting()
        isVisible = false
    }

    private var pause: Double {
        if misses == 1 { return 2 }
        if filesWaiting || failedLists > 0 || isUnsure { return 6 }
        if !isVisible { return 120 }
        if link == .offline { return 8 }  // someone is waiting for it
        return isCapturing ? 15 : 30
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        guard visible else { return stopLive() }
        // What it said a while ago may no longer be true: say so until it answers.
        if link == .online, lastAnswer.timeIntervalSinceNow < -45 { link = .connecting }
        reload()
        checkNow()
    }

    private func check() async {
        guard let camera else { return }
        defer { if !Task.isCancelled { checksDone += 1 } }
        let changesBefore = changes
        var now: CaptureSession
        do { now = try await camera.captureSession() } catch {
            // A busy camera can be slow to answer: as long as a picture is coming in, it's there.
            guard !Task.isCancelled else { return }
            if transfers.isMoving { isUnsure = true } else { await missed(camera) }
            return
        }
        guard !Task.isCancelled, camera === self.camera else { return }
        // It answers, so it's there, whatever becomes of the rest.
        misses = 0
        isUnsure = false
        lastAnswer = .now
        if now.hasJustBooted, session?.hasJustBooted == false { restored = false }
        if changes == changesBefore { session = now }
        link = .online
        // The camera forgets its settings, and that it was capturing, when its battery is changed.
        if now.hasJustBooted, changes == changesBefore {
            do {
                if !restored {
                    if let wanted = Settings.camera {
                        let current = try await camera.settings()
                        settings = current == wanted ? current : try await camera.apply(wanted)
                    } else { settings = nil }  // asked again when they're looked at
                    restored = true
                }
                if Settings.resume, changes == changesBefore, let mode = CaptureMode(stored: Settings.wanted) {
                    now = try await camera.start(mode)
                    if changes == changesBefore { session = now }
                }
            } catch {}  // the next check tries again
        }
        // Started from another device: the Start button and the settings show that kind too.
        if changes == changesBefore, let running = now.capture, running != mode { mode = running; Settings.mode = running }
        let listed: [RemoteFile]
        do { listed = try await files(of: camera) } catch {
            guard !Task.isCancelled, camera === self.camera else { return }
            failedLists += 1
            if failedLists > 1, !transfers.isMoving { problem = Self.noList }
            return
        }
        guard !Task.isCancelled, camera === self.camera else { return }
        failedLists = 0
        if problem == Self.noList { problem = nil }
        let names = Set(listed.map(\.name)), gone = deletedThere.subtracting(names)
        if !Settings.unwantedThere.isSubset(of: names) { Settings.unwantedThere.formIntersection(names) }
        if !Settings.asked.isSubset(of: names) { Settings.asked.formIntersection(names) }
        if !Settings.freed.isSubset(of: names) { Settings.freed.formIntersection(names) }
        if !gone.isEmpty { Settings.removedHere.subtract(gone); deletedThere.subtract(gone) }
        if onCamera != listed { onCamera = listed; await reload().value }
        guard !Task.isCancelled else { return }
        hasListed = true
        // Capture may have been started or stopped from another device: that's what to go back to after a battery change.
        if !now.hasJustBooted, changes == changesBefore { Settings.wanted = now.capture?.rawValue ?? "" }
        collect()
        prepareThumbnails()
        if cardSize > 0 { await measureCard() } else { askCardSize() }
    }

    private static let noList = "The camera answers, but its list of pictures doesn't come. Trying again."

    /// No answer. Only the second time in a row means that the camera isn't there.
    private func missed(_ camera: CameraClient) async {
        misses += 1
        isUnsure = false
        restored = false
        if misses == 1, link != .offline { link = .connecting; return }
        let reason = await Self.reason(for: camera)
        guard !Task.isCancelled, camera === self.camera else { return }
        absence = reason
        link = .offline
        session = nil
        settings = nil
        filesWaiting = false
        failedLists = 0
        if problem == Self.noList { problem = nil }
        stopLive()
    }

    private static func reason(for camera: CameraClient) async -> Absence {
        await Task.detached {
            let hosts = NetworkScan.localHosts()
            if hosts.isEmpty { return .noNetwork }
            guard let host = camera.base.host() else { return .silent }
            return await NetworkScan(hosts: [], port: UInt16(clamping: camera.base.port ?? 80)).isRefused(host) ? .notAllowed : .silent
        }.value
    }

    /// Its list fails when a file is deleted while it's being made.
    private func files(of camera: CameraClient) async throws -> [RemoteFile] {
        do { return try await camera.files() } catch is CameraError { return try await camera.files() }
    }

    // MARK: Collecting

    private var toCollect: [RemoteFile] { let removed = Settings.removedHere; return onCamera.filter { !removed.contains($0.name) } }

    /// The names that come by themselves, or that someone asked to keep.
    private var coming: Set<String> {
        Settings.downloadsAll ? Set(toCollect.map(\.name)).subtracting(Settings.freed).union(Settings.asked) : Settings.asked
    }

    private static let interrupted = "Collecting was interrupted. It will try again by itself."
    /// In front of a picture, which already says whether it's coming.
    var problemInViewer: String? { problem == Self.interrupted ? nil : problem }

    /// One after the other, until everything is here. What's new meanwhile joins the queue.
    func collect() {
        guard let camera else { return }
        let collector = collector, folder = folder
        hasMore = true
        guard collecting == nil else {
            let files = toCollect, deletes = Settings.deleteFromCamera, coming = coming
            Task { await collector.offer(files, into: folder, deleteFromCamera: deletes, fetching: coming) }
            return
        }
        filesWaiting = false
        collecting = Task {
            do {
                var waiting = 0
                while hasMore {
                    hasMore = false
                    waiting = try await collector.collect(toCollect, from: camera, into: folder, deleteFromCamera: Settings.deleteFromCamera,
                                                                  fetching: coming, opened: openedFolder) {
                        await self.arriving($0, from: camera)
                    } onCollected: { await self.collected($0) } onOpened: { await self.opened($0) } onDeleted: { await self.deletedOne($0) }.waiting
                }
                guard camera === self.camera else { return }
                filesWaiting = waiting > 0
                if !changingCapture { problem = nil }
                wasInterrupted = false
                if waiting == 0, !hasMore, !savingLater.isEmpty {  // everything has been tried
                    problem = savingLater.count == 1 ? "The camera couldn't send 1 item, so it isn't in Photos." : "The camera couldn't send \(savingLater.count) items, so they aren't in Photos."
                    savingLater = []
                }
                // The camera wasn't there, or didn't answer, when they were deleted.
                if emptying == nil { let unwanted = Settings.unwantedThere; deleteFromCamera(onCamera.filter { unwanted.contains($0.name) }) }
            } catch {
                guard camera === self.camera else { return }
                if !Task.isCancelled {
                    filesWaiting = !(error is CollectError)
                    wasInterrupted = filesWaiting
                    problem = error is CollectError ? error.localizedDescription : Self.interrupted
                    hasMore = false
                }
            }
            transfers.end()
            collecting = nil
            if hasMore { collect() }  // asked for while it was stopping
            else if filesWaiting, !Task.isCancelled { checkNow(after: pause) }
        }
    }

    /// Goes on later from where it was.
    private func stopCollecting() {
        hasMore = false
        collecting?.cancel()
        preparing?.cancel()
        transfers.end()
    }

    private func arriving(_ progress: Collector.Progress, from camera: CameraClient) {
        guard camera === self.camera, collecting?.isCancelled == false else { return }
        transfers.update(progress)
        if wasInterrupted { wasInterrupted = false; problem = nil }
    }

    private func collected(_ file: RemoteFile) {
        // Deleted at the very moment it arrived.
        if Settings.removedHere.contains(file.name) { try? FileManager.default.removeItem(at: folder.url.appending(path: file.name)); return }
        lastCollected = .now
        Settings.asked.remove(file.name)
        transfers.finishedOne()
        reload()
        saveNow(file, in: folder)
    }

    private func saveNow(_ file: RemoteFile, in folder: PictureFolder) {
        guard savingLater.remove(file.name) != nil, let date = PictureName.date(file.name) else { return }
        addToPhotos([BirdPicture(url: self.folder.url.appending(path: file.name), date: date, isHere: folder.url == self.folder.url, opened: folder.url.appending(path: file.name))],
                    passing: folder.url != self.folder.url && !coming.contains(file.name))
    }

    // MARK: Opened, then kept or discarded

    /// Someone opens it: it comes first, and can be watched meanwhile. Nil while the camera can't be reached.
    func open(_ picture: BirdPicture) async -> Incoming? {
        guard link == .online, picture.file == nil else { return nil }
        makeOpenedFolder()
        guard let one = await collector.want(picture.remote, in: coming.contains(picture.name) ? folder : openedFolder) else { return nil }
        // Closed or passed meanwhile.
        guard preview == picture.url else { left(picture.url); return nil }
        collect()
        return one
    }

    /// The viewer went on to another one, or was closed: what only came to be watched stops, and can go on from there later.
    private func left(_ url: URL) {
        if discardsOnLeaving == url { discardsOnLeaving = nil; discard([url]); return }
        tidyOpened()
        guard let picture = pictures.first(where: { $0.url == url }), picture.file == nil, !savingLater.contains(picture.name) else { return }
        let collector = collector
        Task { if preview != url { await collector.leave(picture.remote) } }
    }

    /// It has come whole, and waits for a decision. Unless it was made already.
    private func opened(_ file: RemoteFile) {
        if Settings.removedHere.contains(file.name) { try? FileManager.default.removeItem(at: openedFolder.url.appending(path: file.name)); return }
        transfers.finishedOne()
        reload()
        if savingLater.contains(file.name) { saveNow(file, in: openedFolder) }
        if coming.contains(file.name) { adopt([file.name]) }
    }

    /// From the opened ones to the picture folder. The opened copy goes once nobody is watching it.
    private func adopt(_ names: Set<String>) {
        let names = names.subtracting(adopting)
        guard !names.isEmpty else { return }
        adopting.formUnion(names)
        let folder = folder, from = openedFolder
        Settings.asked.formUnion(names)  // should this be interrupted, they're fetched instead
        reload()
        Task {
            let error = await Task.detached { () -> (any Error)? in
                do { for name in names where from.size(of: name) != nil { try folder.adopt(from.url.appending(path: name)) }; return nil } catch { return error }
            }.value
            if let error { problem = (error as? CollectError)?.errorDescription ?? "Couldn't keep it: \(error.localizedDescription)" }
            Settings.asked.subtract(names)
            adopting.subtract(names)
            if error == nil { lastCollected = .now }
            await reload().value
            tidyOpened()
            // Now that it's here, it may be deleted from the camera, if that's what was chosen.
            if link == .online, Settings.deleteFromCamera { collect() }
        }
    }

    /// Brings them into the picture folder: before the others, and at once for what has been opened.
    func download(_ urls: Set<URL>) {
        let chosen = pictures.filter { !$0.isHere && urls.contains($0.url) }, files = chosen.filter { $0.file == nil }.map(\.remote), collector = collector
        Settings.freed.subtract(chosen.map(\.name))
        adopt(Set(chosen.filter(\.isOpened).map(\.name)))
        guard !files.isEmpty else { return }
        Settings.asked.formUnion(files.map(\.name))
        reload()
        hasMore = true  // what's going on mustn't end before it has seen them
        Task { await collector.prefer(files); collect() }
    }

    /// Drops what was opened, or what has come of it. It stays on the camera.
    func discard(_ urls: Set<URL>) {
        let chosen = pictures.filter { !$0.isHere && urls.contains($0.url) }, collector = collector
        for picture in chosen { if let file = picture.file { remove(file, isLast: !isOnCamera(picture)) } }
        Thumbnails.forget(chosen.map(\.name))
        reload()
        Task { await collector.forget(chosen.map(\.remote)) }
    }

    private func remove(_ file: URL, isLast: Bool) {
        #if os(macOS)
        if isLast { try? FileManager.default.trashItem(at: file, resultingItemURL: nil); return }
        #endif
        try? FileManager.default.removeItem(at: file)
    }

    /// It can be opened again after it was discarded.
    func isOnCamera(_ picture: BirdPicture) -> Bool { onCamera.contains { $0.name == picture.name } }

    private func makeOpenedFolder() { try? FileManager.default.createDirectory(at: openedFolder.url, withIntermediateDirectories: true) }

    /// Those that have been kept since.
    private func tidyOpened() {
        let folder = folder, opened = openedFolder, watched = preview?.lastPathComponent
        Task.detached {
            for name in opened.sizes().keys where name != watched && PictureName.isFromCamera(name) && folder.size(of: name) != nil {
                try? FileManager.default.removeItem(at: opened.url.appending(path: name))
            }
        }
    }

    /// Downloading everything was turned on or off.
    func changedDownloads() {
        if Settings.downloadsAll {
            Settings.freed = []
            adopt(Set(pictures.filter { $0.isOpened && isOnCamera($0) }.map(\.name)))
        }
        reload()
        if link == .online { collect() }
    }

    /// Not kept here, and still on the camera.
    func onlyOnCamera(_ urls: Set<URL>) -> [BirdPicture] {
        let there = Set(onCamera.map(\.name))
        return pictures.filter { !$0.isHere && urls.contains($0.url) && ($0.file == nil || there.contains($0.name)) }
    }

    // MARK: Room on this device

    struct Storage: Equatable {
        var kept = 0, keptBytes: Int64 = 0
        /// Opened and not kept, with the small pictures.
        var cacheBytes: Int64 = 0
    }

    func measureStorage() async {
        let folder = folder, opened = openedFolder
        let small = Thumbnails.folder
        let now = await Task.detached {
            let here = folder.sizes().filter { PictureName.date($0.key) != nil }
            let looked = opened.sizes().filter { here[$0.key] == nil }
            return Storage(kept: here.count, keptBytes: here.values.reduce(0, +), cacheBytes: looked.values.reduce(0, +) + PictureFolder(small).sizes().values.reduce(0, +))
        }.value
        if now != storage { storage = now }
    }

    /// The opened ones and the small pictures, which come back when they're looked at.
    func clearCache() {
        let names = pictures.filter(\.isOpened)
        for picture in names { if let file = picture.file { try? FileManager.default.removeItem(at: file) } }
        Thumbnails.clear()
        Task { await reload().value; await measureStorage() }
    }

    #if os(iOS)
    /// Deletes the copies on this device, and nothing on the camera. Those it still has go back to being only there, and
    /// aren't fetched again by themselves. The others go only if `all`: nothing can bring them back.
    func freeStorage(all: Bool, only names: Set<String>? = nil) {
        guard !isFreeing, emptying == nil else { return }
        isFreeing = true
        let folder = folder, collector = collector
        Task {
            defer { isFreeing = false }
            let here = pictures.filter { $0.isHere && names?.contains($0.name) ?? true }.map(\.name)
            var there: [RemoteFile] = []
            if link == .online || !all {
                // Asked now: another device may have emptied the camera a moment ago.
                guard let camera, let listed = try? await files(of: camera) else { problem = "The camera didn't answer, so nothing was deleted."; return }
                there = listed
            }
            let wanted = Set(here), copies = there.filter { wanted.contains($0.name) }
            // Without the camera, the next list tells which ones it has.
            Settings.freed.formUnion(link == .online ? copies.map(\.name) : here)
            Settings.asked.subtract(here)
            let gone = Set(await collector.release(copies, in: folder))
            Settings.freed.subtract(copies.map(\.name).filter { !gone.contains($0) })
            if all {
                let still = Set(copies.map(\.name)), rest = here.filter { !still.contains($0) }
                for name in rest { try? FileManager.default.removeItem(at: folder.url.appending(path: name)) }
                Thumbnails.forget(rest)
            }
            await reload().value
            await measureStorage()
        }
    }
    #endif

    /// The small pictures nobody has scrolled to yet, so that they're there when someone does.
    private func prepareThumbnails() {
        guard let camera, isVisible, preparing == nil else { return }
        let wanted = Array(pictures.filter { $0.file == nil }.prefix(300))
        guard !wanted.isEmpty else { return }
        preparing = Task {
            await Thumbnails.prepare(wanted, from: camera)
            preparing = nil
        }
    }

    // MARK: The pictures

    /// One reading at a time, and once more if something changed meanwhile: a slow one (on a NAS) can't bring back an old list.
    @discardableResult func reload() -> Task<Void, Never> {
        isStale = true
        if let reading { return reading }
        let task = Task {
            while isStale {
                isStale = false
                let folder = folder, others = toCollect, sizes = sizes, opened = openedFolder, coming = coming
                let found = await Task.detached { folder.days(with: others, opened: opened, coming: coming, sizes: sizes) }.value
                if found != days { days = found }
                let urls = Set(pictures.map(\.url))
                if !selection.isSubset(of: urls) { selection.formIntersection(urls) }
            }
            hasLoaded = true
            reading = nil
        }
        reading = task
        return task
    }

    func start(_ mode: CaptureMode) {
        choose(mode, restarting: false)
        Settings.wanted = mode.rawValue
        let running = isCapturing
        change(to: mode) {
            // Going from one mode to another without stopping would leave a video recording running on the camera.
            if running { _ = try await $0.stop() }
            return try await $0.start(mode)
        }
    }

    /// The kind of capture the Start button begins. While capturing, the camera changes over at once.
    func choose(_ mode: CaptureMode, restarting: Bool = true) {
        self.mode = mode
        Settings.mode = mode
        if restarting, isCapturing, session?.capture != mode { start(mode) }
    }
    func stop() { Settings.wanted = ""; change(to: nil) { try await $0.stop() } }

    private func change(to wanted: CaptureMode?, _ action: @escaping (CameraClient) async throws -> CaptureSession) {
        guard let camera, !changingCapture else { return }
        changingCapture = true
        changes += 1
        Task {
            defer { changingCapture = false }
            var answer = try? await action(camera)
            // It may have done it all the same, and only answered too late.
            if answer == nil { answer = try? await camera.captureSession() }
            guard camera === self.camera else { return }
            changes += 1  // a check begun meanwhile may have seen the state before
            if let answer {
                session = answer
                misses = 0
                lastAnswer = .now
                link = .online
                problem = nil
                if answer.capture != wanted {
                    problem = "The camera hasn't changed yet. If it doesn't, try again."
                    checkNow(after: 5)
                }
            } else {
                problem = "The camera didn't answer, so it may not have changed."
                checkNow()
            }
        }
    }

    // MARK: The camera's card

    /// On the camera, and either copied here or deleted here: nothing is lost by deleting them there.
    var safeToDeleteFromCamera: [RemoteFile] {
        let here = Set(pictures.filter(\.isHere).map(\.name)).union(Settings.removedHere)
        return onCamera.filter { here.contains($0.name) }
    }

    /// Nil until the card's size is known and what's on it has been measured.
    var card: CardSpace? { cardBytes.flatMap { CardSpace(gigabytes: cardSize, used: $0 + Settings.extraBytes) } }

    /// The copies here are as long as the originals, so only the others have to be asked about: eight at a time at most.
    /// Until the next times, the rest count as the average.
    func measureCard() async {
        guard let camera, hasListed, measured != onCamera else { return }
        let files = onCamera, folder = folder
        let here = await Task.detached { folder.sizes() }.value
        for file in files { if let size = here[file.name] { sizes[file] = size } }
        // The newest one may still be growing.
        let unknown = files.filter { sizes[$0] == nil && !unmeasurable.contains($0) }, settled = unknown.filter { PictureName.date($0.name).map { $0.timeIntervalSinceNow < -60 } ?? true }
        // Some of each kind, or twenty photos could hide a card full of videos.
        let some = MediaKind.allCases.flatMap { kind in settled.filter { $0.kind == kind }.suffix(4) }
        for file in some + settled.filter({ !some.contains($0) }).suffix(8 - some.count) {
            do { sizes[file] = try await camera.size(of: file) }
            catch is CameraError { unmeasurable.insert(file) }  // gone, or damaged: the others still count
            catch { return }
            guard !Task.isCancelled, camera === self.camera else { return }
        }
        guard !Task.isCancelled, camera === self.camera else { return }
        cardBytes = CardSpace.used(by: files, sizes: sizes)
        measured = unknown.count <= min(8, settled.count) ? files : nil
        if let card { CardNotice.update(card) }
    }

    /// Once, and never over something else.
    private func askCardSize() {
        guard !Settings.askedCardSize else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Settings.askedCardSize, cardSize == 0, link == .online, hasListed, !isWelcoming, !findsCamera, !showsSettings, preview == nil else { return }
            Settings.askedCardSize = true
            asksCardSize = true
        }
    }

    #if os(iOS)
    /// For the notification: the list of what's on the card, and at most a few sizes.
    func checkCardInBackground() async {
        guard Settings.notifiesCard, cardSize > 0 else { return }
        if camera == nil { camera = try? CameraClient(address: Settings.address) }
        guard let camera, let listed = try? await camera.files() else { return }
        onCamera = listed
        await measureCard()
    }
    #endif

    func deleteFromCamera(_ files: [RemoteFile]) {
        guard let camera, !files.isEmpty else { return }
        let folder = folder, unwanted = Settings.removedHere, earlier = deleting
        emptying = (emptying ?? 0) + files.count
        deletions += 1
        deleting = Task {
            await earlier?.value
            defer {
                deletions -= 1
                if deletions == 0 { emptying = nil }
            }
            do {
                let kept = try await Collector.delete(files, from: camera, copiesIn: folder, unwanted: unwanted) { await self.deletedOne($0) }
                if let left = try? await camera.files(), camera === self.camera, left != onCamera { onCamera = left; reload() }
                if cardSize > 0 { await measureCard() }
                Settings.unwantedThere.subtract(files.map(\.name))  // those it refused aren't tried for ever
                if kept > 0 { problem = (kept == 1 ? "1 item" : "\(kept) items") + " stayed on the camera: the copy here is different, or the camera refused." }
            } catch { problem = "The camera stopped answering. Some items are still on it." }
        }
    }

    private func deletedOne(_ file: RemoteFile) {
        emptying = emptying.map { max(0, $0 - 1) }
        onCamera.removeAll { $0 == file }
        deletedThere.insert(file.name)  // a list made before could still name it
        reload()
    }

    // MARK: The camera's own settings

    /// Until they've come, for as long as someone looks at them.
    func loadSettings() async {
        if settings != nil, settingsLoaded.timeIntervalSinceNow > -5 { return }
        while !Task.isCancelled, link == .online, let camera {
            if sending == nil, let loaded = try? await camera.settings(), sending == nil, !Task.isCancelled, camera === self.camera {
                settings = loaded
                settingsLoaded = .now
                // Changed from another device: remember that version, unless the camera has just forgotten everything.
                if Settings.camera != nil, session?.hasJustBooted == false { Settings.camera = loaded }
                return
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Shows the change at once, and sends it when the choices settle for a moment.
    func apply(_ new: CameraSettings) {
        guard let camera, new != settings else { return }
        settings = new
        Settings.camera = new
        sending?.cancel()
        sending = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            do {
                let result = try await camera.apply(new)
                guard !Task.isCancelled else { return }
                settings = result
                problem = nil
            } catch {
                guard !Task.isCancelled else { return }
                settings = nil  // what it's really set to is asked again
                problem = "The camera didn't answer, so the setting may not have changed."
            }
            sending = nil
        }
    }

    // MARK: Live view: one small picture a second, for three minutes at most.

    func toggleLive() { isLive ? stopLive() : startLive() }

    func continueLive() { startLive() }

    /// True when it was running.
    func pauseLive() -> Bool {
        guard isLive, !livePaused else { return false }
        liveLoop?.cancel()
        livePaused = true
        return true
    }

    private func startLive() {
        guard let camera else { return }
        liveLoop?.cancel()
        isLive = true
        livePaused = false
        liveLoop = Task {
            let end = Date.now.addingTimeInterval(180)
            var failures = 0
            while !Task.isCancelled, Date.now < end, failures < 3 {
                do {
                    let data = try await camera.frame()
                    guard !Task.isCancelled else { return }
                    liveImage = PlatformImage(data: data)
                    failures = 0
                } catch { failures += 1; if !Task.isCancelled { liveImage = nil } }  // an old picture isn't live
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            if failures < 3 { livePaused = true } else { stopLive(); problem = "The live view stopped because the camera didn't answer." }
        }
    }

    func stopLive() {
        liveLoop?.cancel()
        liveLoop = nil
        isLive = false
        livePaused = false
        liveImage = nil
    }

    // MARK: What to do with pictures

    /// Also true when nothing is chosen: either way there's nothing to save.
    func areSaved(_ urls: Set<URL>) -> Bool { urls.allSatisfy { savedToPhotos.contains($0.lastPathComponent) } }

    func saveToPhotos(_ urls: Set<URL>) {
        let chosen = pictures.filter { urls.contains($0.url) && !savedToPhotos.contains($0.name) }, later = chosen.filter { $0.file == nil }
        addToPhotos(chosen.filter { $0.file != nil })
        guard !later.isEmpty else { return }
        savingLater.formUnion(later.map(\.name))
        makeOpenedFolder()
        // To the picture folder only if they were to come there anyway.
        let collector = collector, files = later.map(\.remote)
        hasMore = true
        Task { await collector.prefer(files, keeping: false); collect() }
    }

    private func addToPhotos(_ chosen: [BirdPicture], passing: Bool = false) {
        guard !chosen.isEmpty else { return }
        Task {
            do {
                try await PhotosLibrary.add(chosen)
                savedToPhotos.formUnion(chosen.map(\.url.lastPathComponent))
                Settings.savedToPhotos = Array(savedToPhotos)
                problem = nil
                // It only came to go to Photos.
                if passing { discard(Set(chosen.map(\.url)).subtracting([preview].compactMap { $0 })) }
            } catch { problem = error.localizedDescription }
        }
    }

    func trash(_ urls: Set<URL>) {
        discard(Set(pictures.filter { $0.isOpened && urls.contains($0.url) }.map(\.url)))
        let urls = Set(pictures.filter { $0.isHere && urls.contains($0.url) }.map(\.url))
        guard !urls.isEmpty else { return }
        // While pictures stay on the camera, remember these or they would come back at the next check.
        func forget(_ gone: [URL]) {
            var names = Set(gone.map(\.lastPathComponent))
            if Settings.deleteFromCamera, link == .online { names.formIntersection(onCamera.map(\.name)) }
            #if os(iOS)
            // Not hidden: if the camera still has it, it's shown as being there, and isn't fetched again by itself.
            Settings.freed.formUnion(names)
            Settings.asked.subtract(names)
            #else
            Settings.removedHere.formUnion(names)
            // The iPhone asks where to delete from.
            if Settings.deleteFromCamera { Settings.unwantedThere.formUnion(names) }
            #endif
            Thumbnails.forget(gone.map(\.lastPathComponent))
        }
        #if os(macOS)
        NSWorkspace.shared.recycle(Array(urls)) { moved, error in
            Task { @MainActor in
                if let error { self.problem = "Couldn't move to the Trash: \(error.localizedDescription)" }
                forget(Array(moved.keys))
                self.reload()
                guard !moved.isEmpty else { return }
                self.undoManager?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.putBack(moved) } }
                self.undoManager?.setActionName("Move to Trash")
            }
        }
        #else
        let gone = urls.filter { (try? FileManager.default.removeItem(at: $0)) != nil }
        forget(Array(gone))
        reload()
        #endif
    }

    /// Asks first when some aren't here: there is no Trash on the camera.
    func askToDelete(_ urls: Set<URL>) { if onlyOnCamera(urls).isEmpty { trash(urls) } else if link == .online { confirmsDeletion = urls } }

    func areOnCamera(_ urls: Set<URL>) -> Bool {
        let names = Set(urls.map(\.lastPathComponent))
        return link == .online && onCamera.contains { names.contains($0.name) }
    }

    func trashHereAndOnCamera(_ urls: Set<URL>) {
        let names = Set(urls.map(\.lastPathComponent)), files = onCamera.filter { names.contains($0.name) }, collector = collector
        trash(urls)
        // So that they don't come back if the camera doesn't answer, and are deleted there when it does.
        Settings.removedHere.formUnion(files.map(\.name))
        Settings.unwantedThere.formUnion(files.map(\.name))
        Settings.asked.subtract(names)
        savingLater.subtract(names)
        reload()
        Task { await collector.forget(files); deleteFromCamera(files) }
    }
}

#if os(macOS)
extension AppModel {
    /// Undo of Move to Trash.
    private func putBack(_ moved: [URL: URL]) {
        do {
            for (original, inTrash) in moved { try FileManager.default.moveItem(at: inTrash, to: original) }
            Settings.removedHere.subtract(moved.keys.map(\.lastPathComponent))
            Settings.unwantedThere.subtract(moved.keys.map(\.lastPathComponent))
        } catch { problem = "Couldn't put back every picture. The others are still in the Trash." }
        reload()
    }
}
#endif

enum Settings {
    #if os(macOS)
    static let defaultFolder = URL.picturesDirectory.resolvingSymlinksInPath().appending(path: "Bird Camera").path
    static var folder: String { store.string(forKey: "folder") ?? defaultFolder }

    /// macOS only lets the app into a folder outside Pictures if it was chosen here: the bookmark keeps that permission.
    static func choose(folder url: URL) {
        store.set(try? url.bookmarkData(options: .withSecurityScope), forKey: "folderBookmark")
        store.set(url.path, forKey: "folder")
        openFolder()
    }

    static func openFolder() {
        var isStale = false
        guard let data = store.data(forKey: "folderBookmark"),
              let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &isStale),
              url.startAccessingSecurityScopedResource() else { return }
        store.set(url.path, forKey: "folder")
        if isStale { store.set(try? url.bookmarkData(options: .withSecurityScope), forKey: "folderBookmark") }
    }
    private static let deletesByDefault = true
    #else
    /// Shown in the Files app. Never stored: iOS changes the path at each installation.
    static var defaultFolder: String { URL.documentsDirectory.path }
    static var folder: String { defaultFolder }
    /// The Mac empties the camera; the iPhone only takes copies, or the pictures would be spread over both.
    private static let deletesByDefault = false
    #endif
    private static var store: UserDefaults { .standard }
    static func register() {
        store.register(defaults: ["address": "mynaturewatchcamera.local", "folder": defaultFolder, "deleteFromCamera": deletesByDefault, "resume": true, "wanted": "", "downloadsAll": true])
    }
    static var address: String {
        get { store.string(forKey: "address") ?? "" }
        set { store.set(newValue, forKey: "address") }
    }
    /// The simulated camera isn't on the web port.
    static var scanPort: UInt16 {
        #if DEBUG
        UInt16(clamping: store.integer(forKey: "scanPort")).nonzero ?? 80
        #else
        80
        #endif
    }
    static var deleteFromCamera: Bool { store.bool(forKey: "deleteFromCamera") }
    /// Off: only the small pictures come, and the originals of what's opened.
    static var downloadsAll: Bool { store.bool(forKey: "downloadsAll") }
    /// To be kept here, and not here yet.
    static var asked: Set<String> {
        get { Set(store.stringArray(forKey: "asked") ?? []) }
        set { store.set(Array(newValue), forKey: "asked") }
    }
    /// Deleted here to make room: still shown, and not fetched again by themselves.
    static var freed: Set<String> {
        get { Set(store.stringArray(forKey: "freed") ?? []) }
        set { store.set(Array(newValue), forKey: "freed") }
    }
    static var welcomed: Bool {
        get { store.bool(forKey: "welcomed") }
        set { store.set(newValue, forKey: "welcomed") }
    }
    /// Whoever has used an earlier version has one of these stored, and knows the app.
    static var isNew: Bool {
        guard !welcomed else { return false }
        let stored = Bundle.main.bundleIdentifier.flatMap { store.persistentDomain(forName: $0) } ?? [:]
        return ["wanted", "askedCardSize", "cardSize", "mode", "camera", "address", "downloadsAll", "savedToPhotos", "removedHere"].allSatisfy { stored[$0] == nil }
    }
    static var resume: Bool { store.bool(forKey: "resume") }
    static var cardSize: Int {
        get { store.integer(forKey: "cardSize") }
        set { store.set(newValue, forKey: "cardSize") }
    }
    static var askedCardSize: Bool {
        get { store.bool(forKey: "askedCardSize") }
        set { store.set(newValue, forKey: "askedCardSize") }
    }
    static var notifiesCard: Bool { store.bool(forKey: "notifiesCard") }
    /// The `CardSpace.Level` already warned about.
    static var cardLevelNotified: Int {
        get { store.integer(forKey: "cardLevelNotified") }
        set { store.set(newValue, forKey: "cardLevelNotified") }
    }
    /// Pretends that the card holds more than it does.
    static var extraBytes: Int64 {
        #if DEBUG
        Int64(store.double(forKey: "extraBytes"))  // as an integer, a launch argument stops at 2 GB
        #else
        0
        #endif
    }
    static var savedToPhotos: [String] {
        get { store.stringArray(forKey: "savedToPhotos") ?? [] }
        set { store.set(newValue, forKey: "savedToPhotos") }
    }
    /// Pictures deleted here while the camera still has them.
    static var removedHere: Set<String> {
        get { Set(store.stringArray(forKey: "removedHere") ?? []) }
        set { store.set(Array(newValue), forKey: "removedHere") }
    }
    /// Those of them that were to go from the camera as well, and may still be there. The others are kept there on purpose.
    static var unwantedThere: Set<String> {
        get { Set(store.stringArray(forKey: "unwantedThere") ?? []) }
        set { store.set(Array(newValue), forKey: "unwantedThere") }
    }
    static var mode: CaptureMode {
        get { CaptureMode(stored: store.string(forKey: "mode") ?? "") ?? .photo }
        set { store.set(newValue.rawValue, forKey: "mode") }
    }
    /// The last settings made here, to give them back to the camera after a battery change.
    static var camera: CameraSettings? {
        get { store.data(forKey: "camera").flatMap { try? JSONDecoder().decode(CameraSettings.self, from: $0) } }
        set { store.set(try? JSONEncoder().encode(newValue), forKey: "camera") }
    }
    /// The capture that should be running; empty once stopped here.
    static var wanted: String {
        get { store.string(forKey: "wanted") ?? "" }
        set { store.set(newValue, forKey: "wanted") }
    }
}

#if DEBUG
private extension UInt16 { var nonzero: UInt16? { self == 0 ? nil : self } }
#endif
