import SwiftUI

/// Where each picture is on the screen, for the viewer to open from there and go back. Asked only when needed:
/// nothing is measured while the pictures scroll.
@MainActor @Observable final class PictureAnchors {
    /// The one in the viewer's hands: its place is empty meanwhile.
    var lifted: URL?
    @ObservationIgnored private let views = NSMapTable<NSURL, UIView>.strongToWeakObjects()

    fileprivate func set(_ view: UIView, for url: URL) { views.setObject(view, forKey: url as NSURL) }
    fileprivate func remove(_ view: UIView, for url: URL) { if views.object(forKey: url as NSURL) === view { views.removeObject(forKey: url as NSURL) } }

    /// In the window. Nil when it's mostly out of sight.
    func frame(of url: URL) -> CGRect? {
        guard let view = views.object(forKey: url as NSURL), let window = view.window, !view.bounds.isEmpty else { return nil }
        let frame = view.convert(view.bounds, to: nil)
        var seen = window.bounds, parent = view.superview
        while let now = parent {
            if let scroll = now as? UIScrollView { seen = seen.intersection(scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: nil)); break }
            parent = now.superview
        }
        let part = frame.intersection(seen)
        return part.isNull || part.width * part.height < frame.width * frame.height * 0.6 ? nil : frame
    }
}

private struct AnchorView: UIViewRepresentable {
    let url: URL
    let anchors: PictureAnchors

    final class Coordinator { var url: URL?; weak var anchors: PictureAnchors? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView { let view = UIView(); view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ view: UIView, context: Context) {
        if let old = context.coordinator.url, old != url { anchors.remove(view, for: old) }
        context.coordinator.url = url
        context.coordinator.anchors = anchors
        anchors.set(view, for: url)
    }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { if let url = coordinator.url { coordinator.anchors?.remove(view, for: url) } }
}

/// On each small picture, in the grid as in the list.
struct PictureAnchor: ViewModifier {
    let url: URL
    let anchors: PictureAnchors
    func body(content: Content) -> some View {
        content.background(AnchorView(url: url, anchors: anchors)).opacity(anchors.lifted == url ? 0 : 1)
    }
}
