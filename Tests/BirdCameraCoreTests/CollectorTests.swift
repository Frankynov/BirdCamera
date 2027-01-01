import Foundation
import Testing
@testable import BirdCameraCore

/// A camera in memory, with the real one's habits.
final class FakeCamera: URLProtocol {
    nonisolated(unsafe) static var files: [String: Data] = [:]
    nonisolated(unsafe) static var log: [String] = []
    nonisolated(unsafe) static var deleteCode = 200
    nonisolated(unsafe) static var cut = false
    /// Stops in the middle of these until the name is taken out.
    nonisolated(unsafe) static var held: Set<String> = []
    nonisolated(unsafe) static var tag = "1"
    /// The camera answers with an error for these.
    nonisolated(unsafe) static var broken: Set<String> = []
    /// It hangs up in the middle of these, always at the same place.
    nonisolated(unsafe) static var damaged: Set<String> = []
    nonisolated(unsafe) static var isOff = false
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { stopped = true }
    override func startLoading() {
        let path = request.url!.path, method = request.httpMethod!
        let range = request.value(forHTTPHeaderField: "Range")
        Self.log.append("\(method) \(path)" + (range.map { " \($0)" } ?? ""))
        if Self.isOff { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        var code = 200, body = Data(), length: Int?, headers = ["ETag": Self.tag]
        if path == "/data/photos" || path == "/data/videos" {
            let ext = path.hasSuffix("photos") ? "jpg" : "mp4"
            body = try! JSONEncoder().encode(Self.files.keys.filter { $0.hasSuffix(ext) })
        } else if method == "DELETE" {
            code = Self.deleteCode
            if code == 200 { Self.files[request.url!.lastPathComponent] = nil }
        } else if let file = Self.files[request.url!.lastPathComponent] {
            body = Self.cut ? file.dropLast(20) : file; length = file.count
            if let range, request.value(forHTTPHeaderField: "If-Range") == Self.tag, let start = Int(range.dropFirst(6).dropLast()) {
                code = 206; body = Data(body.dropFirst(start)); length = file.count - start
                headers["Content-Range"] = "bytes \(start)-\(file.count - 1)/\(file.count)"
            }
        } else { code = 404 }
        if method == "GET", Self.broken.contains(request.url!.lastPathComponent) { code = 500; body = Data(); length = 0 }
        let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                       headerFields: headers.merging(["Content-Length": "\(length ?? body.count)"]) { $1 })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let name = request.url!.lastPathComponent
        if method == "GET", Self.held.contains(name) {
            client?.urlProtocol(self, didLoad: Data(body.prefix(body.count / 2)))
            let rest = Data(body.dropFirst(body.count / 2))
            while !stopped, Self.held.contains(name) { RunLoop.current.run(until: .now + 0.01) }
            if stopped { return }
            client?.urlProtocol(self, didLoad: rest)
        } else if method == "GET", Self.damaged.contains(name) {
            let whole = Self.files[name]!.count, here = whole - body.count
            if whole / 2 > here { client?.urlProtocol(self, didLoad: Data(body.prefix(whole / 2 - here))) }
            RunLoop.current.run(until: .now + 0.02)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        } else { client?.urlProtocol(self, didLoad: body) }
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
        FakeCamera.files = [:]; FakeCamera.log = []; FakeCamera.deleteCode = 200; FakeCamera.cut = false; FakeCamera.held = []; FakeCamera.tag = "1"; FakeCamera.broken = []; FakeCamera.damaged = []; FakeCamera.isOff = false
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
        let c = Collector(settleTime: 5), t = PictureName.date(name)! + 2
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
        #expect(stored.count == 1 && stored[0].hasPrefix(".\(name).") && stored[0].hasSuffix(".part") && deletes == 0)  // hidden, to go on from there
        FakeCamera.cut = false
        #expect(try await run() == .init(collected: 1) && stored == [name] && fetched.last == "\(name) bytes=\(photo.count - 20)-")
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

    // MARK: Only what's opened

    func makeOpened() throws -> PictureFolder {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return PictureFolder(url)
    }
    func names(_ folder: PictureFolder) -> [String] { folder.sizes().keys.sorted() }

    @Test func nothingIsFetchedUnlessAskedFor() async throws {
        FakeCamera.files = [name: photo, video: mp4]
        let opened = try makeOpened()
        #expect(try await collector.collect(try await camera.files(), from: camera, into: folder, deleteFromCamera: true, fetching: [], opened: opened) == .init())
        #expect(fetched.isEmpty && deletes == 0 && stored.isEmpty && names(opened).isEmpty)
    }
    @Test func whatIsOpenedIsNeitherCollectedNorDeletedOnTheCamera() async throws {
        FakeCamera.files = [name: photo, video: mp4]
        let opened = try makeOpened(), files = try await camera.files()
        await collector.offer(files, into: folder, deleteFromCamera: true, fetching: [])
        let one = try #require(await collector.want(RemoteFile(kind: .videos, name: video), in: opened))
        let result = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: true, fetching: [], opened: opened)
        #expect(result == .init() && one.state == .finished && one.read(at: 0, count: 5000) == mp4)
        #expect(stored.isEmpty && names(opened) == [video] && fetched == [video] && deletes == 0)
        // And it isn't fetched twice.
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: true, fetching: [], opened: opened)
        #expect(fetched == [video] && deletes == 0 && FakeCamera.files.count == 2)
    }
    @Test func whatIsKeptIsCollectedLikeTheOthers() async throws {
        FakeCamera.files = [name: photo, video: mp4]
        let opened = try makeOpened(), files = try await camera.files()
        try mp4.write(to: opened.url.appending(path: video))
        try folder.adopt(opened.url.appending(path: video))
        #expect(stored == [video] && names(opened) == [video])
        try folder.adopt(opened.url.appending(path: video))  // twice does nothing
        #expect(stored == [video])
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: true, fetching: [], opened: opened)
        #expect(fetched.isEmpty && Array(FakeCamera.files.keys) == [name])
    }
    @Test func whatWasOpenedIsNotFetchedAgainToBeKept() async throws {
        FakeCamera.files = [video: mp4]
        let opened = try makeOpened(), told = Names()
        try mp4.write(to: opened.url.appending(path: video))
        _ = try await collector.collect(try await camera.files(), from: camera, into: folder, deleteFromCamera: true, fetching: nil, opened: opened, onOpened: { await told.add($0.name) })
        #expect(await told.all == [video])
        #expect(fetched.isEmpty && deletes == 0)
    }
    actor Names { var all: [String] = []; func add(_ one: String) { all.append(one) } }
    @Test func aVideoThatIsLeftStopsAndGoesOnLater() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let opened = try makeOpened(), files = try await camera.files(), file = RemoteFile(kind: .videos, name: video), middle = mp4.count / 2
        await collector.offer(files, into: folder, deleteFromCamera: false, fetching: [])
        let one = try #require(await collector.want(file, in: opened))
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [], opened: opened) }
        try await until { one.received == Int64(middle) }
        await collector.leave(file)
        #expect(try await all.value == .init())  // it ends although the camera still holds the video
        #expect(one.state == .arriving && names(opened).filter { !$0.hasPrefix(".") }.isEmpty)
        FakeCamera.held = []
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [], opened: opened)
        #expect(fetched == [video])
        #expect(await collector.want(file, in: opened) === one)
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [], opened: opened)
        #expect(fetched == [video, "\(video) bytes=\(middle)-"] && one.state == .finished && names(opened) == [video])
    }
    @Test func leavingOneThatIsToBeCollectedChangesNothing() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [video]) }
        try await until { !fetched.isEmpty }
        await collector.leave(RemoteFile(kind: .videos, name: video))
        FakeCamera.held = []
        #expect(try await all.value == .init(collected: 1))
        #expect(fetched == [video] && stored == [video])
    }
    @Test func turningItOffStopsTheOthers() async throws {
        FakeCamera.files = [video: mp4, first: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { !fetched.isEmpty }
        await collector.offer(files, into: folder, deleteFromCamera: false, fetching: [])
        #expect(try await all.value == .init())
        #expect(fetched == [video])
    }
    @Test func makingRoomKeepsTheOnlyCopies() async throws {
        FakeCamera.files = [video: mp4, name: photo]
        let files = try await camera.files()
        try await run(delete: false)
        #expect(await collector.release([RemoteFile(kind: .videos, name: video)], in: folder) == [video])
        #expect(stored == [name] && FakeCamera.files.count == 2)
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: true, fetching: [])
        #expect(Array(FakeCamera.files.keys) == [video] && stored == [name])  // the photo was collected, and is only here now
        #expect(await collector.release(files, in: folder) == [])
        #expect(stored == [name])
    }
    @Test func openedOnesAreListedEvenWithoutTheCamera() throws {
        let opened = try makeOpened()
        try mp4.write(to: opened.url.appending(path: video)); try photo.write(to: folder.url.appending(path: name))
        func look(_ files: [RemoteFile], _ coming: Set<String>?) -> [BirdPicture] { folder.days(with: files, opened: opened, coming: coming).flatMap(\.pictures).sorted { $0.name < $1.name } }
        let alone = look([], [])
        #expect(alone.map(\.name) == [name, video] && alone.map(\.isHere) == [true, false] && alone.map(\.isOpened) == [false, true])
        #expect(alone[1].file == opened.url.appending(path: video) && alone[1].url == folder.url.appending(path: video) && alone[1].size == Int64(mp4.count))
        let other = look([RemoteFile(kind: .videos, name: first), RemoteFile(kind: .videos, name: video)], [first])
        #expect(other.count == 3 && other[0].isComing && other[0].file == nil && !other[2].isComing)
    }

    @Test func whoeverWatchesIsToldWhenTheFileCannotBeWritten() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let opened = try makeOpened(), files = try await camera.files()
        await collector.offer(files, into: folder, deleteFromCamera: false, fetching: [])
        let one = try #require(await collector.want(RemoteFile(kind: .videos, name: video), in: opened))
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [], opened: opened) }
        try await until { one.received > 0 }
        opened.removeParts()
        FakeCamera.held = []
        await #expect(throws: (any Error).self) { try await all.value }
        #expect(one.state == .abandoned)
        let again = try #require(await collector.want(RemoteFile(kind: .videos, name: video), in: opened))
        _ = try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false, fetching: [], opened: opened)
        #expect(again.state == .finished && names(opened) == [video])
    }

    // MARK: The queue

    func until(_ condition: () async -> Bool) async throws { for _ in 0..<300 where await !condition() { try await Task.sleep(for: .milliseconds(10)) } }
    var fetched: [String] { FakeCamera.log.filter { $0.hasPrefix("GET /data/") && ($0.contains(".jpg") || $0.contains(".mp4")) }.map { String($0.split(separator: "/").last!) } }
    let first = "2026-12-31-08-00-00.mp4", second = "2026-12-31-08-10-00.mp4"

    @Test func photosComeFirstThenTheNewest() async throws {
        FakeCamera.files = [video: mp4, first: mp4, name: photo, "2026-12-31-07-00-00.jpg": photo]
        try await run(delete: false)
        #expect(fetched == [name, "2026-12-31-07-00-00.jpg", video, first])
    }
    @Test func whatIsOpenedGoesFirstAndTheOtherGoesOnWhereItWas() async throws {
        FakeCamera.files = [first: mp4, second: mp4, video: mp4]; FakeCamera.held = [video]
        let files = try await camera.files(), middle = mp4.count / 2
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { fetched == [video] }
        try await Task.sleep(for: .milliseconds(50))
        let one = try #require(await collector.want(RemoteFile(kind: .videos, name: first), in: folder))
        try await until { one.state == .finished }
        #expect(one.state == .finished && one.read(at: 0, count: 5000) == mp4)
        FakeCamera.held = []
        #expect(try await all.value == .init(collected: 3))
        #expect(fetched == [video, first, "\(video) bytes=\(middle)-", second] && stored == [first, second, video].sorted())
        #expect(try Data(contentsOf: folder.url.appending(path: video)) == mp4)
    }
    @Test func aFileThatChangedIsFetchedFromTheStart() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let stopped = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { !fetched.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        stopped.cancel()
        await #expect(throws: (any Error).self) { try await stopped.value }
        #expect(stored.count == 1 && stored[0].hasPrefix(".\(video).") && stored[0].hasSuffix(".part"))
        let longer = box("ftyp", 4) + box("mdat", 2000) + box("moov", 100)
        FakeCamera.files = [video: longer]; FakeCamera.held = []; FakeCamera.tag = "2"
        #expect(try await run(delete: false) == .init(collected: 1))
        #expect(stored == [video])
        #expect(try Data(contentsOf: folder.url.appending(path: video)) == longer)
    }
    @Test func whatIsDeletedWhileItArrivesLeavesNothing() async throws {
        FakeCamera.files = [video: mp4, first: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { !fetched.isEmpty }
        await collector.forget([RemoteFile(kind: .videos, name: video)])
        #expect(try await all.value == .init(collected: 1))
        #expect(stored == [first])
    }
    @Test func newPicturesJoinTheQueue() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { !fetched.isEmpty }
        FakeCamera.files[name] = photo
        await collector.offer(try await camera.files(), into: folder, deleteFromCamera: false)
        FakeCamera.held = []
        #expect(try await all.value == .init(collected: 2))
        #expect(stored == [name, video])
    }
    @Test func anAbandonedDownloadCannotTouchAnotherOfTheSameFile() throws {
        let file = RemoteFile(kind: .videos, name: video), old = try Incoming(file, in: folder), new = try Incoming(file, in: folder)
        try new.begin(at: 0, length: Int64(mp4.count), tag: nil); try new.append(mp4)
        try old.begin(at: 0, length: Int64(mp4.count), tag: nil); try old.append(mp4.prefix(100))
        #expect(try new.finish(in: folder))
        old.abandon()
        #expect(stored == [video])
        #expect(try Data(contentsOf: folder.url.appending(path: video)) == mp4)
        #expect(new.state == .finished)
    }
    @Test func goingOnWithAnotherFileIsRefused() throws {
        let one = try Incoming(RemoteFile(kind: .videos, name: video), in: folder)
        try one.begin(at: 0, length: 1000, tag: "1"); try one.append(Data(count: 400))
        #expect(throws: CameraError.self) { try one.begin(at: 400, length: 1000, tag: "2") }
        #expect(throws: CameraError.self) { try one.begin(at: 400, length: 900, tag: "1") }
    }
    @Test func oneThatTheCameraCannotGiveDoesNotStopTheOthers() async throws {
        FakeCamera.files = [video: mp4, first: mp4]; FakeCamera.broken = [video]
        for _ in 0..<5 { try await run(delete: false) }
        #expect(stored == [first] && fetched.filter { $0 == video }.count == 3)
    }
    @Test func oneThatAlwaysBreaksOffDoesNotStopTheOthers() async throws {
        FakeCamera.files = [video: mp4, first: mp4, second: mp4]; FakeCamera.damaged = [video]
        for _ in 0..<6 { _ = try? await run(delete: false) }
        #expect(stored == [first, second] && fetched.filter { $0.hasPrefix(video) }.count == 4)
    }
    @Test func nothingIsGivenUpWhileTheCameraIsOff() async throws {
        FakeCamera.files = [video: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        for _ in 0..<2 {  // it goes off in the middle, then doesn't answer for a while
            let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
            try await until { !fetched.isEmpty }
            all.cancel(); _ = try? await all.value
            FakeCamera.isOff = true
            for _ in 0..<5 { await #expect(throws: URLError.self) { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) } }
            FakeCamera.isOff = false
        }
        FakeCamera.held = []
        #expect(try await run(delete: false) == .init(collected: 1))
    }
    @Test func aDiskThatWentAwayForAMomentIsFine() async throws {
        FakeCamera.files = [video: mp4, first: mp4]; FakeCamera.held = [video]
        let files = try await camera.files()
        let all = Task { try await collector.collect(files, from: camera, into: folder, deleteFromCamera: false) }
        try await until { !fetched.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        // What the system does to an open file when its disk goes: nothing can be written to it any more.
        let nothing = open("/dev/null", O_RDONLY)
        for one in Int32(3)..<1024 {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(one, F_GETPATH, &path) == 0, String(cString: path).contains("/\(folder.url.lastPathComponent)/.\(video)") { dup2(nothing, one) }
        }
        close(nothing)
        FakeCamera.held = []
        await #expect(throws: (any Error).self) { try await all.value }
        #expect(try await run(delete: false) == .init(collected: 2))
        #expect(stored == [first, video])
    }
    @Test func onlyWhatIsToComeIsCounted() async throws {
        let old = (10..<30).map { "2026-12-30-08-00-\($0).jpg" }
        FakeCamera.files = Dictionary(uniqueKeysWithValues: old.map { ($0, photo) })
        try await run(delete: false)
        FakeCamera.files[name] = photo; FakeCamera.files["2026-12-29-08-00-00.jpg"] = photo
        let most = Most()
        _ = try await collector.collect(try await camera.files(), from: camera, into: folder, deleteFromCamera: true) { await most.see($0.left) }
        #expect(await most.value == 2 && FakeCamera.files.isEmpty)
    }
    actor Most { var value = 0; func see(_ one: Int) { value = max(value, one) } }
    @Test func goingThroughManyVideosKeepsFewFilesOpen() async throws {
        for n in 10..<50 { #expect(await collector.want(RemoteFile(kind: .videos, name: "2026-12-30-08-00-\(n).mp4"), in: folder) != nil) }
        #expect(stored.count <= 9)
    }
    @Test func aVideoCutShortIsGivenUp() async throws {
        FakeCamera.files = [video: mp4.dropLast(30), first: mp4]
        for _ in 0..<8 { try await run() }
        #expect(stored == [first] && FakeCamera.files.keys.sorted() == [video] && fetched.filter { $0 == video }.count == 4)
    }
    @Test func oneTakenAwayInTheFinderIsFetchedAgain() async throws {
        FakeCamera.files = [name: photo]
        try await run(delete: false)
        try FileManager.default.removeItem(at: folder.url.appending(path: name))
        #expect(await collector.want(RemoteFile(kind: .photos, name: name), in: folder) != nil)
        FakeCamera.broken = [name]  // it can't come now: the only one left isn't deleted
        try await run()
        #expect(deletes == 0 && FakeCamera.files.count == 1)
        FakeCamera.broken = []
        try await run()
        #expect(stored == [name] && FakeCamera.files.isEmpty)
    }
    @Test func whatIsOnlyOnTheCameraIsListedToo() throws {
        try photo.write(to: folder.url.appending(path: name))
        let days = folder.days(with: [RemoteFile(kind: .photos, name: name), RemoteFile(kind: .videos, name: video)])
        #expect(days.count == 1 && days[0].pictures.map(\.name) == [video, name] && days[0].pictures.map(\.isHere) == [false, true])
    }
    @Test func thePreviewIsTheCamerasOwn() async throws {
        FakeCamera.files = ["thumb_2026-12-31-10-00-00.jpg": photo]
        #expect(try await camera.preview(of: RemoteFile(kind: .videos, name: video)) == photo)
        #expect(FakeCamera.log == ["GET /data/videos/thumb_2026-12-31-10-00-00.jpg"])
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
