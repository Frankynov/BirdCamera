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
@MainActor @Observable final class AppModel {
    enum Link { case connecting, online, offline }

    private(set) var link = Link.connecting
    private(set) var session: CaptureSession?
    private(set) var days: [PictureDay] = []
    private(set) var collecting = false
    private(set) var lastCollected: Date?
    private(set) var problem: String?
    private(set) var changingCapture = false
    private(set) var liveImage: PlatformImage?
    private(set) var isLive = false
    /// What the camera is set to; nil until it has been asked.
    private(set) var settings: CameraSettings?
    private(set) var savedToPhotos = Set(Settings.savedToPhotos)
    private(set) var mode = Settings.mode
    var selection: Set<URL> = []
    var preview: URL?
    var showsSettings = false
    var findsCamera = false

    @ObservationIgnored private var camera: CameraClient?
    @ObservationIgnored private var collector = Collector()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var liveLoop: Task<Void, Never>?
    @ObservationIgnored private var isVisible = true
    @ObservationIgnored private var filesWaiting = false
    /// Counts the button presses, so that a check begun before one can't bring back the old state.
    @ObservationIgnored private var changes = 0
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var sending: Task<Void, Never>?

    var isCapturing: Bool { session?.isCapturing ?? false }
    var pictures: [BirdPicture] { days.flatMap(\.pictures) }
    var folder: PictureFolder { PictureFolder(URL(filePath: Settings.folder, directoryHint: .isDirectory)) }

    var status: String {
        switch link {
        case .connecting: return "Looking for the camera…"
        case .offline: return "Camera not found"
        case .online:
            switch session?.capture {
            case .photo: return "Taking photos when something moves"
            case .video: return "Recording videos when something moves"
            case .timelapse: return "Taking photos at regular intervals"
            case nil: return "Capture is stopped"
            }
        }
    }

    /// Fits under the iPhone's title.
    var shortStatus: String {
        switch session?.capture {
        case _ where link != .online: status
        case .photo: "Taking photos"
        case .video: "Recording videos"
        case .timelapse: "Timelapse running"
        case nil: "Stopped"
        }
    }

    func begin() {
        if Settings.folder == Settings.defaultFolder {
            try? FileManager.default.createDirectory(atPath: Settings.folder, withIntermediateDirectories: true)
        }
        reload()
        reconnect()
    }

    /// After a start or a change of settings.
    func reconnect() {
        stopLive()
        camera = try? CameraClient(address: Settings.address)
        collector = Collector()
        session = nil
        settings = nil
        restored = false
        link = .connecting
        problem = camera == nil ? CameraError.badAddress.localizedDescription : nil
        checkNow()
    }

    func connect(to address: String) {
        Settings.address = address
        reconnect()
    }

    func checkNow() {
        let previous = loop
        previous?.cancel()
        loop = Task {
            await previous?.value  // one conversation with the camera at a time
            while !Task.isCancelled {
                await check()
                try? await Task.sleep(for: .seconds(pause), tolerance: .seconds(2))
            }
        }
    }

    /// The iPhone app stops all contact in the background.
    func suspend() {
        stopLive()
        loop?.cancel()
        isVisible = false
    }

    private var pause: Double {
        if filesWaiting { return 6 }
        if !isVisible { return 120 }
        return isCapturing ? 15 : 30
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible { reload(); checkNow() } else { stopLive() }
    }

    private func check() async {
        guard let camera else { return }
        let files: [RemoteFile], changesBefore = changes
        do {
            var now = try await camera.captureSession()
            // The camera forgets its settings, and that it was capturing, when its battery is changed.
            if now.hasJustBooted, changes == changesBefore {
                if !restored, let wanted = Settings.camera {
                    let current = try await camera.settings()
                    settings = current == wanted ? current : try await camera.apply(wanted)
                    restored = true
                }
                if Settings.resume, changes == changesBefore, let mode = CaptureMode(stored: Settings.wanted) { now = try await camera.start(mode) }
            }
            let removed = Settings.removedHere
            files = try await camera.files().filter { Settings.deleteFromCamera || !removed.contains($0.name) }
            guard !Task.isCancelled else { return }
            // Capture may have been started or stopped from another device: that's what to go back to after a battery change.
            if !now.hasJustBooted, changes == changesBefore { Settings.wanted = now.capture?.rawValue ?? "" }
            if changes == changesBefore { session = now }
            link = .online
        } catch {
            guard !Task.isCancelled else { return }
            link = .offline
            session = nil
            settings = nil
            restored = false
            filesWaiting = false
            stopLive()
            return
        }
        do {
            collecting = !files.isEmpty
            defer { collecting = false }
            let result = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: Settings.deleteFromCamera) { _ in
                await self.collectedOne()
            }
            filesWaiting = result.waiting > 0
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            filesWaiting = false
            problem = error is CollectError ? error.localizedDescription : "Collecting was interrupted. It will try again by itself."
        }
    }

    private func collectedOne() {
        lastCollected = .now
        reload()
    }

    func openSelection() { preview = pictures.first { selection.contains($0.url) }?.url }

    func reload() {
        let folder = folder
        Task {
            let days = await Task.detached { folder.days() }.value
            self.days = days
            selection.formIntersection(pictures.map(\.url))
        }
    }

    func start(_ mode: CaptureMode) {
        choose(mode, restarting: false)
        Settings.wanted = mode.rawValue
        let running = isCapturing
        change {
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
    func stop() { Settings.wanted = ""; change { try await $0.stop() } }

    private func change(_ action: @escaping (CameraClient) async throws -> CaptureSession) {
        guard let camera, !changingCapture else { return }
        changingCapture = true
        changes += 1
        Task {
            defer { changingCapture = false }
            do { session = try await action(camera); link = .online; problem = nil }
            catch { problem = "The camera didn't answer, so nothing changed." }
        }
    }

    // MARK: The camera's own settings

    func loadSettings() {
        guard let camera, link == .online, sending == nil else { return }
        Task {
            guard let loaded = try? await camera.settings(), sending == nil else { return }
            settings = loaded
            // Changed from another device: remember that version, unless the camera has just forgotten everything.
            if Settings.camera != nil, session?.hasJustBooted == false { Settings.camera = loaded }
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
                problem = "The camera didn't answer. The setting will be sent again when it restarts."
            }
            sending = nil
        }
    }

    // MARK: Live view: one small picture a second, for three minutes at most.

    func toggleLive() { isLive ? stopLive() : startLive() }

    private func startLive() {
        guard let camera else { return }
        isLive = true
        liveLoop = Task {
            let end = Date.now.addingTimeInterval(180)
            var failures = 0
            while !Task.isCancelled, Date.now < end, failures < 3 {
                do {
                    let data = try await camera.frame()
                    guard !Task.isCancelled else { return }
                    liveImage = PlatformImage(data: data)
                    failures = 0
                } catch { failures += 1 }
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { stopLive() }
        }
    }

    func stopLive() {
        liveLoop?.cancel()
        liveLoop = nil
        isLive = false
        liveImage = nil
    }

    // MARK: Pictures on the Mac

    func saveToPhotos(_ urls: Set<URL>) {
        let chosen = pictures.filter { urls.contains($0.url) && !savedToPhotos.contains($0.url.lastPathComponent) }
        guard !chosen.isEmpty else { return }
        Task {
            do {
                try await PhotosLibrary.add(chosen)
                savedToPhotos.formUnion(chosen.map(\.url.lastPathComponent))
                Settings.savedToPhotos = Array(savedToPhotos)
                problem = nil
            } catch { problem = error.localizedDescription }
        }
    }

    func trash(_ urls: Set<URL>) {
        // While pictures stay on the camera, remember these or they would come back at the next check.
        func forget(_ gone: [URL]) { if !Settings.deleteFromCamera { Settings.removedHere.formUnion(gone.map(\.lastPathComponent)) } }
        #if os(macOS)
        NSWorkspace.shared.recycle(Array(urls)) { moved, error in
            Task { @MainActor in
                if let error { self.problem = "Couldn't move to the Trash: \(error.localizedDescription)" }
                forget(Array(moved.keys))
                self.reload()
            }
        }
        #else
        let gone = urls.filter { (try? FileManager.default.removeItem(at: $0)) != nil }
        forget(Array(gone))
        reload()
        #endif
    }
}

enum Settings {
    #if os(macOS)
    static let defaultFolder = URL.picturesDirectory.appending(path: "Bird Camera").path
    static var folder: String { store.string(forKey: "folder") ?? defaultFolder }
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
        store.register(defaults: ["address": "mynaturewatchcamera.local", "folder": defaultFolder, "deleteFromCamera": deletesByDefault, "resume": true, "wanted": ""])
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
    static var resume: Bool { store.bool(forKey: "resume") }
    static var savedToPhotos: [String] {
        get { store.stringArray(forKey: "savedToPhotos") ?? [] }
        set { store.set(newValue, forKey: "savedToPhotos") }
    }
    /// Pictures deleted here while the camera still has them.
    static var removedHere: Set<String> {
        get { Set(store.stringArray(forKey: "removedHere") ?? []) }
        set { store.set(Array(newValue), forKey: "removedHere") }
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
