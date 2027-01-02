import AVFoundation
import BirdCameraCore
import SwiftUI

/// One picture on the whole screen, as in Photos: swipe for the next one, pinch or double-tap to zoom,
/// tap to hide the buttons, pull down or pinch smaller to go back. What isn't here yet is fetched first:
/// a video plays while it arrives.
struct PictureViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var height
    let anchors: PictureAnchors
    @State private var playback = Playback()
    @State private var closer = ViewerCloser()
    @State private var showsControls = true
    /// On its way in or out, or held by a finger.
    @State private var isLifted = true
    /// The one passing by while the strip slides.
    @State private var passing: URL?
    @State private var confirmsDelete = false
    @State private var resumesLive = false
    @State private var cannotCome = false
    /// Saved to Photos from here. Others that were to be saved once they arrive mustn't make the iPhone vibrate.
    @State private var saving: URL?

    private var picture: BirdPicture? { model.pictures.first { $0.url == model.preview } }
    private var shown: BirdPicture? { passing.flatMap { url in model.pictures.first { $0.url == url } } ?? picture }
    private var showsBars: Bool { showsControls && !isLifted }

    private struct Wish: Equatable { let url: URL?, isReady: Bool, isOnline: Bool }

    var body: some View {
        @Bindable var model = model
        let pictures = model.pictures
        NavigationStack {
            ZStack(alignment: .bottom) {
                Pager(pictures: pictures, current: $model.preview, film: playback.url, playback: playback, camera: model.camera, isDark: !showsControls,
                      anchors: anchors, closer: closer, isLifted: $isLifted) { shows in
                    withAnimation(.easeInOut(duration: 0.2)) { showsControls = shows ?? !showsControls }
                } onClosed: { model.preview = nil }
                .ignoresSafeArea()
                .allowsHitTesting(passing == nil)  // the page under the passing pictures is still another one
                if let passing, let picture = pictures.first(where: { $0.url == passing }) {
                    ZStack { Color(.systemBackground); SmallPicture(picture: picture).id(picture.url).aspectRatio(16 / 9, contentMode: .fit) }.ignoresSafeArea().allowsHitTesting(false)
                }
                if showsBars {
                    VStack(spacing: 10) {
                        if let problem = model.problemInViewer { ProblemBanner(text: problem) }
                        if let picture, passing == nil {
                            if !picture.isHere, !picture.isComing { KeepBar(picture: picture) { closer.close() } }
                            if picture.file == nil { ArrivalLine(picture: picture, cannotCome: cannotCome) }
                            if picture.isVideo, playback.duration > 0 { PlaybackBar(playback: playback) }
                        }
                        if height != .compact {
                            Filmstrip(pictures: pictures, current: $model.preview, passing: $passing, camera: model.camera)
                                .frame(height: Filmstrip.Strip.item.height)
                                .onDisappear { passing = nil }
                        }
                    }
                    .padding(.bottom, 8)
                    .transition(.opacity)
                }
            }
            .navigationTitle(shown.map { $0.date.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? "")
            .navigationSubtitle(shown.map { $0.date.formatted(.dateTime.hour().minute().second()) } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .toolbarVisibility(showsBars ? .automatic : .hidden, for: .navigationBar, .bottomBar)
            .containerBackground(.clear, for: .navigation)
        }
        .statusBarHidden(!showsControls && !isLifted)
        .persistentSystemOverlays(showsControls || isLifted ? .automatic : .hidden)
        .sensoryFeedback(.success, trigger: saving.map { model.areSaved([$0]) } ?? false) { $1 }
        .accessibilityAction(.escape) { closer.close() }
        .accessibilityAddTraits(.isModal)
        .task(id: Wish(url: model.preview, isReady: picture?.file != nil, isOnline: model.link == .online)) { await play() }
        .onChange(of: pictures) { if picture == nil { leaveMissing() } }
        .onChange(of: model.preview) { if picture == nil { leaveMissing() } }  // it left the list while the strip slid towards it
        // Nobody sees the live view meanwhile: spare the camera's battery.
        .onAppear { resumesLive = model.pauseLive() }
        .onDisappear { playback.close(); if resumesLive, model.isLive { model.continueLive() } }
    }

    /// The video that's on screen, from here or while it arrives. A photo only has to come.
    private func play() async {
        cannotCome = false
        guard let picture else { return playback.close() }
        if !picture.isVideo || playback.url != picture.url { playback.close() }
        let plays = UIAccessibility.isVideoAutoplayEnabled
        if let file = picture.file {
            if picture.isVideo { playback.open(picture.url, file: file, plays: plays) }
            return
        }
        guard model.link == .online else { return }
        while !Task.isCancelled {
            guard let incoming = await model.open(picture) else { cannotCome = model.link == .online; return }
            guard !Task.isCancelled else { return }
            if picture.isVideo { playback.open(picture.url, source: VideoSource(incoming), plays: plays) }
            while incoming.state == .arriving { do { try await Task.sleep(for: .milliseconds(300)) } catch { return } }
            if incoming.state == .finished { return }  // and the list will soon say so
            playback.close()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { Button { closer.close() } label: { Label("Back", systemImage: "chevron.backward") } }
        if let picture {
            let isSaved = model.areSaved([picture.url]), isSaving = model.savingLater.contains(picture.name)
            ToolbarItem(placement: .bottomBar) { ShareLink(item: picture.file ?? picture.url).disabled(picture.file == nil) }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button { saving = picture.url; model.saveToPhotos([picture.url]) } label: {
                    Label(isSaved ? "Saved to Photos" : isSaving ? "Saving to Photos" : "Save to Photos", systemImage: isSaved ? "checkmark" : isSaving ? "clock" : "square.and.arrow.down")
                        .contentTransition(.symbolEffect(.replace))
                }
                .disabled(isSaved || isSaving)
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
        guard all.count > 1, let index = all.firstIndex(where: { $0.url == picture.url }) else { return closer.close() }
        withAnimation { model.preview = all[index + 1 < all.count ? index + 1 : index - 1].url }
    }

    /// The picture was removed from outside, in the Files app for example.
    private func leaveMissing() {
        guard let gone = model.preview else { return }
        let date = PictureName.date(gone.lastPathComponent) ?? .now
        guard let next = model.pictures.first(where: { $0.date <= date }) ?? model.pictures.last else { model.preview = nil; return }
        model.preview = next.url
    }
}

/// What was opened without being downloaded for good: to keep, or not.
private struct KeepBar: View {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    let close: () -> Void
    @State private var confirms = false

    var body: some View {
        HStack(spacing: 10) {
            Button("Discard") { if model.isOnCamera(picture) { discard() } else { confirms = true } }
                .buttonStyle(.glass)
                .confirmationDialog("Discard the only copy?", isPresented: $confirms, titleVisibility: .visible) {
                    Button("Discard", role: .destructive) { discard() }
                } message: { Text("It may no longer be on the camera.") }
            Button("Keep on \(deviceName)") { withAnimation { model.download([picture.url]) } }.buttonStyle(.glassProminent)
        }
        .font(.subheadline.weight(.semibold)).controlSize(.large)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// Back to the pictures: going on to the next one would fetch that one as well.
    private func discard() { model.discardsOnLeaving = picture.url; close() }
}

/// What's happening to a picture that isn't here yet.
private struct ArrivalLine: View {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    let cannotCome: Bool

    var body: some View {
        Group {
            if model.link == .connecting { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for the camera…") } }
            else if model.link == .offline { Text("The camera can't be reached. The full \(picture.isVideo ? "video" : "photo") comes when it's back.") }
            else if cannotCome { Text("The camera can't send this one. This is its small picture.") }
            else if model.transfers.file == picture.remote {
                HStack(spacing: 10) {
                    Text(model.transfers.sizeText ?? "Downloading…").monospacedDigit()
                    ProgressView(value: model.transfers.fraction).frame(width: 90)
                }
            } else { HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Waiting for the camera…") } }
        }
        .font(.footnote).multilineTextAlignment(.center)
        .padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

// MARK: The pages

@MainActor final class ViewerCloser {
    fileprivate weak var stage: ViewerStage?
    func close() { stage?.close() }
}

/// UIKit's own pager, because swiping, zooming and closing have to share the same fingers.
private struct Pager: UIViewControllerRepresentable {
    let pictures: [BirdPicture]
    @Binding var current: URL?
    /// The video the player holds.
    let film: URL?
    let playback: Playback
    let camera: CameraClient?
    let isDark: Bool
    let anchors: PictureAnchors
    let closer: ViewerCloser
    @Binding var isLifted: Bool
    /// True, false, or nil to change from one to the other.
    let showControls: (Bool?) -> Void
    let onClosed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> ViewerStage {
        let pager = KeyboardPager(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
        let coordinator = context.coordinator, stage = ViewerStage(pager: pager)
        pager.dataSource = coordinator
        pager.delegate = coordinator
        pager.step = { [weak coordinator] in coordinator?.step($0) }
        pager.playOrPause = { [playback] in playback.toggle() }
        pager.close = { [weak stage] in stage?.close() }
        // In a Task: the first flight starts while SwiftUI is laying out, when its state must not change.
        stage.place = { [anchors] in anchors.frame(of: $0) }
        stage.emptyPlace = { [anchors] url in Task { anchors.lifted = url } }
        stage.hideControls = { [$isLifted] hides in Task { withAnimation(.easeOut(duration: 0.15)) { $isLifted.wrappedValue = hides } } }
        stage.isPaging = { [weak coordinator, weak pager] in pager.map { coordinator?.isMoving($0) ?? false } ?? false }
        stage.onRest = { [weak coordinator, weak stage] in if let stage { coordinator?.refresh(stage) } }
        stage.onClosed = onClosed
        closer.stage = stage
        return stage
    }

    func updateUIViewController(_ stage: ViewerStage, context: Context) {
        context.coordinator.view = self
        stage.backdropColor = isDark ? .black : .systemBackground
        context.coordinator.refresh(stage, animated: context.transaction.animation != nil)
    }

    @MainActor final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var view: Pager
        private weak var stage: ViewerStage?
        /// The pages that exist, by picture.
        private let pages = NSMapTable<NSURL, PicturePage>.strongToWeakObjects()
        /// What the pager has prepared on both sides.
        private var around: [URL?] = []
        private var isSliding = false, isSwiping = false

        init(_ view: Pager) { self.view = view }

        func isMoving(_ pager: UIPageViewController) -> Bool {
            if isSliding { return true }
            // Asked of the scroll view too: should the end of a swipe ever go unreported, the viewer mustn't freeze.
            let scroll = pager.view.subviews.lazy.compactMap { $0 as? UIScrollView }.first
            return isSwiping && scroll.map { $0.isTracking || $0.isDragging || $0.isDecelerating } ?? false
        }

        func refresh(_ stage: ViewerStage, animated: Bool = false) {
            self.stage = stage
            let pager = stage.pager, pictures = view.pictures
            for picture in pictures { pages.object(forKey: picture.url as NSURL)?.update(picture) }
            let shown = pager.viewControllers?.first as? PicturePage
            attachFilm(to: shown)
            guard shown == nil || stage.phase == .resting && !isMoving(pager), let index = pictures.firstIndex(where: { $0.url == view.current }) else { return }
            let target = pictures[index], isNew = shown?.picture.url != target.url
            let sides = [index - 1, index + 1].map { pictures.indices.contains($0) ? pictures[$0].url : nil }
            guard isNew || sides != around && shown?.isZoomed == false else { return }
            around = sides
            let page = isNew ? makePage(target) : shown!
            let goesBack = shown.map { $0.picture.date < target.date } ?? false  // newest first, as in the grid
            let slides = animated && isNew && shown != nil
            isSliding = slides
            pager.setViewControllers([page], direction: goesBack ? .reverse : .forward, animated: slides) { [weak self, weak stage] _ in
                guard slides, let self, let stage else { return }
                isSliding = false
                refresh(stage)
            }
            if isNew { shown?.resetZoom(); attachFilm(to: page) }
        }

        /// The one player shows on the page it's meant for, and nowhere else.
        private func attachFilm(to page: PicturePage?) {
            for case let other as PicturePage in pages.objectEnumerator() ?? NSEnumerator() where other !== page { other.film.player = nil }
            page?.film.player = page.map { $0.picture.url == view.film } == true ? view.playback.player : nil
        }

        func step(_ offset: Int) {
            guard let index = view.pictures.firstIndex(where: { $0.url == view.current }), view.pictures.indices.contains(index + offset) else { return }
            withAnimation { view.current = view.pictures[index + offset].url }
        }

        private func makePage(_ picture: BirdPicture) -> PicturePage {
            if let page = pages.object(forKey: picture.url as NSURL) { return page }
            let page = PicturePage(picture, camera: view.camera) { [weak self] in self?.view.showControls($0) }
            pages.setObject(page, forKey: picture.url as NSURL)
            return page
        }

        private func neighbour(of page: UIViewController, _ offset: Int) -> UIViewController? {
            guard let page = page as? PicturePage, let index = view.pictures.firstIndex(where: { $0.url == page.picture.url }), view.pictures.indices.contains(index + offset) else { return nil }
            return makePage(view.pictures[index + offset])
        }
        func pageViewController(_ pager: UIPageViewController, viewControllerBefore page: UIViewController) -> UIViewController? { neighbour(of: page, -1) }
        func pageViewController(_ pager: UIPageViewController, viewControllerAfter page: UIViewController) -> UIViewController? { neighbour(of: page, 1) }

        func pageViewController(_ pager: UIPageViewController, willTransitionTo pending: [UIViewController]) { isSwiping = true }

        func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted: Bool) {
            isSwiping = false
            if transitionCompleted, let page = pager.viewControllers?.first as? PicturePage {
                for case let old as PicturePage in previousViewControllers where old !== page { old.resetZoom() }
                if let index = view.pictures.firstIndex(where: { $0.url == page.picture.url }) {
                    around = [index - 1, index + 1].map { view.pictures.indices.contains($0) ? view.pictures[$0].url : nil }
                }
                view.current = page.picture.url
            }
            if let stage { refresh(stage) }
        }
    }
}

/// With a keyboard on the iPad: arrows for the next picture, Space to play, Escape to go back.
final class KeyboardPager: UIPageViewController {
    var step: (Int) -> Void = { _ in }
    var playOrPause: () -> Void = {}
    var close: () -> Void = {}

    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); becomeFirstResponder() }

    override var keyCommands: [UIKeyCommand]? {
        let commands = [
            UIKeyCommand(title: "Previous Picture", action: #selector(previous), input: UIKeyCommand.inputLeftArrow),
            UIKeyCommand(title: "Next Picture", action: #selector(next(_:)), input: UIKeyCommand.inputRightArrow),
            UIKeyCommand(title: "Play or Pause", action: #selector(play), input: " "),
            UIKeyCommand(title: "Back to Pictures", action: #selector(back), input: UIKeyCommand.inputEscape),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }
    @objc private func previous() { step(-1) }
    @objc private func next(_ sender: Any?) { step(1) }
    @objc private func play() { playOrPause() }
    @objc private func back() { close() }
}
