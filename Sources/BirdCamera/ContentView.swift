import BirdCameraCore
import QuickLook
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if model.isLive { LivePanel(); Divider() }
            if model.days.isEmpty { EmptyPictures() } else { grid }
            Divider()
            StatusBar()
        }
        .navigationTitle("Bird Camera")
        .navigationSubtitle(model.status)
        .toolbar { toolbar }
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
        .quickLookPreview($model.preview, in: model.pictures.map(\.url))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .primaryAction) {
            Button { model.toggleLive() } label: {
                Label(model.isLive ? "Hide Live View" : "Live View", systemImage: model.isLive ? "eye.slash" : "eye")
            }
            .disabled(model.link != .online)
            .help("See what the camera sees, to aim it")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.showsSettings.toggle() } label: { Label("Adjust", systemImage: "slider.horizontal.3") }
                .disabled(model.link != .online)
                .help("Kind of capture, sensitivity, exposure and orientation")
                .popover(isPresented: $model.showsSettings, arrowEdge: .bottom) { CameraPanel { EmptyView() }.environment(model) }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) { CaptureButton() }.sharedBackgroundVisibility(.hidden)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 280), spacing: 14)], alignment: .leading, spacing: 14) {
                ForEach(model.days) { day in
                    Section {
                        ForEach(day.pictures) { picture in tile(picture) }
                    } header: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(day.day, format: .dateTime.weekday(.wide).day().month(.wide).year()).font(.title3.weight(.semibold))
                            Text("\(day.pictures.count)").foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                        }
                        .padding(.top, 8).padding(.leading, 3)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .background { Color.clear.contentShape(.rect).onTapGesture { model.selection = [] } }
        .focusable().focusEffectDisabled()
        .onKeyPress(.space) { guard !model.selection.isEmpty else { return .ignored }; model.openSelection(); return .handled }
        .onDeleteCommand { model.trash(model.selection) }
    }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: model.selection.contains(picture.url),
                    isSaved: model.savedToPhotos.contains(picture.url.lastPathComponent)) { model.saveToPhotos([picture.url]) }
            .onTapGesture {
                if NSApp.currentEvent?.clickCount == 2 { model.selection = [picture.url]; model.preview = picture.url }
                else if NSEvent.modifierFlags.contains(.command) { model.selection.formSymmetricDifference([picture.url]) } else { model.selection = [picture.url] }
            }
            .onDrag { NSItemProvider(contentsOf: picture.url) ?? NSItemProvider() }
            .contextMenu {
                let chosen = model.selection.contains(picture.url) ? model.selection : [picture.url]
                Button("Open") { model.preview = picture.url }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(chosen)) }
                Button("Save to Photos") { model.saveToPhotos(chosen) }
                Divider()
                Button(chosen.count > 1 ? "Move \(chosen.count) Items to Trash" : "Move to Trash", role: .destructive) { model.trash(chosen) }
            }
    }
}

struct CaptureButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.isCapturing ? model.stop() : model.start(model.mode) } label: {
            Label(model.isCapturing ? "Stop" : model.mode.startTitle, systemImage: model.isCapturing ? "stop.fill" : "record.circle")
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(model.isCapturing ? Color.red : Color.accentColor, in: .capsule)
                .opacity(model.link == .online && !model.changingCapture ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(model.link != .online || model.changingCapture)
        .help(model.isCapturing ? "Stop watching for movement" : "Start capturing. Choose photos, videos or timelapse with Adjust.")
    }
}

struct LivePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // On the left, so that the Adjust panel doesn't cover it.
        ZStack(alignment: model.liveImage == nil ? .center : .leading) {
            Color.black
            if let image = model.liveImage {
                Image(platform: image).resizable().interpolation(.high).scaledToFit()
            } else {
                ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
            }
        }
        .frame(height: 300)
        .accessibilityLabel("Live view")
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if let problem = model.problem {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(problem)
            } else if model.collecting {
                ProgressView().controlSize(.mini)
                Text("Collecting new pictures…")
            } else {
                Text(model.pictures.count == 1 ? "1 picture" : "\(model.pictures.count) pictures")
                if let date = model.lastCollected { Text("· last one collected at \(date.formatted(date: .omitted, time: .shortened))") }
            }
            Spacer()
            Button { NSWorkspace.shared.open(model.folder.url) } label: { Label(model.folder.url.lastPathComponent, systemImage: "folder") }
                .buttonStyle(.plain).disabled(!model.folder.isAvailable).help("Open \(model.folder.url.path) in the Finder")
        }
        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        .padding(.horizontal, 16).frame(height: 30)
    }
}
