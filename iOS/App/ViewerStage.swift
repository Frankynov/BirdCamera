import BirdCameraCore
import UIKit

/// The viewer's backdrop and pages, and the two gestures that close it, as in Photos: pull the picture down, or pinch it
/// smaller, and it goes back to its place among the others. The system's zoom transition moves the whole page and leaves
/// no say in which finger it takes; here only the picture moves, and it stays under the finger.
@MainActor final class ViewerStage: UIViewController, UIGestureRecognizerDelegate {
    enum Phase { case opening, resting, carried, landing }
    let pager: KeyboardPager
    private(set) var phase = Phase.opening
    private let backdrop = UIView()
    private let cutout = UIView()
    private var animator: UIViewPropertyAnimator?
    private var grab = CGPoint.zero
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))

    var isPaging: () -> Bool = { false }
    /// Where a picture belongs, in the window.
    var place: (URL) -> CGRect? = { _ in nil }
    /// Leaves its place empty; nil fills it again.
    var emptyPlace: (URL?) -> Void = { _ in }
    var hideControls: (Bool) -> Void = { _ in }
    /// The pages may be changed again.
    var onRest: () -> Void = {}
    var onClosed: () -> Void = {}
    var backdropColor = UIColor.systemBackground {
        didSet { if backdropColor != oldValue { UIView.animate(withDuration: 0.2) { self.backdrop.backgroundColor = self.backdropColor } } }
    }

    init(pager: KeyboardPager) { self.pager = pager; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    private var page: PicturePage? { pager.viewControllers?.first as? PicturePage }
    private var centre: CGPoint { CGPoint(x: view.bounds.midX, y: view.bounds.midY) }

    override func viewDidLoad() {
        super.viewDidLoad()
        backdrop.backgroundColor = backdropColor
        backdrop.alpha = 0
        view.addSubview(backdrop)
        addChild(pager)
        pager.view.backgroundColor = .clear
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        cutout.backgroundColor = .black
        cutout.layer.cornerCurve = .continuous
        pan.maximumNumberOfTouches = 1
        for gesture in [pan, pinch] { gesture.delegate = self; view.addGestureRecognizer(gesture) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backdrop.frame = view.bounds
        // Not `frame`, which means nothing while the pager is shrunk.
        pager.view.bounds = CGRect(origin: .zero, size: view.bounds.size)
        pager.view.center = centre
        if phase == .opening, animator == nil, view.window != nil, page != nil { open() }
    }

    override func viewIsAppearing(_ animated: Bool) { super.viewIsAppearing(animated); view.setNeedsLayout() }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        switch phase {
        case .carried: for gesture in [pan, pinch] { gesture.isEnabled = false; gesture.isEnabled = true }  // ends in .cancelled
        case .landing, .opening: animator?.stopAnimation(false); animator?.finishAnimation(at: .end)
        case .resting: break
        }
    }

    // MARK: Gestures

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard phase == .resting, !isPaging(), let page else { return false }
        if gesture === pinch { return page.scroll.zoomScale <= 1.01 }
        guard !page.isZoomed else { return false }
        let speed = pan.velocity(in: view)
        return speed.y > 0 && speed.y > abs(speed.x) * 1.2
    }

    /// Paging waits for the drag to say no, which it does at once when the finger goes sideways or up.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === pan && page?.isZoomed == false && other is UIPanGestureRecognizer && other.view is UIScrollView
    }

    /// The page's own pinch zooms in; this one only takes over when the fingers close.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture === pinch && other === page?.scroll.pinchGestureRecognizer
    }

    @objc private func dragged() {
        switch pan.state {
        case .began: lift(at: pan.location(in: view)); pan.setTranslation(.zero, in: view)
        case .changed:
            let move = pan.translation(in: view), progress = min(max(move.y / view.bounds.height, 0), 1)
            carry(by: move, scale: 1 - progress * 0.55, progress: progress * 2.2)
        case .ended:
            let speed = pan.velocity(in: view)
            Flight.closes(moved: pan.translation(in: view).y, velocity: speed.y) ? land(speed) : putBack(speed)
        case .cancelled, .failed: putBack(.zero)
        default: break
        }
    }

    @objc private func pinched() {
        switch pinch.state {
        case .changed:
            if phase == .resting {
                guard pinch.scale < 0.97, let page, page.scroll.zoomScale <= 1.01, pinch.numberOfTouches == 2 else { return }
                page.scroll.pinchGestureRecognizer?.isEnabled = false
                page.scroll.setZoomScale(1, animated: false)  // it bounces a little below 1
                lift(at: pinch.location(in: view))
            }
            guard phase == .carried, pinch.numberOfTouches == 2 else { return }
            let now = pinch.location(in: view), scale = min(max(pinch.scale, 0.25), 1)
            carry(by: CGPoint(x: now.x - grab.x, y: now.y - grab.y), scale: scale, progress: (1 - scale) * 1.6)
        case .ended, .cancelled, .failed:
            page?.scroll.pinchGestureRecognizer?.isEnabled = true
            guard phase == .carried else { return }
            pinch.state == .ended && (pinch.scale < 0.75 || pinch.velocity < -1.5) ? land(.zero) : putBack(.zero)
        default: break
        }
    }

    private func lift(at point: CGPoint) {
        phase = .carried
        grab = point
        hideControls(true)
        if let page { emptyPlace(page.picture.url) }
    }

    /// Every frame: UIKit only, nothing goes through SwiftUI.
    private func carry(by move: CGPoint, scale: CGFloat, progress: CGFloat) {
        guard phase == .carried else { return }
        pager.view.transform = Flight.carried(by: move, scale: scale, grabbedAt: grab, centre: centre)
        backdrop.alpha = 1 - min(max(progress, 0), 1)
    }

    // MARK: Flights

    private func target() -> Flight.Landing? {
        guard !UIAccessibility.isReduceMotionEnabled, let page, let place = place(page.picture.url) else { return nil }
        pager.view.layoutIfNeeded()
        let picture = page.content.convert(page.content.bounds, to: pager.view)
        guard picture.width > 1, picture.height > 1 else { return nil }
        return Flight.landing(picture: picture, in: view.convert(place, from: nil), centre: centre)
    }

    private func run(_ velocity: CGPoint, from: CGAffineTransform, to: CGAffineTransform, _ changes: @escaping () -> Void, then: @escaping () -> Void) {
        func relative(_ speed: CGFloat, _ distance: CGFloat) -> CGFloat { abs(distance) < 1 ? 0 : min(max(speed / distance, -12), 12) }
        let spring = UISpringTimingParameters(dampingRatio: 0.88, initialVelocity: CGVector(dx: relative(velocity.x, to.tx - from.tx), dy: relative(velocity.y, to.ty - from.ty)))
        let animator = UIViewPropertyAnimator(duration: 0.38, timingParameters: spring)
        animator.addAnimations(changes)
        animator.addCompletion { [weak self] _ in self?.animator = nil; then() }
        self.animator = animator
        animator.startAnimation()
    }

    private func open() {
        guard let url = page?.picture.url else { return }
        hideControls(true)
        if let start = target() {
            emptyPlace(url)
            cutout.frame = start.mask
            cutout.layer.cornerRadius = 8 / start.scale
            pager.view.mask = cutout
            pager.view.transform = start.transform
        } else { pager.view.alpha = 0 }
        run(.zero, from: pager.view.transform, to: .identity) { [self] in
            pager.view.transform = .identity
            pager.view.alpha = 1
            cutout.frame = pager.view.bounds
            cutout.layer.cornerRadius = 0
            backdrop.alpha = 1
        } then: { [weak self] in self?.rest() }
    }

    private func putBack(_ velocity: CGPoint) {
        guard phase == .carried else { return }
        run(velocity, from: pager.view.transform, to: .identity) { [self] in pager.view.transform = .identity; backdrop.alpha = 1 } then: { [weak self] in self?.rest() }
    }

    private func rest() {
        pager.view.mask = nil
        phase = .resting
        emptyPlace(nil)
        hideControls(false)
        onRest()
    }

    /// For the Back button, Escape on a keyboard and VoiceOver's gesture.
    func close() {
        guard phase == .resting else { return }
        hideControls(true)
        page?.scroll.setZoomScale(1, animated: false)
        if let page { emptyPlace(page.picture.url) }
        land(.zero)
    }

    private func land(_ velocity: CGPoint) {
        phase = .landing
        view.isUserInteractionEnabled = false
        let target = target(), page = page
        if target != nil { cutout.frame = pager.view.bounds; cutout.layer.cornerRadius = 0; pager.view.mask = cutout }
        run(velocity, from: pager.view.transform, to: target?.transform ?? pager.view.transform) { [self] in
            backdrop.alpha = 0
            if let target {
                pager.view.transform = target.transform
                cutout.frame = target.mask
                cutout.layer.cornerRadius = 8 / target.scale
                page?.film.alpha = 0  // the video gives way to the small picture that stands in its place
            } else {
                pager.view.alpha = 0  // no place to go to, or Reduce Motion
                if !UIAccessibility.isReduceMotionEnabled { pager.view.transform = pager.view.transform.scaledBy(x: 0.8, y: 0.8) }
            }
        } then: { [weak self] in
            self?.emptyPlace(nil)
            // The small picture is back underneath: its marks appear softly.
            UIView.animate(withDuration: 0.12, delay: 0.03) { self?.view.alpha = 0 } completion: { _ in self?.onClosed() }
        }
    }

    override func accessibilityPerformEscape() -> Bool { guard phase == .resting else { return false }; close(); return true }
}

enum Flight {
    struct Landing { let transform: CGAffineTransform, mask: CGRect, scale: CGFloat }

    /// What was under the finger stays under the finger.
    static func carried(by move: CGPoint, scale: CGFloat, grabbedAt grab: CGPoint, centre: CGPoint) -> CGAffineTransform {
        CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: move.x + (grab.x - centre.x) * (1 - scale), ty: move.y + (grab.y - centre.y) * (1 - scale))
    }

    /// The picture fills its place; the mask is the part that shows there, in the pager's own coordinates.
    static func landing(picture: CGRect, in place: CGRect, centre: CGPoint) -> Landing {
        let scale = max(place.width / picture.width, place.height / picture.height)
        let size = CGSize(width: place.width / scale, height: place.height / scale)
        return Landing(
            transform: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: place.midX - centre.x - scale * (picture.midX - centre.x),
                                         ty: place.midY - centre.y - scale * (picture.midY - centre.y)),
            mask: CGRect(x: picture.midX - size.width / 2, y: picture.midY - size.height / 2, width: size.width, height: size.height), scale: scale)
    }

    static func closes(moved y: CGFloat, velocity: CGFloat) -> Bool { velocity > -50 && y + velocity * 0.2 > 120 }
}
