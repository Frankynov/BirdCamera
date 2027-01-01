import AVFoundation
import BirdCameraCore
import SwiftUI

/// One player for the whole viewer: making one for each page costs frames while swiping.
@MainActor @Observable final class Playback {
    @ObservationIgnored let player = AVPlayer()
    /// The video it holds.
    private(set) var url: URL?
    /// What the person asked for: the button doesn't flicker while a finger holds the bar, or while the video waits for more.
    private(set) var isPlaying = false
    private(set) var isWaiting = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    /// How far it can be played, while it's still arriving.
    private(set) var available = 0.0
    private(set) var isScrubbing = false
    @ObservationIgnored private var source: VideoSource?
    @ObservationIgnored private var goal: Double?
    @ObservationIgnored private var seeker: Task<Void, Never>?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var ticks: Any?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var ending: (any NSObjectProtocol)?
    @ObservationIgnored private var returning: (any NSObjectProtocol)?

    init() {
        // The camera has no microphone: its videos must not stop the music that's playing.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        player.actionAtItemEnd = .pause
        ticks = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] now in
            MainActor.assumeIsolated { self?.tick(now.seconds) }
        }
        status = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let waits = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in if self?.isWaiting != waits { self?.isWaiting = waits } }
        }
        ending = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated { if let self, item === self.player.currentItem { self.time = self.duration; self.isPlaying = false } }
        }
        // The system stops it when the app leaves the screen, without a word.
        returning = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isPlaying, !self.isScrubbing, self.seeker == nil { self.player.play() } }
        }
    }

    isolated deinit {
        if let ticks { player.removeTimeObserver(ticks) }
        for one in [ending, returning] { if let one { NotificationCenter.default.removeObserver(one) } }
    }

    /// Nothing happens if it's open already: a video watched while it arrives goes on once it's here. Unless it has
    /// failed: the system gives up after two minutes without a single byte.
    func open(_ url: URL, file: URL? = nil, source: VideoSource? = nil, plays: Bool) {
        guard url != self.url || player.currentItem?.status == .failed else { return }
        close()
        self.url = url
        self.source = source
        let asset = source?.asset ?? AVURLAsset(url: file ?? url)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        opening = Task {
            // Not from the time observer, which says nothing before the first play.
            guard let length = try? await asset.load(.duration).seconds, !Task.isCancelled, length.isFinite else { return }
            duration = length
            while let incoming = source?.incoming, incoming.state == .arriving {
                available = length * Double(incoming.received) / Double(max(incoming.length ?? 1, 1))
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
            }
            available = length
        }
        if plays { play() }
    }

    func close() {
        opening?.cancel()
        goal = nil
        url = nil; source = nil
        isPlaying = false; isScrubbing = false
        time = 0; duration = 0; available = 0
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func tick(_ now: Double) {
        guard !isScrubbing, seeker == nil, now.isFinite, url != nil else { return }  // the finger, or the seek it asked for, decides
        time = duration > 0 ? min(now, duration) : now
    }

    private var isAtEnd: Bool { duration > 0 && time >= duration - 0.05 }
    func toggle() { isPlaying ? pause() : play() }
    func pause() { isPlaying = false; player.pause() }
    func play() {
        guard url != nil else { return }
        if isAtEnd { move(to: 0) }
        isPlaying = true
        if seeker == nil { player.play() }  // otherwise when the seek has arrived
    }

    func beginScrubbing() { isScrubbing = true; player.pause() }
    func scrub(to seconds: Double) { move(to: seconds) }
    func endScrubbing() {
        isScrubbing = false
        if isAtEnd { isPlaying = false }  // let go at the end: stay there
        if isPlaying, seeker == nil { player.play() }
    }

    /// The last place that can be shown.
    var reach: Double { available < duration ? max(0, available - 0.5) : duration }

    /// One seek at a time: while one is on its way, only the newest wish is kept. Interrupting each one with the next
    /// shows far fewer pictures.
    private func move(to seconds: Double) {
        let wanted = min(max(seconds, 0), reach)
        guard wanted != time || seeker != nil else { return }
        time = wanted
        goal = wanted
        guard seeker == nil else { return }
        seeker = Task {
            while let next = goal {
                goal = nil
                _ = await player.seek(to: CMTime(seconds: next, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            seeker = nil
            if isPlaying, !isScrubbing { player.play() }
        }
    }
}

struct PlaybackBar: View {
    let playback: Playback

    var body: some View {
        HStack(spacing: 10) {
            Button { playback.toggle() } label: {
                Label(playback.isPlaying ? "Pause" : "Play", systemImage: playback.isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly).font(.title3).contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Text(Self.clock(playback.time)).accessibilityHidden(true)
            Scrubber(playback: playback, time: playback.time, available: playback.available, duration: playback.duration)
            Text(Self.clock(playback.duration)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .font(.footnote).monospacedDigit()
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.leading, 6).padding(.trailing, 18)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 480).padding(.horizontal, 20)
    }

    private static func clock(_ seconds: Double) -> String { Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond)) }
}

/// The whole bar is the handle: it can be taken anywhere, moves by as much as the finger does, and never vibrates.
/// The system's slider taps the finger at each end, and springs when its value changes while it's held.
private struct Scrubber: UIViewRepresentable {
    let playback: Playback
    let time: Double, available: Double, duration: Double

    func makeUIView(context: Context) -> ScrubberControl { ScrubberControl(playback) }
    func updateUIView(_ bar: ScrubberControl, context: Context) { bar.show(time, available: available, of: duration) }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ScrubberControl, context: Context) -> CGSize? { CGSize(width: proposal.width ?? 200, height: 44) }
}

private final class ScrubberControl: UIControl {
    private let playback: Playback
    private let track = UIView(), arrived = UIView(), played = UIView()
    private var startX = 0.0, startTime = 0.0, time = 0.0, available = 0.0, duration = 0.0

    init(_ playback: Playback) {
        self.playback = playback
        super.init(frame: .zero)
        track.backgroundColor = .quaternaryLabel
        arrived.backgroundColor = .tertiaryLabel
        played.backgroundColor = .label
        for part in [track, arrived, played] { part.isUserInteractionEnabled = false; part.layer.cornerCurve = .continuous; addSubview(part) }
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = "Position"
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ time: Double, available: Double, of duration: Double) {
        guard time != self.time || available != self.available || duration != self.duration else { return }
        self.time = time; self.available = available; self.duration = duration
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = isTracking ? 12.0 : 7.0, top = (bounds.height - height) / 2
        func width(_ seconds: Double) -> Double { duration > 0 ? bounds.width * min(seconds / duration, 1) : 0 }
        track.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
        arrived.frame = CGRect(x: 0, y: top, width: width(available), height: height)
        played.frame = CGRect(x: 0, y: top, width: width(time), height: height)
        for part in [track, arrived, played] { part.layer.cornerRadius = min(height, part.frame.width) / 2 }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -12, dy: -4).contains(point) }

    /// Nothing else may take the finger away from the bar.
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool { gesture.view === self || !(gesture is UIPanGestureRecognizer) }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard duration > 0 else { return false }
        startX = touch.location(in: self).x
        startTime = time
        playback.beginScrubbing()
        grow()
        return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let x = touch.location(in: self).x, asked = startTime + (x - startX) / bounds.width * duration, wanted = min(max(asked, 0), playback.reach)
        if asked != wanted { startX = x; startTime = wanted }  // past an end: coming back answers at once
        playback.scrub(to: wanted)
        return true
    }
    override func endTracking(_ touch: UITouch?, with event: UIEvent?) { finish() }
    override func cancelTracking(with event: UIEvent?) { finish() }
    private func finish() { playback.endScrubbing(); DispatchQueue.main.async { self.grow() } }
    private func grow() { setNeedsLayout(); UIView.animate(withDuration: 0.2) { self.layoutIfNeeded() } }

    override var accessibilityValue: String? { get { "\(Int(time)) of \(Int(duration)) seconds" } set {} }
    override func accessibilityIncrement() { playback.scrub(to: time + 1) }
    override func accessibilityDecrement() { playback.scrub(to: time - 1) }
}
