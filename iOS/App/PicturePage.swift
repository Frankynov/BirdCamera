import AVFoundation
import BirdCameraCore
import UIKit

/// A photo or a video that can be zoomed. While the original isn't here, the camera's small picture stands in.
@MainActor final class PicturePage: UIViewController, UIScrollViewDelegate {
    private(set) var picture: BirdPicture
    let scroll = UIScrollView()
    let content = UIView()
    let film = FilmView()
    private let still = UIImageView()
    private let camera: CameraClient?
    private let showControls: (Bool?) -> Void
    private var loading: Task<Void, Never>?
    private var laidOut = CGSize.zero
    private var ratio = 16.0 / 9

    /// `showControls` takes true, false, or nil to change from one to the other.
    init(_ picture: BirdPicture, camera: CameraClient?, showControls: @escaping (Bool?) -> Void) {
        self.picture = picture
        self.camera = camera
        self.showControls = showControls
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { loading?.cancel() }

    var isZoomed: Bool { scroll.zoomScale > 1.01 || scroll.isZooming || scroll.isZoomBouncing }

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

    override func viewDidLoad() { super.viewDidLoad(); load() }

    /// The same picture, once it's here.
    func update(_ new: BirdPicture) {
        guard new != picture else { return }
        let arrived = new.isHere && !picture.isHere
        picture = new
        if arrived, isViewLoaded { load() }
    }

    private func load() {
        loading?.cancel()
        if let small = Thumbnails.cached(picture) { show(small) }
        loading = Task { [weak self, picture, camera] in
            if let small = await Thumbnails.load(picture, from: camera), !Task.isCancelled { self?.show(small) }
            guard picture.isHere, !picture.isVideo, !Task.isCancelled else { return }
            let path = picture.url.path
            if let full = await Task.detached(priority: .userInitiated, operation: { UIImage(contentsOfFile: path)?.preparingForDisplay() }).value, !Task.isCancelled { self?.show(full) }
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
        // Rounded down: a fraction of a point too much would let the page scroll, and take the finger from the other gestures.
        let x = max(0, ((scroll.bounds.width - content.frame.width) / 2).rounded(.down)), y = max(0, ((scroll.bounds.height - content.frame.height) / 2).rounded(.down))
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        // Not as soon as two fingers touch: pinching smaller closes the viewer.
        if scroll.isZooming, scroll.zoomScale > 1.01 { showControls(false) }
    }
    func resetZoom() { if isViewLoaded { scroll.zoomScale = 1 } }

    @objc private func tappedOnce() { showControls(nil) }

    /// Fills the screen around the place that was tapped.
    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard scroll.zoomScale < 1.05 else { return scroll.setZoomScale(1, animated: true) }
        let fills = max(scroll.bounds.width / content.bounds.width, scroll.bounds.height / content.bounds.height)
        let scale = min(max(fills, 2), 4), spot = tap.location(in: content)
        let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
        showControls(false)
        scroll.zoom(to: CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }
}

/// Shows itself once its first picture is ready: no black, and nothing left of the video before.
final class FilmView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var ready: NSKeyValueObservation?

    var player: AVPlayer? {
        get { playerLayer.player }
        set {
            guard newValue !== playerLayer.player else { return }
            alpha = 0
            playerLayer.player = newValue
            ready = newValue == nil ? nil : playerLayer.observe(\.isReadyForDisplay, options: .initial) { [weak self] layer, _ in
                let isReady = layer.isReadyForDisplay
                DispatchQueue.main.async {
                    guard let self, self.player != nil else { return }
                    UIView.animate(withDuration: isReady ? 0.15 : 0) { self.alpha = isReady ? 1 : 0 }
                }
            }
        }
    }
}
