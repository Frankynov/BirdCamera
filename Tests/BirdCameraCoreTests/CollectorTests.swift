import Foundation
import Testing
@testable import BirdCameraCore

/// A camera in memory, with the real one's habits.
final class FakeCamera: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    nonisolated(unsafe) static var log: [String] = []
    nonisolated(unsafe) static var deleteCode = 200
    nonisolated(unsafe) static var cut = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path, method = request.httpMethod!
        Self.log.append("\(method) \(path)")
        var code = 200, body = Data(), length: Int?
        if path == "/data/photos" || path == "/data/videos" {
            let ext = path.hasSuffix("photos") ? "jpg" : "mp4"
            body = try! JSONEncoder().encode(Self.files.keys.filter { $0.hasSuffix(ext) })
        } else if method == "DELETE" {
            code = Self.deleteCode
            if code == 200 { Self.files[request.url!.lastPathComponent] = nil }
        } else if let file = Self.files[request.url!.lastPathComponent] {
            body = Self.cut ? file.dropLast(20) : file; length = file.count
        } else { code = 404 }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(length ?? body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct CollectorTests {
    let name = "2026-12-31-09-26-36.jpg", video = "2026-12-31-10-00-00.mp4"
    let photo = Data([0xFF, 0xD8]) + Data(repeating: 7, count: 50_000) + Data([0xFF, 0xD9])
    let folder: PictureFolder, camera: CameraClient, collector = Collector(settleTime: 0)

    init() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folder = PictureFolder(url)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeCamera.self]
        camera = try CameraClient(address: "camera.test", configuration: configuration)
        FakeCamera.files = [:]; FakeCamera.log = []; FakeCamera.deleteCode = 200; FakeCamera.cut = false
    }
    func box(_ kind: String, _ size: Int) -> Data {
        withUnsafeBytes(of: UInt32(size + 8).bigEndian) { Data($0) } + Data(kind.utf8) + Data(repeating: 1, count: size)
    }
    var mp4: Data { box("ftyp", 4) + box("mdat", 900) + box("moov", 100) }
    var stored: [String] { try! FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() }
    var deletes: Int { FakeCamera.log.filter { $0.hasPrefix("DELETE") }.count }
    @discardableResult func run(delete: Bool = true, _ c: Collector? = nil, now: Date = .now) async throws -> Collector.Result {
        try await (c ?? collector).collect(try await camera.files(), from: camera, into: folder, deleteFromCamera: delete, now: now)
    }

    @Test func movesPhotosAndVideos() async throws {
        FakeCamera.files = [name: photo, video: mp4]
        #expect(try await run() == .init(collected: 2))
        #expect(stored == [name, video] && FakeCamera.files.isEmpty)
        #expect(try Data(contentsOf: folder.url.appending(path: name)) == photo)
    }
    @Test func keepingDownloadsOnlyOnce() async throws {
        FakeCamera.files = [name: photo]
        for _ in 0..<3 { try await run(delete: false) }
        #expect(FakeCamera.log.filter { $0 == "GET /data/photos/\(name)" }.count == 1 && deletes == 0)
    }
    @Test func keptPicturesAreNotFetchedAgainAfterRelaunch() async throws {
        FakeCamera.files = [name: photo]
        for _ in 0..<2 { try await run(delete: false, Collector(settleTime: 0)) }
        #expect(FakeCamera.log.filter { $0 == "GET /data/photos/\(name)" }.count == 1 && stored == [name])
    }
    @Test func waitsForNewFilesToSettle() async throws {
        FakeCamera.files = [name: photo]
        let c = Collector(settleTime: 5), t = Date.now
        #expect(try await run(c, now: t) == .init(waiting: 1))
        #expect(FakeCamera.log.count == 2 && stored.isEmpty)
        #expect(try await run(c, now: t + 6) == .init(collected: 1))
    }
    @Test func unfinishedFilesStay() async throws {
        FakeCamera.files = [name: photo.dropLast(2), video: mp4.dropLast(5)]
        #expect(try await run() == .init(waiting: 2))
        #expect(stored.isEmpty && deletes == 0)
    }
    @Test func cutTransferDeletesNothing() async throws {
        FakeCamera.files = [name: photo]; FakeCamera.cut = true
        await #expect(throws: (any Error).self) { try await run() }
        #expect(stored.isEmpty && deletes == 0)
    }
    @Test func sameNameOtherPictureKeepsBoth() async throws {
        try Data("other".utf8).write(to: folder.url.appending(path: name))
        FakeCamera.files = [name: photo]
        try await run()
        #expect(stored == [name, "2026-12-31-09-26-36_2.jpg"])
    }
    @Test func alreadyCollectedIsNotDuplicated() async throws {
        try photo.write(to: folder.url.appending(path: name))
        FakeCamera.files = [name: photo]
        try await run()
        #expect(stored == [name] && FakeCamera.files.isEmpty)
    }
    @Test func refusedDeleteStopsAfterThreeTries() async throws {
        FakeCamera.files = [name: photo]; FakeCamera.deleteCode = 500
        for _ in 0..<6 { try await run() }
        #expect(deletes == 3 && stored == [name])
    }
    @Test func missingFolderDeletesNothing() async throws {
        FakeCamera.files = [name: photo]
        let files = try await camera.files()
        await #expect(throws: CollectError.self) {
            try await collector.collect(files, from: camera, into: PictureFolder(URL(filePath: "/Volumes/NoSuchNAS/Birds")), deleteFromCamera: true)
        }
        #expect(deletes == 0)
    }
    @Test func nothingIsAskedAboutPicturesAlreadyHere() async throws {
        FakeCamera.files = [name: photo]
        let files = try await camera.files()
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false)
        FakeCamera.log = []
        #expect(try await Collector(settleTime: 5).collect(files, from: camera, into: folder, deleteFromCamera: false) == .init())
        #expect(FakeCamera.log.isEmpty)
    }
    @Test func scansTheHomeNetworkOnly() {
        let home = NetworkScan.hosts(around: 0xC0A8_028D, mask: 0xFFFF_FF00)
        #expect(home.count == 254 && home.first == "192.168.2.1" && home.last == "192.168.2.254")
        #expect(NetworkScan.hosts(around: 0xC0A8_028D, mask: 0xFFFF_FC00).count == 1022)
        #expect(NetworkScan.hosts(around: 0x0A01_0203, mask: 0xFF00_0000).last == "10.1.2.254")
        #expect(NetworkScan.hosts(around: 0xA9FE_0102, mask: 0xFFFF_0000).isEmpty)
        #expect(NetworkScan.hosts(around: 0xC0A8_0001, mask: 0xFFFF_FFFF).isEmpty)
    }
    @Test func aNameCountsOnlyIfItLeadsToTheCamera() {
        #expect(NetworkScan.localName(of: "127.0.0.1", among: ["localhost"]) == "localhost")
        #expect(NetworkScan.localName(of: "192.168.2.9", among: ["localhost"]) == nil)
    }
    @Test func aPictureTakenByAnotherDeviceIsSkipped() async throws {
        FakeCamera.files = [name: photo, "2026-12-31-09-30-00.jpg": photo]
        let files = try await camera.files()
        FakeCamera.files[name] = nil
        #expect(try await collector.collect(files, from: camera, into: folder, deleteFromCamera: true) == .init(collected: 1))
        #expect(stored == ["2026-12-31-09-30-00.jpg"])
    }
    @Test func strangeNamesAreIgnored() async throws {
        FakeCamera.files = ["../evil.jpg": photo, "x.jpg": photo]
        #expect(try await camera.files().isEmpty)
    }
    @Test func daysAreNewestFirst() throws {
        for n in ["2026-12-30-08-00-00.jpg", name, "2026-12-31-12-00-00_2.jpg", "notes.txt"] { try photo.write(to: folder.url.appending(path: n)) }
        let days = folder.days()
        #expect(days.map(\.pictures.count) == [2, 1] && days[0].pictures[0].url.lastPathComponent == "2026-12-31-12-00-00_2.jpg")
    }
    @Test func namesAreInUTC() {
        #expect(PictureName.date(name) == Date(timeIntervalSince1970: 1_798_709_196))
    }
    @Test func settingsKeepTheCamerasShape() throws {
        let sent = #"{"rotation": true, "exposure": {"mode": "auto", "iso": 0, "shutter_speed": 0}, "sensitivity": "default", "timelapse": {"active": false, "interval": 30}}"#
        var s = try JSONDecoder().decode(CameraSettings.self, from: Data(sent.utf8))
        #expect(s == CameraSettings(rotation: true) && !s.isManual)
        s.isManual = true; s.shutterFraction = 500
        #expect(s.exposure == .init(mode: "off", iso: 100, shutterSpeed: 2000) && s.shutterFraction == 500)
        s.exposure.shutterSpeed = 1950
        #expect(s.shutterFraction == 500)
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        #expect(Set(json.keys) == ["rotation", "exposure", "sensitivity", "timelapse"] && (json["exposure"] as? [String: Any])?["shutter_speed"] as? Int == 1950)
        s.isManual = false
        #expect(s.exposure == .init(mode: "auto", iso: 0, shutterSpeed: 0))
    }
    @Test func oldStoredModesAreUnderstood() {
        #expect(CaptureMode(stored: "photos") == .photo && CaptureMode(stored: "videos") == .video && CaptureMode(stored: "timelapse") == .timelapse && CaptureMode(stored: "") == nil)
    }
    @Test func bootIsToldFromStop() throws {
        #expect(CaptureSession(mode: "inactive", timeStarted: nil).hasJustBooted)
        #expect(!CaptureSession(mode: "inactive", timeStarted: 5).hasJustBooted)
    }

    @Test func arrowKeysFollowTheRowsOfEachDay() {
        let u = (0..<6).map { URL(filePath: "/p/\($0)") }
        func day(_ n: Double, _ urls: ArraySlice<URL>) -> PictureDay {
            PictureDay(day: Date(timeIntervalSince1970: n), pictures: urls.map { BirdPicture(url: $0, date: .now) })
        }
        let days = [day(2, u[0..<4]), day(1, u[4..<6])]  // rows of 3: 0 1 2 / 3 / 4 5
        #expect(GridMove.right.from(nil, in: days, columns: 3) == u[0])
        #expect(GridMove.down.from(u[2], in: days, columns: 3) == u[3])
        #expect(GridMove.down.from(u[3], in: days, columns: 3) == u[4])
        #expect(GridMove.up.from(u[5], in: days, columns: 3) == u[3])
        #expect(GridMove.left.from(u[4], in: days, columns: 3) == u[3])
        #expect(GridMove.right.from(u[5], in: days, columns: 3) == u[5])
        #expect(GridMove.up.from(nil, in: [], columns: 0) == nil)
    }

    @Test func deletingLaterDoesNotFetchAgain() async throws {
        FakeCamera.files = [name: photo]
        try await run(delete: false)
        try await run(delete: true, Collector(settleTime: 0))
        #expect(FakeCamera.log.filter { $0 == "GET /data/photos/\(name)" }.count == 1 && FakeCamera.files.isEmpty && stored == [name])
    }
    @Test func sizeWithoutTheFile() async throws {
        FakeCamera.files = [name: photo]
        #expect(try await camera.size(of: RemoteFile(kind: .photos, name: name)) == Int64(photo.count))
        #expect(FakeCamera.log == ["HEAD /data/photos/\(name)"])
    }
    @Test func emptyingTheCardKeepsWhatIsNotHere() async throws {
        let other = "2026-12-31-11-00-00.jpg", unwanted = "2026-12-31-12-00-00.jpg", shorter = "2026-12-31-13-00-00.jpg"
        FakeCamera.files = [name: photo]
        try await run(delete: false)
        try Data([1, 2, 3]).write(to: folder.url.appending(path: shorter))
        FakeCamera.files = [name: photo, other: photo, unwanted: photo, shorter: photo]
        let kept = try await Collector.delete(try await camera.files(), from: camera, copiesIn: folder, unwanted: [unwanted])
        #expect(kept == 2 && FakeCamera.files.keys.sorted() == [other, shorter] && stored == [name, shorter])
    }
}
