import AVFoundation
import BirdCameraCore
import SwiftUI
import UniformTypeIdentifiers

/// The small pictures. The camera's own (320 × 180) show at once; a sharper one is made from the original once it's here.
/// Both are kept on disk, so nothing is asked or made twice.
@MainActor enum Thumbnails {
    private static let cache: NSCache<NSString, PlatformImage> = { let c = NSCache<NSString, PlatformImage>(); c.totalCostLimit = 120 << 20; return c }()
    static let folder: URL = {
        let url = URL.cachesDirectory.appending(path: "Thumbnails", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    /// The camera answers three at a time without slowing down, and this device draws three.
    private static let asking = Gate(3), making = Gate(3)

    private static func file(_ name: String, sharp: Bool) -> URL { folder.appending(path: (sharp ? "sharp-" : "small-") + name + (name.hasSuffix(".jpg") ? "" : ".jpg")) }
    private static func file(_ picture: BirdPicture, sharp: Bool) -> URL { file(picture.name, sharp: sharp) }

    /// The best one that's ready.
    static func cached(_ picture: BirdPicture) -> PlatformImage? { ready(picture, sharp: true) ?? ready(picture, sharp: false) }
    private static func ready(_ picture: BirdPicture, sharp: Bool) -> PlatformImage? { cache.object(forKey: file(picture, sharp: sharp).lastPathComponent as NSString) }

    static func load(_ picture: BirdPicture, from camera: CameraClient?) async -> PlatformImage? {
        if let image = await sharp(picture) { return image }
        return await small(picture, from: camera)
    }

    private static func small(_ picture: BirdPicture, from camera: CameraClient?) async -> PlatformImage? {
        if let image = ready(picture, sharp: false) { return image }
        let file = file(picture, sharp: false)
        if let image = await decode(file) { return keep(image, as: file) }
        guard picture.file == nil, let camera else { return nil }
        for _ in 0..<4 {
            guard await asking.enter() else { return nil }
            defer { asking.leave() }
            do {
                let data = try await camera.preview(of: picture.remote)
                // The camera may still be writing it. Half a picture would stay here for good.
                guard data.starts(with: [0xFF, 0xD8]), data.suffix(2) == Data([0xFF, 0xD9]), let image = await decode(data) else { try? await Task.sleep(for: .seconds(2)); continue }
                try? data.write(to: file, options: .atomic)
                return keep(image, as: file)
            } catch is CameraError { return nil } catch { try? await Task.sleep(for: .seconds(2)) }
            if Task.isCancelled { return nil }
        }
        return nil
    }

    private static func sharp(_ picture: BirdPicture) async -> PlatformImage? {
        if let image = ready(picture, sharp: true) { return image }
        let file = file(picture, sharp: true)
        if let image = await decode(file) { return keep(image, as: file) }
        guard let url = picture.file, await making.enter() else { return nil }
        defer { making.leave() }
        let isVideo = picture.isVideo
        let made: CGImage? = await Task.detached(priority: .userInitiated) {
            var image: CGImage?
            if isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.maximumSize = CGSize(width: 520, height: 520)
                // When something moved: the camera keeps the 5 seconds before. Also the moment its own small picture shows.
                image = try? await generator.image(at: CMTime(seconds: 5, preferredTimescale: 600)).image
            } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                image = reduce(source)
            }
            let data = NSMutableData()
            if let image, let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                if CGImageDestinationFinalize(out) { try? data.write(to: file, options: .atomic) }
            }
            return image
        }.value
        return made.map { keep($0, as: file) }
    }

    private nonisolated static func reduce(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 520,
        ] as CFDictionary)
    }
    private static func decode(_ file: URL) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { CGImageSourceCreateWithURL(file as CFURL, nil).flatMap(reduce) }.value
    }
    private static func decode(_ data: Data) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { CGImageSourceCreateWithData(data as CFData, nil).flatMap(reduce) }.value
    }

    @discardableResult private static func keep(_ small: CGImage, as file: URL) -> PlatformImage {
        #if os(macOS)
        let image = NSImage(cgImage: small, size: .zero)
        #else
        let image = UIImage(cgImage: small)
        #endif
        cache.setObject(image, forKey: file.lastPathComponent as NSString, cost: small.bytesPerRow * small.height)
        return image
    }

    /// The ones nobody has scrolled to yet, one after the other.
    static func prepare(_ pictures: [BirdPicture], from camera: CameraClient) async {
        for picture in pictures where picture.file == nil && cached(picture) == nil {
            if Task.isCancelled { return }
            if !FileManager.default.fileExists(atPath: file(picture, sharp: false).path) { _ = await small(picture, from: camera) }
        }
    }

    static func clear() {
        cache.removeAllObjects()
        for name in PictureFolder(folder).sizes().keys { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    static func forget(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(at: file(name, sharp: true)) }
    }
}

/// Lets a few through at a time, in the order they came. Those that give up leave the line.
@MainActor final class Gate {
    private var free: Int
    private var line: [(id: UUID, go: CheckedContinuation<Bool, Never>)] = []
    init(_ places: Int) { free = places }

    /// False if the task was cancelled meanwhile.
    func enter() async -> Bool {
        if Task.isCancelled { return false }
        if free > 0 { free -= 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { line.append((id, $0)) }
        } onCancel: {
            Task { @MainActor in
                guard let place = self.line.firstIndex(where: { $0.id == id }) else { return }
                self.line.remove(at: place).go.resume(returning: false)
            }
        }
    }

    func leave() { if line.isEmpty { free += 1 } else { line.removeFirst().go.resume(returning: true) } }
}

extension BirdPicture {
    var spokenName: String { "\(isVideo ? "Video" : "Photo"), \(date.formatted())" }
    /// On the camera, whether or not it still is.
    var remote: RemoteFile { RemoteFile(kind: isVideo ? .videos : .photos, name: name) }
}

/// A small picture that gets sharper once the original is here.
struct SmallPicture: View {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    @State private var image: PlatformImage?

    private struct Wish: Equatable { let picture: BirdPicture; let isOnline: Bool }

    var body: some View {
        Color.secondary.opacity(0.12)
            .overlay { if let image = image ?? Thumbnails.cached(picture) { Image(platform: image).resizable().scaledToFill() } }
            .clipped()
            .task(id: Wish(picture: picture, isOnline: picture.file != nil || model.link == .online)) {
                if let better = await Thumbnails.load(picture, from: model.camera), !Task.isCancelled { image = better }
            }
    }
}

/// Still on the camera, waiting, on its way with its progress, or opened and not kept.
struct ArrivalBadge: View {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    var size = 22.0

    var body: some View {
        if !picture.isHere {
            ZStack {
                if model.transfers.file == picture.remote { Ring(transfers: model.transfers) }
                else { Image(systemName: picture.isOpened ? "eye" : picture.isComing ? "arrow.down" : "sdcard").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white) }
            }
            .frame(width: size, height: size).background(.black.opacity(0.55), in: .circle)
            .help(picture.isOpened ? "Opened, not kept" : picture.isComing ? "Waiting to be downloaded" : "On the camera")
        }
    }

    /// Alone in following the progress, which changes ten times a second.
    private struct Ring: View {
        let transfers: Transfers
        var body: some View {
            Circle().stroke(.white.opacity(0.3), lineWidth: 2.5).padding(4)
                .overlay { Circle().trim(from: 0, to: max(0.03, transfers.fraction)).stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)).padding(4) }
        }
    }
}

struct PictureTile: View {
    let picture: BirdPicture
    let isSelected: Bool
    let isSaved: Bool
    var isSelecting = false
    #if os(iOS)
    let anchors: PictureAnchors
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

    var body: some View {
        VStack(spacing: 5) {
            SmallPicture(picture: picture)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomLeading) { ArrivalBadge(picture: picture).padding(6) }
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
                .modifier(PictureAnchor(url: picture.url, anchors: anchors))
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
        .accessibilityValue(picture.state(isSaved: isSaved))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Save to Photos", save)
    }
}

extension BirdPicture {
    func state(isSaved: Bool) -> Text { isSaved ? Text("Saved to Photos") : isHere ? Text(verbatim: "") : Text(isOpened ? "Opened, not kept" : isComing ? "Waiting to be downloaded" : "On the camera") }
}
