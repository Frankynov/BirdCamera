import AppKit
import AVKit
import BirdCameraCore

/// One picture of the viewer. Until the original is here and ready, the small picture stands in.
@MainActor protocol StagePage: NSView {
    var picture: BirdPicture { get }
    var isFitted: Bool { get }
    func update(_ picture: BirdPicture)
    func zoom(by factor: Double)
    func fit()
}

/// The document is as big as the picture's own pixels, so that zooming is a pure change of scale.
final class PhotoPage: NSScrollView, StagePage {
    private final class CentredClip: NSClipView {
        override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
            var rect = super.constrainBoundsRect(proposed)
            guard let size = documentView?.frame.size else { return rect }
            if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
            if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
            return rect
        }
    }

    private(set) var picture: BirdPicture
    private let view = NSImageView()
    private let camera: CameraClient?
    private let close: () -> Void
    private var loading: Task<Void, Never>?
    private var fitScale = 1.0
    var isFitted: Bool { magnification <= fitScale * 1.01 }

    init(_ picture: BirdPicture, camera: CameraClient?, close: @escaping () -> Void) {
        self.picture = picture
        self.camera = camera
        self.close = close
        super.init(frame: .zero)
        contentView = CentredClip()
        drawsBackground = false
        contentView.drawsBackground = false
        allowsMagnification = true
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        view.imageScaling = .scaleAxesIndependently
        documentView = view
        NotificationCenter.default.addObserver(self, selector: #selector(pinchEnded), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
        load()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { loading?.cancel() }

    func update(_ picture: BirdPicture) {
        let arrived = picture.isHere && !self.picture.isHere
        self.picture = picture
        if arrived { load() }
    }

    private func load() {
        loading?.cancel()
        if let small = Thumbnails.cached(picture) { show(small) }
        loading = Task { [weak self, picture, camera] in
            if let small = await Thumbnails.load(picture, from: camera), !Task.isCancelled { self?.show(small) }
            guard picture.isHere, !Task.isCancelled else { return }
            let url = picture.url
            let full = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
            }.value
            if let full, !Task.isCancelled { self?.show(NSImage(cgImage: full, size: .zero)) }
        }
    }

    /// The small one first, the full one later, in the same rectangle.
    private func show(_ image: NSImage) {
        let wasFitted = view.image == nil || isFitted
        view.image = image
        guard view.frame.width < 1 || wasFitted else { return }
        view.setFrameSize(image.representations.first.map { NSSize(width: max($0.pixelsWide, 1), height: max($0.pixelsHigh, 1)) } ?? image.size)
        refit(true)
    }

    override func setFrameSize(_ size: NSSize) { let wasFitted = isFitted; super.setFrameSize(size); refit(wasFitted) }

    private func refit(_ follow: Bool) {
        guard bounds.width > 1, bounds.height > 1, view.frame.width > 1 else { return }
        fitScale = min(bounds.width / view.frame.width, bounds.height / view.frame.height)
        // A little smaller than the window while pinching: it's how the viewer closes.
        minMagnification = fitScale * 0.6
        maxMagnification = max(fitScale * 8, 2)
        if follow || magnification < fitScale { magnification = fitScale }
    }

    @objc private func pinchEnded() { if magnification < fitScale * 0.85 { close() } else if magnification < fitScale { fit() } }
    func zoom(by factor: Double) { animator().magnification = min(max(magnification * factor, fitScale), maxMagnification) }
    func fit() { animator().magnification = fitScale }
}

/// The system's own player and controls.
final class VideoPage: NSView, StagePage {
    private(set) var picture: BirdPicture
    private let still = NSImageView()
    private let player = AVPlayerView()
    private var loading: Task<Void, Never>?
    private var ready: NSKeyValueObservation?
    var isFitted: Bool { player.magnification <= 1.01 }

    init(_ picture: BirdPicture, camera: CameraClient?) {
        self.picture = picture
        super.init(frame: .zero)
        player.controlsStyle = .floating
        player.allowsMagnification = true
        player.allowsVideoFrameAnalysis = false
        player.updatesNowPlayingInfoCenter = false
        player.showsFullScreenToggleButton = true
        player.alphaValue = 0
        still.imageScaling = .scaleProportionallyUpOrDown
        for part in [still, player] { addSubview(part) }
        still.image = Thumbnails.cached(picture)
        loading = Task { [weak self] in if let small = await Thumbnails.load(picture, from: camera), !Task.isCancelled { self?.still.image = small; self?.needsLayout = true } }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { loading?.cancel() }

    func update(_ picture: BirdPicture) { self.picture = picture }

    /// As big as the film itself: the player would paint the rest black.
    override func layout() {
        super.layout()
        let size = still.image?.size ?? NSSize(width: 16, height: 9)
        let frame = AVMakeRect(aspectRatio: size.width > 0 && size.height > 0 ? size : NSSize(width: 16, height: 9), insideRect: bounds)
        still.frame = frame
        player.frame = frame
    }

    /// Shows itself once its first picture is ready: no black meanwhile.
    var film: AVPlayer? {
        get { player.player }
        set {
            guard newValue !== player.player else { return }
            player.alphaValue = 0
            player.player = newValue
            ready = newValue == nil ? nil : player.observe(\.isReadyForDisplay, options: .initial) { [weak self] view, _ in
                DispatchQueue.main.async { if let self, self.player.player != nil, view.isReadyForDisplay { self.player.animator().alphaValue = 1 } }
            }
        }
    }

    func zoom(by factor: Double) { player.magnification = min(max(player.magnification * factor, 1), 8) }
    func fit() { player.magnification = 1 }
    func toggle() {
        guard let film = player.player else { return }
        guard film.rate == 0 else { return film.pause() }
        if let item = film.currentItem, item.duration.isNumeric, film.currentTime() >= item.duration { film.seek(to: .zero) }  // again from the start
        film.play()
    }
}

/// Shows one page at a time. Keys and trackpad are handled here: once clicked, the system's player keeps Space and the
/// arrows for itself, and the swipes too.
final class PictureStage: NSView {
    var camera: CameraClient?
    var pictures: [BirdPicture] = []
    var go: (BirdPicture) -> Void = { _ in }
    var close: () -> Void = {}
    var delete: () -> Void = {}
    private(set) var page: (any StagePage)?
    private var monitor: Any?
    private var isSwiping = false, isUndecided = false
    /// Counts the swipes, so that the end of one can't disturb the next.
    private var turn = 0
    /// A gesture that has only begun can still become a swipe; once it is one, all of it is ours.
    private var isOpen = false, ownsGesture = false
    private var offset = 0.0, speed = 0.0, moved: TimeInterval = 0
    private var glide: Task<Void, Never>?
    private var goal: BirdPicture?
    /// At the next picture, whose page is about to come.
    private var hasLanded = false
    private var pinch: Double?
    private var sides: [NSImageView] = []

    override var acceptsFirstResponder: Bool { true }
    /// As in Photos. The player of a video keeps its clicks.
    override func mouseUp(with event: NSEvent) { if event.clickCount == 2 { close() } else { super.mouseUp(with: event) } }

    func show(_ picture: BirdPicture, film: AVPlayer?) {
        if page?.picture.url == picture.url { page?.update(picture) } else {
            (page as? VideoPage)?.film = nil
            page?.removeFromSuperview()
            let new: any StagePage = picture.isVideo ? VideoPage(picture, camera: camera) : PhotoPage(picture, camera: camera) { [weak self] in self?.close() }
            page = new
            new.frame = NSRect(origin: .zero, size: frame.size)
            new.autoresizingMask = [.width, .height]
            addSubview(new)
            endSwipe()
            window?.makeFirstResponder(self)
        }
        (page as? VideoPage)?.film = film
    }

    private func neighbour(_ offset: Int) -> BirdPicture? {
        guard let index = pictures.firstIndex(where: { $0.url == page?.picture.url }), pictures.indices.contains(index + offset) else { return nil }
        return pictures[index + offset]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        window?.makeFirstResponder(self)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .magnify]) { [weak self] event in
            MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
        }
    }

    private func take(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, window.attachedSheet == nil else { return false }
        switch event.type {
        // A button that has the keyboard keeps its Space and Return.
        case .keyDown: return window.firstResponder === window || (window.firstResponder as? NSView)?.isDescendant(of: self) == true ? key(event) : false
        case .scrollWheel: return swipe(event)
        case .magnify: return page is VideoPage && pinched(event)
        default: return false
        }
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.specialKey, event.charactersIgnoringModifiers, flags) {
        case (.leftArrow?, _, []): if let picture = neighbour(-1) { go(picture) }
        case (.rightArrow?, _, []): if let picture = neighbour(1) { go(picture) }
        case (.upArrow?, _, .command): close()
        case (.delete?, _, []), (.deleteForward?, _, []): if !event.isARepeat { delete() }
        case (.carriageReturn?, _, []), (.enter?, _, []), (_, " "?, .option): (page as? VideoPage)?.toggle()
        case (_, " "?, []), (_, "\u{1b}"?, []): if !event.isARepeat { close() }
        case (_, "z"?, []): if let page { page.isFitted ? page.zoom(by: 2) : page.fit() }
        case (_, "+"?, .command), (_, "="?, .command): page?.zoom(by: 1.5)
        case (_, "-"?, .command): page?.zoom(by: 1 / 1.5)
        default: return false
        }
        return true
    }

    /// Two fingers sideways: the neighbour slides in with them, and goes on by itself when they lift.
    private func swipe(_ event: NSEvent) -> Bool {
        if event.phase == .began {
            if glide != nil { land() }  // the next swipe has begun before this one came to rest
            ownsGesture = false
            isOpen = page?.isFitted == true && bounds.width > 1 && NSEvent.isSwipeTrackingFromScrollEventsEnabled && event.hasPreciseScrollingDeltas
                && frame.contains(superview?.convert(event.locationInWindow, from: nil) ?? .zero)
        }
        // Sideways or not: the first movement tells, for the whole gesture.
        if isOpen, !isSwiping, event.phase == .began || event.phase == .changed, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            isOpen = false
            if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { ownsGesture = true; beginSwipe(at: event.timestamp) }
        }
        guard ownsGesture else { return isOpen && isSwiping }
        guard isSwiping, glide == nil, !hasLanded else { return true }  // what's left of it, and its momentum
        switch event.phase {
        case .began, .changed:
            let free = neighbour(offset < 0 || (offset == 0 && event.scrollingDeltaX < 0) ? 1 : -1) != nil
            offset = min(max(offset + event.scrollingDeltaX * (free ? 1 : 0.25), -stride), stride)
            let time = event.timestamp - moved
            if time > 0 { speed = speed * 0.4 + event.scrollingDeltaX / time * 0.6 }
            moved = event.timestamp
            setBoundsOrigin(NSPoint(x: -offset, y: 0))
        case .ended, .cancelled:
            if event.timestamp - moved > 0.1 { speed = 0 }  // held still before lifting
            let goal = event.phase == .cancelled ? 0 : offset + speed * 0.15
            let side = goal < -stride / 2 ? 1 : goal > stride / 2 ? -1 : 0
            glide(to: side != 0 && offset * Double(side) < 0 ? neighbour(side) : nil, side: side)
        default: break
        }
        return true
    }

    /// From the middle of one picture to the next.
    private var stride: Double { bounds.width + 24 }

    private func beginSwipe(at time: TimeInterval) {
        isSwiping = true
        turn += 1
        offset = 0; speed = 0; moved = time
        for side in [-1, 1] {
            guard let picture = neighbour(side) else { continue }
            let view = NSImageView(frame: bounds.offsetBy(dx: Double(side) * stride, dy: 0))
            view.image = Thumbnails.cached(picture)
            view.imageScaling = .scaleProportionallyUpOrDown
            addSubview(view)
            sides.append(view)
        }
    }

    private func glide(to picture: BirdPicture?, side: Int) {
        let from = offset, to = picture == nil ? 0 : -Double(side) * stride
        goal = picture
        let length = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.01 : 0.12 + 0.16 * min(1, abs(to - from) / stride), mine = turn, start = ContinuousClock.now
        glide = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.turn == mine else { return }
                let part = min(1, (ContinuousClock.now - start) / .seconds(length))
                self.setBoundsOrigin(NSPoint(x: -(from + (to - from) * (1 - pow(1 - part, 3))), y: 0))
                if part >= 1 { return self.land() }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    private func land() {
        glide?.cancel()
        glide = nil
        guard let picture = goal else { return endSwipe() }
        goal = nil
        hasLanded = true
        setBoundsOrigin(NSPoint(x: sides.first { ($0.frame.minX > 0) == (pictureIsNext(picture)) }?.frame.minX ?? 0, y: 0))
        go(picture)
        // The new page comes with the next update: until then, its small picture stays in the middle.
        let mine = turn
        Task { try? await Task.sleep(for: .milliseconds(300)); if turn == mine { endSwipe() } }
    }
    private func pictureIsNext(_ picture: BirdPicture) -> Bool { neighbour(1)?.url == picture.url }

    private func endSwipe() {
        guard isSwiping else { return }
        glide?.cancel()
        glide = nil
        goal = nil
        hasLanded = false
        setBoundsOrigin(.zero)
        sides.forEach { $0.removeFromSuperview() }
        sides = []
        isSwiping = false
    }

    /// Pinching a video smaller goes back to the pictures; its player only knows how to enlarge.
    private func pinched(_ event: NSEvent) -> Bool {
        if event.phase == .began { pinch = nil; isUndecided = page?.isFitted == true }
        if isUndecided, event.magnification != 0 { isUndecided = false; if event.magnification < 0 { pinch = 0 } }
        guard let sum = pinch else { return false }
        let now = sum + event.magnification
        pinch = now
        alphaValue = max(0.4, 1 + now)
        guard event.phase == .ended || event.phase == .cancelled else { return true }
        pinch = nil
        if now < -0.15, event.phase == .ended { close() } else { animator().alphaValue = 1 }
        return true
    }
}
