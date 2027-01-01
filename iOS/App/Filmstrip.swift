import BirdCameraCore
import SwiftUI

/// The strip of small pictures under the one on screen: it follows that one, and sliding it goes through the others quickly.
/// UIKit's, because it says where a slide will end as soon as the finger leaves, seconds before it's over.
struct Filmstrip: UIViewRepresentable {
    let pictures: [BirdPicture]
    @Binding var current: URL?
    /// Only shown while it slides: the page itself changes once, at the end.
    @Binding var passing: URL?
    let camera: CameraClient?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Strip {
        let strip = Strip()
        strip.dataSource = context.coordinator
        strip.delegate = context.coordinator
        return strip
    }

    func updateUIView(_ strip: Strip, context: Context) {
        context.coordinator.view = self
        context.coordinator.refresh(strip)
    }

    /// Each picture is as wide as the next, so that its place tells which one is in the middle.
    final class Strip: UICollectionView {
        static let item = CGSize(width: 56, height: 38), step = 59.0
        /// The one in the middle, or that will be when the strip stops.
        fileprivate var goal = 0
        private let layout = UICollectionViewFlowLayout()
        private var laidOut = 0.0

        init() {
            layout.scrollDirection = .horizontal
            layout.itemSize = Self.item
            layout.minimumLineSpacing = Self.step - Self.item.width
            super.init(frame: .zero, collectionViewLayout: layout)
            register(StripCell.self, forCellWithReuseIdentifier: "picture")
            backgroundColor = .clear
            showsHorizontalScrollIndicator = false
            alwaysBounceHorizontal = true
            contentInsetAdjustmentBehavior = .never
            semanticContentAttribute = .forceLeftToRight
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            if bounds.width != laidOut {
                laidOut = bounds.width
                let side = max(0, (bounds.width - Self.item.width) / 2)
                layout.sectionInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
                layout.invalidateLayout()
                super.layoutSubviews()
                go(to: goal, animated: false)
            }
            super.layoutSubviews()
        }

        fileprivate func index(at x: Double) -> Int { min(max(Int((x / Self.step).rounded()), 0), max(0, numberOfItems(inSection: 0) - 1)) }

        fileprivate func go(to index: Int, animated: Bool) {
            goal = index
            guard laidOut > 0 else { return }
            if !animated { layoutIfNeeded() }
            setContentOffset(CGPoint(x: Double(index) * Self.step, y: 0), animated: animated)
        }
    }

    @MainActor final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        var view: Filmstrip
        private var pictures: [BirdPicture] = []
        private var marked: URL?
        /// From the finger's first move until the page changes.
        private var isSliding = false

        init(_ view: Filmstrip) { self.view = view }

        /// What's new waits for the end of a slide.
        func refresh(_ strip: Strip) {
            guard !isSliding else { return }
            let isSameRow = view.pictures.map(\.url) == pictures.map(\.url)
            if view.pictures != pictures { pictures = view.pictures; strip.reloadData() }
            mark(view.current, in: strip)
            let index = pictures.firstIndex { $0.url == view.current }
            if !isSameRow { strip.go(to: index ?? min(strip.goal, max(0, pictures.count - 1)), animated: false) }
            else if let index, index != strip.goal { strip.go(to: index, animated: true) }
        }

        private func mark(_ url: URL?, in strip: Strip) {
            marked = url
            for case let cell as StripCell in strip.visibleCells { cell.isCurrent = cell.url == url }
        }

        private func settle(_ strip: Strip) {
            guard isSliding else { return }
            isSliding = false
            if pictures.indices.contains(strip.goal) { view.current = pictures[strip.goal].url }
            refresh(strip)
            // Once the page is the right one.
            Task { try? await Task.sleep(for: .milliseconds(60)); if !isSliding { view.passing = nil } }
        }

        func collectionView(_ strip: UICollectionView, numberOfItemsInSection section: Int) -> Int { pictures.count }

        func collectionView(_ strip: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = strip.dequeueReusableCell(withReuseIdentifier: "picture", for: path) as! StripCell
            cell.show(pictures[path.item], camera: view.camera)
            cell.isCurrent = cell.url == marked
            return cell
        }

        func collectionView(_ strip: UICollectionView, didSelectItemAt path: IndexPath) { view.current = pictures[path.item].url }

        func scrollViewWillBeginDragging(_ scroll: UIScrollView) { isSliding = true }

        func scrollViewDidScroll(_ scroll: UIScrollView) {
            guard isSliding, let strip = scroll as? Strip, !pictures.isEmpty else { return }
            let index = strip.index(at: strip.contentOffset.x), url = pictures[index].url
            if url != marked { mark(url, in: strip); view.passing = url }
            if !strip.isDragging, index == strip.goal { settle(strip) }  // what's left of the slide is only a glide
        }

        func scrollViewWillEndDragging(_ scroll: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
            guard let strip = scroll as? Strip else { return }
            strip.goal = strip.index(at: target.pointee.x)
            target.pointee.x = Double(strip.goal) * Strip.step
        }

        func scrollViewDidEndDragging(_ scroll: UIScrollView, willDecelerate glides: Bool) {
            guard let strip = scroll as? Strip, !glides || strip.index(at: strip.contentOffset.x) == strip.goal else { return }
            settle(strip)
        }

        func scrollViewDidEndDecelerating(_ scroll: UIScrollView) {
            guard let strip = scroll as? Strip, isSliding, !pictures.isEmpty else { return }
            strip.goal = strip.index(at: strip.contentOffset.x)  // a finger can have stopped it on its way
            settle(strip)
            strip.go(to: strip.goal, animated: true)
        }
    }
}

private final class StripCell: UICollectionViewCell {
    private let small = UIImageView()
    private let film = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8)))
    private var loading: Task<Void, Never>?
    private(set) var url: URL?

    var isCurrent = false {
        didSet {
            contentView.layer.borderWidth = isCurrent ? 2.5 : 0
            accessibilityTraits = isCurrent ? [.button, .selected] : .button
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .tertiarySystemFill
        contentView.layer.cornerRadius = 5
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        small.contentMode = .scaleAspectFill
        small.frame = contentView.bounds
        small.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        film.tintColor = .white
        film.frame.origin = CGPoint(x: bounds.maxX - film.bounds.width - 4, y: bounds.maxY - film.bounds.height - 4)
        film.layer.shadowOpacity = 0.5
        film.layer.shadowRadius = 2
        film.layer.shadowOffset = .zero
        contentView.addSubview(small)
        contentView.addSubview(film)
        isAccessibilityElement = true
        tintColorDidChange()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func tintColorDidChange() { super.tintColorDidChange(); contentView.layer.borderColor = tintColor.cgColor }

    func show(_ picture: BirdPicture, camera: CameraClient?) {
        loading?.cancel()
        url = picture.url
        film.isHidden = !picture.isVideo
        accessibilityLabel = picture.spokenName
        small.image = Thumbnails.cached(picture)
        guard small.image == nil else { return }
        loading = Task { [weak self] in
            if let image = await Thumbnails.load(picture, from: camera), !Task.isCancelled { self?.small.image = image }
        }
    }

    override func prepareForReuse() { super.prepareForReuse(); loading?.cancel(); small.image = nil }
}
