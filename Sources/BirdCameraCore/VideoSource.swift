import AVFoundation

/// Lets a video be watched while it arrives: the player gets what's already on the disk, and waits for the rest.
/// It never talks to the camera itself, so a video is only transferred once.
public final class VideoSource: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public let incoming: Incoming
    public let asset: AVURLAsset
    private let queue = DispatchQueue(label: "be.fgilbert.birdcamera.video", qos: .userInitiated)
    /// Only used on that queue.
    private var requests: [AVAssetResourceLoadingRequest] = []
    private var watching: UUID?

    /// The asset doesn't keep this object: whoever plays it has to.
    public init(_ incoming: Incoming) {
        self.incoming = incoming
        asset = AVURLAsset(url: URL(string: "birdcamera-incoming://video/\(incoming.file.name)")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
        watching = incoming.watch { [weak self] in
            guard let self else { return }
            queue.async { self.serve() }
        }
    }

    deinit { if let watching { incoming.unwatch(watching) } }

    public func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        requests.append(request)
        serve()
        return true
    }

    public func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests.removeAll { $0 === request }
    }

    /// A request ends only with its last byte: the player would take the video to be that short.
    private func serve() {
        requests.removeAll { request in
            guard !request.isCancelled, !request.isFinished else { return true }
            if incoming.state == .abandoned { request.finishLoading(with: URLError(.cancelled)); return true }
            guard let length = incoming.length else { return false }
            if let about = request.contentInformationRequest {
                about.contentType = AVFileType.mp4.rawValue
                about.contentLength = length
                about.isByteRangeAccessSupported = true
            }
            guard let wanted = request.dataRequest else { request.finishLoading(); return true }
            let end = wanted.requestsAllDataToEndOfResource ? length : min(length, wanted.requestedOffset + Int64(wanted.requestedLength))
            while wanted.currentOffset < end, let data = incoming.read(at: wanted.currentOffset, count: Int(min(end - wanted.currentOffset, 1 << 19))) { wanted.respond(with: data) }
            guard wanted.currentOffset >= end else { return false }
            request.finishLoading()
            return true
        }
    }
}
