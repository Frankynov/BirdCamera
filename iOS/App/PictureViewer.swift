import AVFoundation
import BirdCameraCore
import SwiftUI

/// One picture on the whole screen, as in Photos: swipe for the next one, pinch or double-tap to zoom,
/// tap to hide the buttons, pull down to close.
struct PictureViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    @State private var showsControls = true
    @State private var playback: Playback?
    @State private var confirmsDelete = false
    @State private var resumesLive = false

    private var picture: BirdPicture? { model.pictures.first { $0.url == model.preview } }

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottom) {
            (showsControls ? Color(.systemBackground) : .black).ignoresSafeArea()
            Pager(pictures: model.pictures, current: $model.preview, playback: $playback) { shows in
                withAnimation(.easeInOut(duration: 0.2)) { showsControls = shows ?? !showsControls }
            }
            .ignoresSafeArea()
            if showsControls {
                VStack(spacing: 10) {
                    if let problem = model.problem { ProblemBanner(text: problem) }
                    if let playback { PlaybackBar(playback: playback) }
                    if height != .compact { Filmstrip(pictures: model.pictures, current: $model.preview) }
                }
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .navigationTitle(picture.map { $0.date.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? "")
        .navigationSubtitle(picture.map { $0.date.formatted(.dateTime.hour().minute().second()) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbarVisibility(showsControls ? .automatic : .hidden, for: .navigationBar, .bottomBar)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .sensoryFeedback(.success, trigger: model.savedToPhotos.count)
        .onChange(of: model.pictures) { if picture == nil { leaveMissing() } }
        // Nobody sees the live view meanwhile: spare the camera's battery.
        .onAppear { resumesLive = model.pauseLive() }
        .onDisappear { if resumesLive, model.isLive { model.continueLive() } }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let picture {
            let isSaved = model.areSaved([picture.url])
            ToolbarItem(placement: .bottomBar) { ShareLink(item: picture.url) }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button { model.saveToPhotos([picture.url]) } label: {
                    Label(isSaved ? "Saved to Photos" : "Save to Photos", systemImage: isSaved ? "checkmark" : "square.and.arrow.down")
                        .contentTransition(.symbolEffect(.replace))
                }
                .disabled(isSaved)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button(role: .destructive) { confirmsDelete = true } label: { Label("Delete", systemImage: "trash") }
                    .modifier(DeleteDialog(isPresented: $confirmsDelete, urls: [picture.url]) { leave(picture) })
            }
        }
    }

    /// On to the next picture after a deletion, or the one before when it was the last.
    private func leave(_ picture: BirdPicture) {
        let all = model.pictures
        guard all.count > 1, let index = all.firstIndex(of: picture) else { return dismiss() }
        withAnimation { model.preview = all[index + 1 < all.count ? index + 1 : index - 1].url }
    }

    /// The picture was removed from outside, in the Files app for example.
    private func leaveMissing() {
        let date = model.preview.flatMap { PictureName.date($0.lastPathComponent) } ?? .now
        guard let next = model.pictures.first(where: { $0.date <= date }) ?? model.pictures.last else { return dismiss() }
        model.preview = next.url
    }
}

// MARK: The strip of small pictures

/// Follows the picture on screen; sliding it goes through the pictures quickly.
private struct Filmstrip: View {
    let pictures: [BirdPicture]
    @Binding var current: URL?
    @State private var position: URL?
    @State private var isSliding = false
    private static let size = CGSize(width: 56, height: 38)

    var body: some View {
        GeometryReader { area in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 3) {
                    ForEach(pictures) { picture in
                        Button { current = picture.url } label: { StripPicture(picture: picture, isCurrent: picture.url == current) }
                            .buttonStyle(.plain)
                            .frame(width: Self.size.width, height: Self.size.height)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, max(0, (area.size.width - Self.size.width) / 2), for: .scrollContent)
            .scrollPosition(id: $position, anchor: .center)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            // Once the width is known, and again when the device turns.
            .task(id: area.size.width) {
                position = nil
                try? await Task.sleep(for: .milliseconds(50))
                position = current
            }
            .onScrollPhaseChange { _, phase in isSliding = phase == .interacting || phase == .decelerating }
        }
        .frame(height: Self.size.height)
        .onChange(of: position) { if isSliding, let position { current = position } }
        .onChange(of: current) { if !isSliding { withAnimation(.snappy) { position = current } } }
        .sensoryFeedback(trigger: position) { _, _ in isSliding ? .selection : nil }
    }
}

private struct StripPicture: View {
    let picture: BirdPicture
    let isCurrent: Bool
    @State private var image: UIImage?

    var body: some View {
        Color.secondary.opacity(0.2)
            .overlay { if let image = image ?? Thumbnails.cached(picture.url) { Image(uiImage: image).resizable().scaledToFill() } }
            .overlay(alignment: .bottomTrailing) {
                if picture.isVideo { Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(.white).shadow(radius: 2).padding(4) }
            }
            .clipShape(.rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: isCurrent ? 2.5 : 0) }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(picture.spokenName)
            .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            .task(id: picture.url) { image = await Thumbnails.load(picture) }
    }
}

// MARK: Video

@MainActor @Observable final class Playback {
    @ObservationIgnored let player: AVPlayer
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var rate: NSKeyValueObservation?
    @ObservationIgnored private var resumes = false

    init(url: URL) {
        player = AVPlayer(url: url)
        // The camera has no microphone: its videos must not stop the music that's playing.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] now in
            MainActor.assumeIsolated { self?.update(now.seconds) }
        }
        // Separate from the time, which stops being reported just before the end.
        rate = player.observe(\.rate) { [weak self] player, _ in
            let playing = player.rate != 0
            Task { @MainActor in self?.isPlaying = playing }
        }
    }

    isolated deinit { if let observer { player.removeTimeObserver(observer) } }

    private func update(_ now: Double) {
        if let length = player.currentItem?.duration.seconds, length.isFinite, length != duration { duration = length }
        if now.isFinite { time = min(now, max(duration, 0)) }
    }

    func toggle() { player.rate == 0 ? play() : player.pause() }

    func play() {
        if duration > 0, time > duration - 0.1 { player.seek(to: .zero) }
        player.play()
    }

    func rewind() { player.pause(); player.seek(to: .zero) }

    func seek(to seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Paused while a finger holds the slider.
    func scrub(_ holding: Bool) {
        if holding { resumes = player.rate != 0; player.pause() } else if resumes { play() }
    }
}

private struct PlaybackBar: View {
    let playback: Playback

    var body: some View {
        HStack(spacing: 10) {
            Button { playback.toggle() } label: {
                Label(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly).font(.title3).contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Text(Self.clock(playback.time)).accessibilityHidden(true)
            Slider(value: Binding { playback.time } set: { playback.seek(to: $0) }, in: 0...max(playback.duration, 0.1)) { playback.scrub($0) }
                .accessibilityLabel("Position")
                .accessibilityValue("\(Int(playback.time)) of \(Int(playback.duration)) seconds")
            Text(Self.clock(playback.duration)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .font(.footnote).monospacedDigit()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.leading, 6).padding(.trailing, 18)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 480).padding(.horizontal, 20)
    }

    private static func clock(_ seconds: Double) -> String { Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)) }
}

// MARK: The pages

/// UIKit's own pager, because swiping and zooming have to share the same fingers.
private struct Pager: UIViewControllerRepresentable {
    let pictures: [BirdPicture]
    @Binding var current: URL?
    @Binding var playback: Playback?
    /// True, false, or nil to change from one to the other.
    let showControls: (Bool?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> KeyboardPager {
        let pager = KeyboardPager(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        pager.step = { [coordinator = context.coordinator] in coordinator.step($0) }
        pager.playOrPause = { [coordinator = context.coordinator] in coordinator.active?.playback?.toggle() }
        return pager
    }

    func updateUIViewController(_ pager: KeyboardPager, context: Context) {
        context.coordinator.view = self
        context.coordinator.refresh(pager, animated: context.transaction.animation != nil)
    }

    static func dismantleUIViewController(_ pager: KeyboardPager, coordinator: Coordinator) { coordinator.active?.playback?.player.pause() }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var view: Pager
        private(set) weak var active: PicturePage?
        /// The list the pager has prepared the neighbours from.
        private var known: [BirdPicture] = []
        private var isMoving = false

        init(_ view: Pager) { self.view = view }

        func refresh(_ pager: UIPageViewController, animated: Bool = false) {
            guard !isMoving, let target = view.pictures.first(where: { $0.url == view.current }) else { return }
            let shown = pager.viewControllers?.first as? PicturePage
            let isNew = shown?.picture.url != target.url
            guard isNew || known != view.pictures else { return }
            let page = isNew ? makePage(target) : shown!
            let goesBack = shown.map { $0.picture.date < target.date } ?? false  // newest first, as in the grid
            known = view.pictures
            let slides = animated && isNew && shown != nil
            isMoving = slides
            pager.setViewControllers([page], direction: goesBack ? .reverse : .forward, animated: slides) { [weak self, weak pager] _ in
                guard slides, let self, let pager else { return }
                isMoving = false
                refresh(pager)
            }
            if isNew { settle(on: page) }
        }

        func step(_ offset: Int) {
            guard let index = view.pictures.firstIndex(where: { $0.url == view.current }), view.pictures.indices.contains(index + offset) else { return }
            withAnimation { view.current = view.pictures[index + offset].url }
        }

        private func makePage(_ picture: BirdPicture) -> PicturePage { PicturePage(picture) { [weak self] in self?.view.showControls($0) } }

        /// This page is the one being looked at: its video starts, and the one left behind goes back to the beginning.
        private func settle(on page: PicturePage) {
            guard page !== active else { return }
            active?.playback?.rewind()
            active?.resetZoom()
            active = page
            Task {  // SwiftUI may be in the middle of an update
                guard page === active else { return }
                view.playback = page.playback
                if UIAccessibility.isVideoAutoplayEnabled { page.playback?.play() }
            }
        }

        private func neighbour(of page: UIViewController, _ offset: Int) -> UIViewController? {
            guard let page = page as? PicturePage, let index = view.pictures.firstIndex(of: page.picture), view.pictures.indices.contains(index + offset) else { return nil }
            return makePage(view.pictures[index + offset])
        }
        func pageViewController(_ pager: UIPageViewController, viewControllerBefore page: UIViewController) -> UIViewController? { neighbour(of: page, -1) }
        func pageViewController(_ pager: UIPageViewController, viewControllerAfter page: UIViewController) -> UIViewController? { neighbour(of: page, 1) }

        func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) { isMoving = true }

        func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted: Bool) {
            isMoving = false
            if transitionCompleted, let page = pager.viewControllers?.first as? PicturePage {
                view.current = page.picture.url
                settle(on: page)
            }
            refresh(pager)
        }
    }
}

/// With a keyboard on the iPad: arrows for the next picture, Space to play.
private final class KeyboardPager: UIPageViewController {
    var step: (Int) -> Void = { _ in }
    var playOrPause: () -> Void = {}

    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); becomeFirstResponder() }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(title: "Previous Picture", action: #selector(previous), input: UIKeyCommand.inputLeftArrow),
            UIKeyCommand(title: "Next Picture", action: #selector(next(_:)), input: UIKeyCommand.inputRightArrow),
            UIKeyCommand(title: "Play or Pause", action: #selector(play), input: " "),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func previous() { step(-1) }
    @objc private func next(_ sender: Any?) { step(1) }
    @objc private func play() { playOrPause() }
}

/// A photo or a video that can be zoomed.
private final class PicturePage: UIViewController, UIScrollViewDelegate {
    let picture: BirdPicture
    let playback: Playback?
    private let showControls: (Bool?) -> Void
    private let scroll = UIScrollView()
    private let still = UIImageView()
    private let film = FilmView()
    private let content = UIView()
    private var laidOut = CGSize.zero
    private var ratio = 16.0 / 9

    init(_ picture: BirdPicture, showControls: @escaping (Bool?) -> Void) {
        self.picture = picture
        self.showControls = showControls
        playback = picture.isVideo ? Playback(url: picture.url) : nil
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        scroll.delegate = self
        scroll.maximumZoomScale = 6
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.decelerationRate = .fast
        for part in [still, film] {
            part.frame = content.bounds
            part.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.addSubview(part)
        }
        still.contentMode = .scaleAspectFit
        film.playerLayer.player = playback?.player
        scroll.addSubview(content)

        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: self, action: #selector(tappedOnce))
        once.require(toFail: twice)
        scroll.addGestureRecognizer(twice)
        scroll.addGestureRecognizer(once)

        content.isAccessibilityElement = true
        content.accessibilityLabel = picture.spokenName
        content.accessibilityTraits = .image
        content.accessibilityHint = "Shows or hides the buttons"
        view = scroll
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let small = Thumbnails.cached(picture.url) { show(small) }
        Task { [weak self, picture] in
            if Thumbnails.cached(picture.url) == nil, let small = await Thumbnails.load(picture) { self?.show(small) }
            guard !picture.isVideo else { return }
            let path = picture.url.path
            if let full = await Task.detached(priority: .userInitiated, operation: { UIImage(contentsOfFile: path)?.preparingForDisplay() }).value { self?.show(full) }
        }
    }

    private func show(_ image: UIImage) {
        still.image = image
        guard image.size.height > 0, abs(image.size.width / image.size.height - ratio) > 0.01 else { return }
        ratio = image.size.width / image.size.height
        laidOut = .zero
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let space = scroll.bounds.size
        guard space != laidOut, space.width > 0, space.height > 0 else { return }
        laidOut = space
        scroll.zoomScale = 1
        let width = min(space.width, space.height * ratio)
        content.frame = CGRect(x: 0, y: 0, width: width, height: width / ratio)
        scroll.contentSize = content.frame.size
        centre()
        scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
    }

    private func centre() {
        let x = max(0, (scroll.bounds.width - content.frame.width) / 2), y = max(0, (scroll.bounds.height - content.frame.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { showControls(false) }
    func resetZoom() { if isViewLoaded { scroll.zoomScale = 1 } }

    @objc private func tappedOnce() { showControls(nil) }

    /// Fills the screen around the place that was tapped.
    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard scroll.zoomScale < 1.05 else { return scroll.setZoomScale(1, animated: true) }
        let fills = max(scroll.bounds.width / content.bounds.width, scroll.bounds.height / content.bounds.height)
        let scale = min(max(fills, 2), 4), spot = tap.location(in: content)
        let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
        scroll.zoom(to: CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

private final class FilmView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
