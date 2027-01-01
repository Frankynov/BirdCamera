import AVFoundation
import Foundation
import ImageIO

// Groundwork for recognising the birds. The app doesn't use it yet: what's missing is a recogniser.
//
// Tried on real videos in January 2027: Apple's own classifier (VNClassifyImageRequest) misses nearly every bird, as the
// background fills the picture. Looking only at what differs from the usual background helps, but not enough.
// It will take a model made for birds.

public struct BirdFinding: Codable, Equatable, Sendable {
    /// Nil for a bird that couldn't be named.
    public var species: String?
    public var confidence: Float
    public init(species: String?, confidence: Float) { self.species = species; self.confidence = confidence }
}

public protocol BirdRecognizer: Sendable {
    /// Raised with each better model: what an earlier one has looked at is looked at again.
    var version: Int { get }
    func birds(in still: CGImage) async throws -> [BirdFinding]
}

/// What was found in each picture, by file name, so that each is looked at only once.
public struct BirdLog: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable { var version: Int; var birds: [BirdFinding] }
    private var entries: [String: Entry] = [:]
    public init() {}

    /// Nil if it hasn't been looked at; empty if there was no bird.
    public func birds(in name: String) -> [BirdFinding]? { entries[name]?.birds }
    public func isDue(_ name: String, for recognizer: some BirdRecognizer) -> Bool { (entries[name]?.version ?? .min) < recognizer.version }
    public mutating func record(_ birds: [BirdFinding], in name: String, by recognizer: some BirdRecognizer) { entries[name] = Entry(version: recognizer.version, birds: birds) }
    public mutating func forgetAll(but names: Set<String>) { entries = entries.filter { names.contains($0.key) } }

    /// An empty log if there's none yet or it can't be read: it can always be made again from the pictures.
    public init(contentsOf url: URL) { self = (try? JSONDecoder().decode(BirdLog.self, from: Data(contentsOf: url))) ?? BirdLog() }
    public func write(to url: URL) throws { try JSONEncoder().encode(self).write(to: url, options: .atomic) }
}

extension BirdPicture {
    /// What to show a recogniser: the photo, or moments of the video. More of them at the start, as the bird sets off the
    /// recording and has often left after a few seconds.
    public func stills(maxSide: Int = 960) async -> [CGImage] {
        guard isVideo else {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide] as CFDictionary
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }.map { [$0] } ?? []
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        var stills: [CGImage] = []
        for second in [0.5, 2, 4, 7, 11] {
            if let still = try? await generator.image(at: CMTime(seconds: second, preferredTimescale: 600)).image { stills.append(still) }
        }
        return stills
    }
}
