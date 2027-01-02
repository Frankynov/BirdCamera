import BirdCameraCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @AppStorage("layout") private var layout = PictureLayout.grid
    private enum Place { case grid, list }
    @FocusState private var focus: Place?
    @State private var columns = 1
    /// Where a selection made with Shift starts, and how far it goes.
    @State private var anchor: URL?
    @State private var reach: URL?

    private var shown: BirdPicture? { model.preview.flatMap { url in model.pictures.first { $0.url == url } } }

    var body: some View {
        @Bindable var model = model
        let shown = shown, isViewing = model.preview != nil
        VStack(spacing: 0) {
            if let problem = model.preview == nil ? model.problem : model.problemInViewer { ProblemBanner(problem: problem); Divider() }
            else if model.link == .online, let warning = model.card?.warning { ProblemBanner(problem: warning, action: "Make Room…") { model.preview = nil; model.showsSettings = true }; Divider() }
            ZStack {
                VStack(spacing: 0) {
                    if model.isLive { LivePanel(); Divider() }
                    if model.days.isEmpty { EmptyPictures() } else if layout == .grid { grid } else { list }
                    Divider()
                    StatusBar()
                }
                .allowsHitTesting(!isViewing).accessibilityHidden(isViewing)
                // Over the pictures, which stay where they were.
                if isViewing { MacViewer().transition(.opacity) }
            }
            .animation(.easeOut(duration: 0.18), value: isViewing)
        }
        .navigationTitle(shown.map { $0.date.formatted(.dateTime.weekday(.wide).day().month(.wide)) } ?? "Pictures")
        .navigationSubtitle(shown.map { $0.date.formatted(.dateTime.hour().minute().second()) } ?? model.status)
        .toolbar { if isViewing { viewerToolbar(shown) } else { toolbar } }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onChange(of: model.preview) { _, url in
            // The selection follows the viewer, so the menus act on what's on screen.
            if let url { model.selection = [url]; anchor = url; reach = nil; focus = nil } else { focus = layout == .grid ? .grid : .list }
        }
        .onChange(of: layout) { focus = layout == .grid ? .grid : .list }
        .onAppear { focus = layout == .grid ? .grid : .list }
        .sheet(isPresented: Binding { model.isWelcoming || model.showsWelcome } set: { _ in }) {
            Welcome(isAgain: !model.isWelcoming) { if model.isWelcoming { model.endWelcome() } else { model.showsWelcome = false } }.interactiveDismissDisabled()
        }
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
        .sheet(isPresented: $model.asksCardSize) { CardSizeQuestion().environment(model) }
        .modifier(CameraDeletion())
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .primaryAction) {
            Picker("View", selection: $layout) { ForEach(PictureLayout.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) } }
                .pickerStyle(.segmented).help("Show the pictures as a grid or as a list")
        }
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

    @ToolbarContentBuilder private func viewerToolbar(_ picture: BirdPicture?) -> some ToolbarContent {
        let chosen = Set([picture?.url].compactMap { $0 })
        ToolbarItem(placement: .navigation) {
            Button { model.preview = nil } label: { Label("Back to Pictures", systemImage: "chevron.backward") }.help("Back to the pictures (Space)")
        }
        if let picture, !picture.isHere, !picture.isComing {
            ToolbarItem(placement: .primaryAction) {
                Button { model.download(chosen) } label: { Label("Keep", systemImage: "tray.and.arrow.down").labelStyle(.titleAndIcon) }
                    .help("Keep it on this Mac, in the picture folder")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.discardsOnLeaving = picture.url; model.preview = nil } label: { Label("Discard", systemImage: "xmark").labelStyle(.titleAndIcon) }
                    .disabled(!model.isOnCamera(picture)).help("Close it without keeping it. It stays on the camera.")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            if let file = picture?.file { ShareLink(item: file).help("Share") }
            else { Button {} label: { Label("Share", systemImage: "square.and.arrow.up") }.disabled(true).help("It can be shared once it's on this Mac") }
        }
        ToolbarItem(placement: .primaryAction) {
            let isSaved = model.areSaved(chosen), isLater = !isSaved && model.savingLater.contains(picture?.name ?? "")
            Button { model.saveToPhotos(chosen) } label: {
                Label(isSaved ? "Saved to Photos" : "Save to Photos", systemImage: isSaved ? "checkmark" : isLater ? "clock" : "square.and.arrow.down")
            }
            .disabled(isSaved || isLater).help(isSaved ? "Saved to Photos" : isLater ? "Will be saved to Photos once it's on this Mac" : "Save to Photos")
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.askToDelete(chosen) } label: { Label(model.deleteTitle(chosen), systemImage: "trash") }.disabled(!model.canDelete(chosen)).help(model.deleteTitle(chosen))
        }
    }

    private var list: some View {
        PictureTable { open($0) } menu: { PictureMenu(chosen: $0).environment(model) }.focused($focus, equals: .list)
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
        .focused($focus, equals: .grid)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            let known = (reach ?? anchor).flatMap { model.selection.contains($0) ? $0 : nil }
            let from = known ?? model.pictures.first { model.selection.contains($0.url) }?.url  // chosen in the list
            if known == nil { anchor = from; reach = nil }
            guard let next = move(for: press.key).from(from, in: model.days, columns: columns) else { return .ignored }
            if press.modifiers.contains(.shift), from != nil { extend(to: next) } else { select(next) }
            scroller.scrollTo(next)
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:))) { model.selection = Set(model.pictures.map(\.url)) }
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            guard !model.selection.isEmpty else { return .ignored }
            open(model.selection)
            return .handled
        }
        .onDeleteCommand { model.askToDelete(model.selection) }
        .onChange(of: model.preview) { if let url = model.preview { scroller.scrollTo(url) } }
        .onAppear { if let first = model.pictures.first(where: { model.selection.contains($0.url) }) { scroller.scrollTo(first.url) } }
        }
    }

    private func move(for key: KeyEquivalent) -> GridMove {
        switch key { case .leftArrow: .left; case .upArrow: .up; case .downArrow: .down; default: .right }
    }

    private func open(_ urls: Set<URL>) { model.preview = model.inOrder.first { urls.contains($0.url) }?.url }

    private func select(_ url: URL) { model.selection = [url]; anchor = url; reach = nil }

    /// Everything from where it began up to here, so that going back takes pictures out again.
    private func extend(to url: URL) {
        let urls = model.pictures.map(\.url)
        guard let from = anchor.flatMap(urls.firstIndex), let to = urls.firstIndex(of: url) else { return select(url) }
        model.selection = Set(urls[min(from, to)...max(from, to)])
        reach = url
    }

    private func click(_ url: URL) {
        focus = .grid
        let flags = NSEvent.modifierFlags
        if NSApp.currentEvent?.clickCount == 2 { model.preview = url }
        else if flags.contains(.shift) { extend(to: url) }
        else if flags.contains(.command) { model.selection.formSymmetricDifference([url]); anchor = url; reach = nil }
        else { select(url) }
    }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: model.selection.contains(picture.url), isSaved: model.savedToPhotos.contains(picture.name)) { model.saveToPhotos([picture.url]) }
            .onTapGesture { click(picture.url) }
            .accessibilityAction { model.preview = picture.url }
            .accessibilityAction(named: model.deleteTitle([picture.url])) { model.askToDelete([picture.url]) }
            .modifier(FileDrag(picture: picture))
            .contextMenu { PictureMenu(chosen: model.selection.contains(picture.url) ? model.selection : [picture.url]).environment(model) }
    }
}

/// Only once there is a file to give.
private struct FileDrag: ViewModifier {
    let picture: BirdPicture
    func body(content: Content) -> some View {
        if let file = picture.file { content.onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() } } else { content }
    }
}

/// For the grid as for the list.
struct PictureMenu: View {
    @Environment(AppModel.self) private var model
    let chosen: Set<URL>

    var body: some View {
        let others = model.pictures.filter { !$0.isHere && chosen.contains($0.url) }, away = Set(others.map(\.url)), here = chosen.subtracting(away)
        let opened = others.filter { $0.isOpened && model.isOnCamera($0) }
        if !chosen.isEmpty {
            Button { model.preview = model.inOrder.first { chosen.contains($0.url) }?.url } label: { Label("Open", systemImage: "eye") }
            if !here.isEmpty { Button { NSWorkspace.shared.activateFileViewerSelecting(Array(here)) } label: { Label("Show in Finder", systemImage: "folder") } }
            if !away.isEmpty {
                Button { model.download(away) } label: { Label(others.allSatisfy(\.isComing) ? "Download Now" : "Keep on This Mac", systemImage: "arrow.down.circle") }
                    .disabled(model.link != .online && !others.allSatisfy(\.isOpened))
            }
            if !opened.isEmpty { Button { model.discard(Set(opened.map(\.url))) } label: { Label("Discard Opened Copy", systemImage: "xmark.circle") } }
            if !model.areSaved(chosen) { Button { model.saveToPhotos(chosen) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") } }
            Divider()
            Button(role: .destructive) { model.askToDelete(chosen) } label: { Label(model.deleteTitle(chosen), systemImage: "trash") }.disabled(!model.canDelete(chosen))
        }
    }
}

extension AppModel {
    func openSelection() { preview = inOrder.first { selection.contains($0.url) }?.url }
    /// Says where it goes: there's no Trash on the camera.
    func deleteTitle(_ urls: Set<URL>) -> String {
        if !onlyOnCamera(urls).isEmpty { return urls.count > 1 ? "Delete \(urls.count) Items…" : "Delete from Camera…" }
        return urls.count > 1 ? "Move \(urls.count) Items to Trash" : "Move to Trash"
    }
    func canDelete(_ urls: Set<URL>) -> Bool { !urls.isEmpty && (link == .online || onlyOnCamera(urls).isEmpty) }
}

/// Before deleting what isn't on this Mac yet.
private struct CameraDeletion: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        let urls = model.confirmsDeletion, away = model.onlyOnCamera(urls).count, here = urls.count - away
        content.confirmationDialog(urls.count == 1 ? "Delete this \(urls.first?.pathExtension == "mp4" ? "video" : "photo") from the camera?" : "Delete \(urls.count) items?",
                                   isPresented: Binding { !model.confirmsDeletion.isEmpty } set: { if !$0 { model.confirmsDeletion = [] } }) {
            Button("Delete", role: .destructive) { model.trashHereAndOnCamera(urls) }
        } message: {
            Text(urls.count == 1 ? "It isn't kept on this Mac, so this can't be undone."
                 : here == 0 ? "They aren't kept on this Mac, so this can't be undone."
                 : "\(away) of them \(away == 1 ? "isn't" : "aren't") kept on this Mac, and can't be brought back. The others go to the Trash.")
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
            Text(model.countText)
            if model.transfers.file != nil {
                Text(verbatim: "·")
                TransferLine(transfers: model.transfers)
            } else {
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
