import AVFoundation
import BirdCameraCore
import SwiftUI

/// Small versions made on the Mac from the collected originals, so the camera never has to send thumbnails.
@MainActor enum Thumbnails {
    private static let cache: NSCache<NSURL, PlatformImage> = { let c = NSCache<NSURL, PlatformImage>(); c.countLimit = 600; return c }()
    static func cached(_ url: URL) -> PlatformImage? { cache.object(forKey: url as NSURL) }

    static func load(_ picture: BirdPicture) async -> PlatformImage? {
        if let image = cached(picture.url) { return image }
        let url = picture.url, isVideo = picture.isVideo
        let small: CGImage? = await Task.detached(priority: .userInitiated) {
            if isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.maximumSize = CGSize(width: 520, height: 520)
                return try? await generator.image(at: CMTime(seconds: 5, preferredTimescale: 600)).image
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 520,
            ] as CFDictionary)
        }.value
        guard let small else { return nil }
        #if os(macOS)
        let image = NSImage(cgImage: small, size: .zero)
        #else
        let image = UIImage(cgImage: small)
        #endif
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

extension BirdPicture {
    var spokenName: String { "\(isVideo ? "Video" : "Photo"), \(date.formatted())" }
}

#if os(iOS)
/// Where the viewer grows from.
private struct ZoomSource: ViewModifier {
    let id: URL
    let zoom: Namespace.ID?
    func body(content: Content) -> some View {
        if let zoom { content.matchedTransitionSource(id: id, in: zoom) { $0.clipShape(.rect(cornerRadius: 8)) } } else { content }
    }
}
#endif

struct PictureTile: View {
    let picture: BirdPicture
    let isSelected: Bool
    let isSaved: Bool
    var isSelecting = false
    #if os(iOS)
    var zoom: Namespace.ID?
    #endif
    let save: () -> Void
    @State private var hovering = false
    /// Grows with the text size, within what the picture can hold.
    @ScaledMetric(relativeTo: .body) private var scaled = 28.0
    private var badge: Double { min(scaled, 52) }
    /// No pointer to hover with: the button is always there, with room for a finger.
    #if os(macOS)
    private static let touch = false
    #else
    private static let touch = true
    #endif
    @State private var image: PlatformImage?

    var body: some View {
        VStack(spacing: 5) {
            Color.secondary.opacity(0.12)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let image = image ?? Thumbnails.cached(picture.url) {
                        Image(platform: image).resizable().scaledToFill()
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if picture.isVideo {
                        Image(systemName: "play.fill").font(.caption).foregroundStyle(.white).padding(6)
                            .background(.black.opacity(0.55), in: .circle).padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title2)
                            .foregroundStyle(.white, isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                            .background(.black.opacity(0.35), in: .circle).padding(8)
                    } else if hovering || isSaved || Self.touch {
                        Button(action: save) {
                            Image(systemName: isSaved ? "checkmark" : "square.and.arrow.down").font(.system(size: badge * 0.46, weight: .semibold))
                                .foregroundStyle(.white).frame(width: badge, height: badge)
                                .background(.black.opacity(0.6), in: .circle)  // white on green would be too faint
                                .padding(Self.touch ? 8 : 6)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain).disabled(isSaved)
                        .help(isSaved ? "Saved to Photos" : "Save to Photos")
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
                #if os(iOS)
                .modifier(ZoomSource(id: picture.url, zoom: zoom))
                #endif
                .padding(3)
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentColor, lineWidth: 3).opacity(isSelected ? 1 : 0) }
            Text(picture.date, format: .dateTime.hour().minute().second())
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(picture.spokenName)
        .accessibilityValue(isSaved ? Text("Saved to Photos") : Text(verbatim: ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Save to Photos", save)
        .task(id: picture.url) { image = await Thumbnails.load(picture) }
    }
}
