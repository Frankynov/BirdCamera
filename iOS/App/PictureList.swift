import BirdCameraCore
import SwiftUI

/// How many there are, and how to show them.
struct PicturesHeader: View {
    @Environment(AppModel.self) private var model
    @Binding var layout: PictureLayout

    var body: some View {
        HStack {
            Text(model.countText).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
            Spacer()
            Picker("View", selection: $layout.animation(.snappy)) {
                ForEach(PictureLayout.allCases, id: \.self) { Image(systemName: $0.symbol).accessibilityLabel(Text($0.title)).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
        }
    }
}

struct DayTitle: View {
    let day: PictureDay

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(day.day, format: .dateTime.weekday(.wide).day().month(.wide)).font(.title3.weight(.semibold)).foregroundStyle(Color.primary)
            Text("\(day.pictures.count)").font(.body).foregroundStyle(Color.secondary).monospacedDigit()
            Spacer()
        }
        .textCase(nil)
    }
}

/// A line of the list: the small picture, the time, and what it is.
struct PictureRow: View {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    let anchors: PictureAnchors
    @ScaledMetric(relativeTo: .body) private var width = 104.0

    var body: some View {
        let isSaved = model.savedToPhotos.contains(picture.name)
        HStack(spacing: 14) {
            SmallPicture(picture: picture)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomLeading) { ArrivalBadge(picture: picture, size: 20).padding(4) }
                .clipShape(.rect(cornerRadius: 8))
                .modifier(PictureAnchor(url: picture.url, anchors: anchors))
                .frame(width: min(width, 170))
            VStack(alignment: .leading, spacing: 3) {
                Text(picture.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                HStack(spacing: 5) {
                    Image(systemName: picture.isVideo ? "video" : "photo").imageScale(.small)
                    Text(details).monospacedDigit()
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if isSaved { Image(systemName: "checkmark.circle").foregroundStyle(.secondary) }
            else if model.savingLater.contains(picture.name) { Image(systemName: "clock").foregroundStyle(.secondary) }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(picture.spokenName)
        .accessibilityValue(picture.state(isSaved: isSaved))
        .accessibilityAddTraits(.isButton)
    }

    private var details: String { [picture.isVideo ? "Video" : "Photo", picture.size?.formatted(.byteCount(style: .file))].compactMap { $0 }.joined(separator: " · ") }
}
