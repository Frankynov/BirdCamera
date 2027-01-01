import Foundation
import Network
import Testing
@testable import BirdCameraCore

/// Something else on the network pretending to be the camera, over a real connection.
final class RogueServer: @unchecked Sendable {
    let listener = try! NWListener(using: .tcp, on: .any)
    private let lock = NSLock(); private var seen: [String] = []
    var requests: [String] { lock.withLock { seen } }

    init(answer: @escaping @Sendable (NWConnection) -> Void) async {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 9000) { data, _, _, _ in
                if let self, let data { self.lock.withLock { self.seen.append(String(decoding: data, as: UTF8.self)) } }
                answer(connection)
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
    }
    deinit { listener.cancel() }
    var address: String { "127.0.0.1:\(listener.port!.rawValue)" }
}

@Suite struct RogueCameraTests {
    @Test func aRedirectIsNotFollowed() async throws {
        let victim = await RogueServer { $0.cancel() }, target = victim.address
        let rogue = await RogueServer { connection in
            connection.send(content: Data("HTTP/1.1 307 Go\r\nLocation: http://\(target)/admin\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), isComplete: true, completion: .idempotent)
        }
        let camera = try CameraClient(address: rogue.address)
        await #expect(throws: CameraError.self) { try await camera.captureSession() }
        await #expect(throws: CameraError.self) { try await camera.start(.photo) }
        #expect(rogue.requests.count == 2)
        #expect(victim.requests.isEmpty)
    }

    @Test(arguments: [true, false]) func aFloodIsCutShort(announced: Bool) async throws {
        let rogue = await RogueServer { connection in
            let length = announced ? "Content-Length: 900000000\r\n" : ""
            @Sendable func more() {
                connection.send(content: Data(repeating: 65, count: 1 << 20), completion: .contentProcessed { if $0 == nil { more() } })
            }
            connection.send(content: Data("HTTP/1.1 200 OK\r\n\(length)\r\n".utf8), completion: .contentProcessed { _ in more() })
        }
        let camera = try CameraClient(address: rogue.address)
        await #expect { try await camera.captureSession() } throws: { if case CameraError.tooLarge = $0 { true } else { false } }
    }

    @Test func aPlantedLinkIsNotWrittenThrough() throws {
        let files = FileManager.default, base = files.temporaryDirectory.appending(path: UUID().uuidString)
        let shared = base.appending(path: "shared"), precious = base.appending(path: "precious.txt"), name = "2026-12-31-09-26-36.jpg"
        try files.createDirectory(at: shared, withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: precious)
        try files.createSymbolicLink(at: shared.appending(path: ".\(name).part"), withDestinationURL: precious)
        let bird = Data([0xFF, 0xD8, 1, 2, 0xFF, 0xD9]), one = try Incoming(RemoteFile(kind: .photos, name: name), in: PictureFolder(shared))
        try one.begin(at: 0, length: nil, tag: nil)
        try one.append(bird)
        #expect(try one.finish(in: PictureFolder(shared)))
        #expect(try Data(contentsOf: precious) == Data("keep me".utf8))
        #expect(try Data(contentsOf: shared.appending(path: name)) == bird)
    }

    @Test func onlyPlainNamesAreAccepted() {
        for name in ["../2026-12-31-09-26-36.jpg", "2026-12-31-09-26-36.jpg/..", "2026-12-31-09-26-36.app", "٢٠٢٦-12-31-09-26-36.jpg", "2026-12-31-09-26-36.jpg\n"] {
            #expect(!PictureName.isFromCamera(name))
        }
    }
}
