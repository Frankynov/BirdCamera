import BirdCameraCore
import SwiftUI

struct PhoneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("layout") private var layout = PictureLayout.grid
    @State private var selecting = false
    @State private var confirmsDelete = false
    /// The one picture being deleted from its own menu.
    @State private var deleting: URL?
    @State private var anchors = PictureAnchors()
    @State private var presses = 0
    @Environment(\.horizontalSizeClass) private var windowWidth

    var body: some View {
        ZStack {
            pictures.accessibilityHidden(model.preview != nil || model.isWelcoming)
            // Over the pictures rather than pushed: what's underneath shows while a finger pulls the picture away.
            if model.preview != nil { PictureViewer(anchors: anchors).transition(.identity) }
            if model.isWelcoming { Welcome { withAnimation(.easeInOut(duration: 0.35)) { model.endWelcome() } }.transition(.opacity) }
        }
    }

    private var pictures: some View {
        @Bindable var model = model
        return NavigationStack {
            VStack(spacing: 0) {
                if model.isLive { LivePicture() }
                if model.days.isEmpty { EmptyPictures() } else {
                    ScrollViewReader { scroll in
                        Group { if layout == .grid { grid } else { list } }
                            // Behind the viewer, once the picture has settled, so that closing it goes back to the right place.
                            .task(id: model.preview) {
                                guard let shown = model.preview else { return }
                                try? await Task.sleep(for: .milliseconds(450))
                                if !Task.isCancelled, anchors.frame(of: shown) == nil { scroll.scrollTo(shown, anchor: .center) }
                            }
                            .onChange(of: anchors.lifted) { _, url in if let url, anchors.frame(of: url) == nil { scroll.scrollTo(url, anchor: .center) } }
                    }
                }
            }
            .navigationTitle("Pictures")
            .navigationSubtitle(model.shortStatus)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { if !selecting { bottomBar } }
            .navigationDestination(isPresented: showsSettings(wide: false)) { SettingsPage() }
        }
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
        .sheet(isPresented: $model.asksCardSize) { CardSizeQuestion().environment(model) }
    }

    private func showsSettings(wide: Bool) -> Binding<Bool> {
        Binding { model.showsSettings && (windowWidth == .regular) == wide } set: { model.showsSettings = $0 }
    }

    private func endSelecting() { selecting = false; model.selection = [] }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        if selecting {
            ToolbarItem(placement: .topBarTrailing) { Button("Done", role: .confirm) { endSelecting() } }
            ToolbarItem(placement: .bottomBar) {
                let chosen = model.pictures.filter { model.selection.contains($0.url) }, files = chosen.compactMap(\.file)
                if files.count == chosen.count {
                    ShareLink(items: files).disabled(model.selection.isEmpty)
                } else {
                    // They have to be here to be shared.
                    Button { model.download(model.selection) } label: { Label("Download", systemImage: "arrow.down.circle") }.disabled(model.link != .online)
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button { model.saveToPhotos(model.selection); endSelecting() } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                    .disabled(model.selection.isEmpty)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Text(model.selection.isEmpty ? "Select Pictures" : "\(model.selection.count) Selected").font(.subheadline).fixedSize().padding(.horizontal, 8)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button(role: .destructive) { confirmsDelete = true } label: { Label("Delete", systemImage: "trash") }
                    .disabled(model.selection.isEmpty)
                    .modifier(DeleteDialog(isPresented: $confirmsDelete, urls: model.selection) { endSelecting() })
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button("Select") { selecting = true }.disabled(model.days.isEmpty)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                LiveButton()
                Button { model.showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                    // On the iPad, next to the live view rather than over it. The iPhone opens a page.
                    .popover(isPresented: showsSettings(wide: true)) { SettingsPopover().environment(model) }
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 300 : 160, maximum: textSize.isAccessibilitySize ? 420 : 280), spacing: 10)], alignment: .leading, spacing: 12) {
                Section {} header: { PicturesHeader(layout: $layout).padding(.horizontal, 3) }
                ForEach(model.days) { day in
                    Section {
                        ForEach(day.pictures) { tile($0) }
                    } header: { DayTitle(day: day).padding(.top, 8).padding(.leading, 3) }
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .refreshable { await refresh() }
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            PicturesHeader(layout: $layout)
                .listRowInsets(EdgeInsets(top: 0, leading: 15, bottom: 0, trailing: 15))  // in the same place as above the grid
                .listRowSeparator(.hidden).listRowBackground(Color.clear).selectionDisabled()
            ForEach(model.days) { day in
                Section {
                    ForEach(day.pictures) { row($0) }
                } header: { DayTitle(day: day).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 6, trailing: 16)) }
            }
        }
        .listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListRowHeight, 10)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .refreshable { await refresh() }
    }

    private func refresh() async { await model.refresh() }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: selecting && model.selection.contains(picture.url),
                    isSaved: model.savedToPhotos.contains(picture.name), isSelecting: selecting, anchors: anchors) { model.saveToPhotos([picture.url]) }
            .onTapGesture { if selecting { model.selection.formSymmetricDifference([picture.url]) } else { model.preview = picture.url } }
            .modifier(actions(on: picture))
    }

    private func row(_ picture: BirdPicture) -> some View {
        PictureRow(picture: picture, anchors: anchors)
            // While selecting, the list's own selection takes the tap.
            .gesture(TapGesture().onEnded { model.preview = picture.url }, including: selecting ? .subviews : .all)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // Not the destructive role: it would take the row away before the question is answered.
                Button { deleting = picture.url } label: { Label("Delete", systemImage: "trash") }.tint(.red)
            }
            .swipeActions(edge: .leading) {
                if !model.areSaved([picture.url]) { Button { model.saveToPhotos([picture.url]) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }.tint(.accentColor) }
            }
            .modifier(actions(on: picture))
    }

    private func actions(on picture: BirdPicture) -> PictureActions { PictureActions(picture: picture, deleting: $deleting) }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                ProblemBanner(text: problem)
            } else if model.link == .online, let warning = model.card?.warning {
                Button { model.showsSettings = true } label: { ProblemBanner(text: warning) }.buttonStyle(.plain).accessibilityHint("Opens the settings")
            }
            if model.transfers.file != nil {
                TransferLine(transfers: model.transfers)
                    .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
            }
            Button { presses += 1; model.isCapturing ? model.stop() : model.start(model.mode) } label: {
                Label(model.isCapturing ? "Stop" : model.mode.startTitle, systemImage: model.isCapturing ? "stop.fill" : "record.circle")
                    .font(.headline).frame(minWidth: 180).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent).tint(model.isCapturing ? .red : .accentColor)
            .disabled(model.link != .online || model.changingCapture)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)  // as the system does for its own bars: beyond, it hides the pictures
        .padding(.horizontal, 16).padding(.bottom, 8)
        .sensoryFeedback(.impact, trigger: presses)
        .animation(.snappy, value: model.transfers.file == nil)
    }
}

struct ProblemBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// The menu of a picture, in the grid as in the list, and the question before it's deleted.
private struct PictureActions: ViewModifier {
    @Environment(AppModel.self) private var model
    let picture: BirdPicture
    @Binding var deleting: URL?

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "Delete") { deleting = picture.url }
            .contextMenu {
                if !model.areSaved([picture.url]) {
                    Button { model.saveToPhotos([picture.url]) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                }
                if let file = picture.file { ShareLink(item: file) }
                if !picture.isHere {
                    Button { model.download([picture.url]) } label: { Label(picture.isComing ? "Download Now" : "Keep on \(deviceName)", systemImage: "arrow.down.circle") }
                        .disabled(model.link != .online && !picture.isOpened)
                }
                if picture.isOpened, model.isOnCamera(picture) { Button { model.discard([picture.url]) } label: { Label("Discard Opened Copy", systemImage: "xmark.circle") } }
                if picture.isHere, model.areOnCamera([picture.url]) {
                    Button { model.freeStorage(all: false, only: [picture.name]) } label: { Label("Remove Download", systemImage: "minus.circle") }
                }
                Divider()
                Button(role: .destructive) { deleting = picture.url } label: { Label("Delete", systemImage: "trash") }
            }
            .modifier(DeleteDialog(isPresented: Binding(get: { deleting == picture.url }, set: { if !$0, deleting == picture.url { deleting = nil } }), urls: [picture.url]))
    }
}

/// Attached to what was tapped: iOS opens it from there.
struct DeleteDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    let urls: Set<URL>
    var onDelete: () -> Void = {}

    func body(content: Content) -> some View {
        let remote = isPresented ? model.onlyOnCamera(urls).count : 0, isRemote = remote > 0 && remote == urls.count
        // Without the camera, only what's here can go.
        let choice = model.areOnCamera(urls), count = choice || isRemote ? urls.count : urls.count - remote
        let items = count == 1 ? (urls.count == 1 ? "Delete" : "Delete 1 Item") : "Delete \(count) Items"
        content.confirmationDialog(isRemote ? "\(items) from the camera?" : choice ? "\(items) from:" : "Delete from this \(deviceName)?", isPresented: $isPresented, titleVisibility: .visible) {
            if isRemote {
                if model.link == .online { Button("Delete from Camera", role: .destructive) { model.trashHereAndOnCamera(urls); onDelete() } }
            } else if choice {
                Button("\(deviceName) and Camera", role: .destructive) { model.trashHereAndOnCamera(urls); onDelete() }
                Button("\(deviceName) Only", role: .destructive) { model.trash(urls); onDelete() }
            } else {
                Button(items, role: .destructive) { model.trash(urls); onDelete() }
            }
        } message: {
            if isRemote {
                Text(model.link == .online ? (remote == 1 ? "It isn't kept on this \(deviceName), so this can't be undone." : "They aren't kept on this \(deviceName), so this can't be undone.")
                     : "The camera can't be reached right now.")
            } else if remote > 0, choice {
                Text("\(remote) of them \(remote == 1 ? "isn't" : "aren't") kept on this \(deviceName): deleting from the camera can't be undone.")
            } else if remote > 0 {
                Text("The camera can't be reached right now, so the \(remote) \(remote == 1 ? "item that is" : "items that are") only there will stay.")
            } else if choice {
                Text("With “\(deviceName) Only”, what's still on the camera stays in the list, and you can open it from there.")
            } else { Text("Copies saved to Photos or on other devices stay there.") }
        }
    }
}

struct LivePicture: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    /// On the iPad, the picture makes room for the Adjust panel: they are used together.
    private var isBesidePanel: Bool { model.showsSettings && width == .regular }

    var body: some View {
        Rectangle().fill(.black)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = model.liveImage { Image(platform: image).resizable().interpolation(.high).scaledToFit() } else { ProgressView().tint(.white) }
            }
            .overlay { if model.livePaused { LivePaused() } }
            .frame(maxWidth: 740)
            .padding(.trailing, isBesidePanel ? 410 : 0)
            .frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true).background(.black, ignoresSafeAreaEdges: .horizontal)
            .animation(.snappy, value: isBesidePanel)
            .accessibilityElement(children: .contain).accessibilityLabel("Live view")
    }
}

/// A page of its own on the iPhone, with the live view on top when it's on: the effect of each choice is visible.
struct SettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.isLive { LivePicture() }
            SettingsForm()
        }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { LiveButton() } }
    }
}

/// On the iPad, a panel next to the live view.
struct SettingsPopover: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsForm().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
        }
        // Next to the live view, the glass of the panel would be over black: too dark to read.
        .presentationBackground(Color(.systemGroupedBackground))
        .frame(idealWidth: 400, idealHeight: 700)
    }
}

private struct SettingsForm: View {
    @Environment(AppModel.self) private var model
    @AppStorage("address") private var address = ""
    @AppStorage("resume") private var resume = true
    @State private var draft = ""

    var body: some View {
        CameraPanel {
            StorageSections()
            Section {
                Toggle("Start again after a battery change", isOn: $resume)
            } footer: { Text("Works while this app is open.") }
            Section("Camera Address") {
                TextField("mynaturewatchcamera.local", text: $draft)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit(apply)
                NavigationLink("Find Camera") { FindCamera(isPage: true) }
            }
            Section { WelcomeAgain() }
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = address }
        .onChange(of: address) { draft = address }
        .onDisappear(perform: apply)
    }

    private func apply() {
        guard draft != address else { return }
        guard CameraClient.url(from: draft) != nil else { draft = address; return }
        address = draft
        model.reconnect()
    }
}

struct LiveButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { withAnimation { model.toggleLive() } } label: {
            Label(model.isLive ? "Hide Live View" : "Show Live View", systemImage: model.isLive ? "eye.slash" : "eye")
        }
        .disabled(model.link != .online)
    }
}
