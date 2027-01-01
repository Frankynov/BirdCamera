import BirdCameraCore
import QuickLook
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @FocusState private var gridHasFocus: Bool
    @State private var columns = 1
    /// Where the arrow keys and Shift-click start from.
    @State private var cursor: URL?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let problem = model.problem { ProblemBanner(problem: problem); Divider() }
            else if let warning = model.card?.warning { ProblemBanner(problem: warning, action: "Make Room…") { model.showsSettings = true }; Divider() }
            if model.isLive { LivePanel(); Divider() }
            if model.days.isEmpty { EmptyPictures() } else { grid }
            Divider()
            StatusBar()
        }
        .navigationTitle("Pictures")
        .navigationSubtitle(model.status)
        .toolbar { toolbar }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
        .sheet(isPresented: $model.asksCardSize) { CardSizeQuestion().environment(model) }
        .quickLookPreview($model.preview, in: model.pictures.map(\.url))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .primaryAction) {
            Button { model.toggleLive() } label: {
                Label(model.isLive ? "Hide Live View" : "Show Live View", systemImage: model.isLive ? "eye.slash" : "eye")
            }
            .disabled(model.link != .online)
            .help("See what the camera sees, to aim it. Pauses after 3 minutes to save the battery.")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.showsSettings.toggle() } label: { Label("Adjust", systemImage: "slider.horizontal.3") }
                .disabled(model.link != .online)
                .help("Kind of capture, sensitivity, exposure and orientation")
                .popover(isPresented: $model.showsSettings, arrowEdge: .bottom) { CameraPanel { EmptyView() }.environment(model) }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { CaptureButton() }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { CaptureButton() }
        }
    }

    private var grid: some View {
        ScrollViewReader { scroller in ScrollView {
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
        .onGeometryChange(for: Int.self) { Int(($0.size.width - 32 + 14) / (190 + 14)) } action: { columns = $0 }
        .background { Color.clear.contentShape(.rect).onTapGesture { model.selection = [] } }
        .focusable().focusEffectDisabled()  // the outline of the selected picture shows where the keyboard is
        .focused($gridHasFocus)
        .onAppear { gridHasFocus = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard let next = move(for: press.key).from(cursor.flatMap { model.selection.contains($0) ? $0 : nil }, in: model.days, columns: columns) else { return .ignored }
            if press.modifiers.contains(.shift) { model.selection.insert(next) } else { model.selection = [next] }
            cursor = next
            scroller.scrollTo(next)
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:))) { model.selection = Set(model.pictures.map(\.url)) }
        .onKeyPress(.space) { guard !model.selection.isEmpty else { return .ignored }; model.openSelection(); return .handled }
        .onDeleteCommand { model.trash(model.selection) }
        }
    }

    private func move(for key: KeyEquivalent) -> GridMove {
        switch key { case .leftArrow: .left; case .upArrow: .up; case .downArrow: .down; default: .right }
    }

    private func click(_ url: URL) {
        gridHasFocus = true
        let flags = NSEvent.modifierFlags, urls = model.pictures.map(\.url)
        if NSApp.currentEvent?.clickCount == 2 { model.selection = [url]; model.preview = url }
        else if flags.contains(.shift), let from = cursor.flatMap(urls.firstIndex), let to = urls.firstIndex(of: url) {
            model.selection = Set(urls[min(from, to)...max(from, to)])
            return  // the next Shift-click starts from the same picture
        }
        else if flags.contains(.command) { model.selection.formSymmetricDifference([url]) }
        else { model.selection = [url] }
        cursor = url
    }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: model.selection.contains(picture.url),
                    isSaved: model.savedToPhotos.contains(picture.url.lastPathComponent)) { model.saveToPhotos([picture.url]) }
            .onTapGesture { click(picture.url) }
            .accessibilityAction { model.selection = [picture.url]; model.preview = picture.url }
            .accessibilityAction(named: "Move to Trash") { model.trash([picture.url]) }
            .onDrag { NSItemProvider(contentsOf: picture.url) ?? NSItemProvider() }
            .contextMenu {
                let chosen = model.selection.contains(picture.url) ? model.selection : [picture.url]
                Button { model.preview = picture.url } label: { Label("Open", systemImage: "eye") }
                Button { NSWorkspace.shared.activateFileViewerSelecting(Array(chosen)) } label: { Label("Show in Finder", systemImage: "folder") }
                if !model.areSaved(chosen) { Button { model.saveToPhotos(chosen) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") } }
                Divider()
                Button(role: .destructive) { model.trash(chosen) } label: { Label(chosen.count > 1 ? "Move \(chosen.count) Items to Trash" : "Move to Trash", systemImage: "trash") }
            }
    }
}

struct CaptureButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.isCapturing ? model.stop() : model.start(model.mode) } label: {
            Label(model.isCapturing ? "Stop" : model.mode.startTitle, systemImage: model.isCapturing ? "stop.fill" : "record.circle")
                .labelStyle(.titleAndIcon)
        }
        .prominent().tint(model.isCapturing ? .red : nil)
        .disabled(model.link != .online || model.changingCapture)
        .help(model.isCapturing ? "Stop watching for movement" : "Start capturing. Choose photos, videos or timelapse with Adjust.")
    }
}

private extension View {
    @ViewBuilder func prominent() -> some View {
        if #available(macOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }
}

/// At the top: people often push the bottom of a window off the screen.
struct ProblemBanner: View {
    let problem: String
    var action: LocalizedStringKey?
    var perform: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(problem).textSelection(.enabled)
            Spacer()
            if let action { Button(action, action: perform) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.orange.opacity(0.12))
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
        .overlay { if model.livePaused { LivePaused() } }
        .frame(height: 300)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Live view")
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if model.collecting {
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
