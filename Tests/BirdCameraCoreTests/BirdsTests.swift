import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import BirdCameraCore

private struct Fake: BirdRecognizer {
    var version: Int
    func birds(in still: CGImage) async throws -> [BirdFinding] { [] }
}

struct BirdsTests {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func eachPictureIsLookedAtOncePerModel() throws {
        var log = BirdLog()
        #expect(log.isDue("a", for: Fake(version: 1)) && log.birds(in: "a") == nil)
        log.record([], in: "a", by: Fake(version: 1))
        log.record([BirdFinding(species: "Great Tit", confidence: 0.9)], in: "b", by: Fake(version: 1))
        #expect(!log.isDue("a", for: Fake(version: 1)) && log.isDue("a", for: Fake(version: 2)) && log.birds(in: "a") == [])
        try log.write(to: file)
        #expect(BirdLog(contentsOf: file) == log)
        log.forgetAll(but: ["b"])
        #expect(log.birds(in: "a") == nil && log.birds(in: "b")?.count == 1)
    }

    @Test func aDamagedLogStartsAgain() throws {
        try Data("{".utf8).write(to: file)
        #expect(BirdLog(contentsOf: file) == BirdLog())
    }

    @Test func aPhotoGivesOneStillAndABrokenOneNone() async throws {
        let context = CGContext(data: nil, width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let jpg = file.appendingPathExtension("jpg"), target = CGImageDestinationCreateWithURL(jpg as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(target))
        let stills = await BirdPicture(url: jpg, date: .now).stills()
        #expect(stills.count == 1 && stills.first?.width == 960 && stills.first?.height == 540)
        try Data([1, 2, 3]).write(to: jpg)
        #expect(await BirdPicture(url: jpg, date: .now).stills().isEmpty)
    }

    /// BIRD_CLIP=<an mp4 from the camera> swift test
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIRD_CLIP"] != nil)) func aVideoGivesSeveralStills() async {
        let clip = URL(filePath: ProcessInfo.processInfo.environment["BIRD_CLIP"]!)
        #expect(await BirdPicture(url: clip, date: .now).stills().count == 5)
    }
}
