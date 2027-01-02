import BirdCameraCore
import SwiftUI

/// What's on its way from the camera. Apart from the model, as it changes ten times a second.
@MainActor @Observable final class Transfers {
    private(set) var file: RemoteFile?
    private(set) var fraction = 0.0
    private(set) var received: Int64 = 0
    private(set) var length: Int64?
    private(set) var finished = 0
    private(set) var total = 0
    @ObservationIgnored private var heard = Date.distantPast
    /// One is on its way, and something of it came in during the last few seconds.
    var isMoving: Bool { file != nil && heard.timeIntervalSinceNow > -8 }

    func update(_ now: Collector.Progress) {
        if file != now.file { file = now.file }
        fraction = now.fraction
        received = now.received
        if length != now.length { length = now.length }
        heard = .now
        let all = finished + now.left
        if total != all { total = all }
    }
    func finishedOne() { finished += 1 }
    func end() { file = nil; fraction = 0; finished = 0; total = 0 }

    /// "6 of 18.6 MB"
    var sizeText: String? {
        guard let length else { return nil }
        let style = ByteCountFormatStyle(style: .file, allowedUnits: .mb), digits = length < 10_000_000 ? 1 : 0
        return "\((Double(received) / 1_000_000).formatted(.number.precision(.fractionLength(digits)))) of \(length.formatted(style))"
    }

    /// "Downloading 3 of 12"
    var title: String? {
        guard let file else { return nil }
        let kind = file.kind == .videos ? "video" : "photo"
        return total > 1 ? "Downloading \(min(finished + 1, total)) of \(total)" : "Downloading a \(kind)"
    }
}

/// One line with a bar, only while something is on its way.
struct TransferLine: View {
    let transfers: Transfers

    var body: some View {
        if let title = transfers.title {
            HStack(spacing: 10) {
                Text(title).monospacedDigit().fixedSize()
                ProgressView(value: transfers.fraction).frame(maxWidth: 120)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title).accessibilityValue(Text(transfers.fraction, format: .percent.precision(.fractionLength(0))))
        }
    }
}

/// Kept on each device.
enum PictureLayout: String, CaseIterable {
    case grid, list
    var title: LocalizedStringKey { self == .grid ? "Grid" : "List" }
    var symbol: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}
