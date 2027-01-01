import BirdCameraCore
import SwiftUI

struct PhoneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selecting = false
    @State private var confirmsDelete = false
    /// The one picture being deleted from its own menu.
    @State private var deleting: URL?
    /// The chosen picture, `model.preview`, covers the grid.
    @State private var viewing = false
    @Namespace private var zoom
    @Environment(\.horizontalSizeClass) private var windowWidth

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLive { LivePicture() }
                if model.days.isEmpty { EmptyPictures() } else { grid }
            }
            .navigationTitle("Pictures")
            .navigationSubtitle(model.shortStatus)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { if !selecting { bottomBar } }
            .navigationDestination(isPresented: showsSettings(wide: false)) { SettingsPage() }
            .navigationDestination(isPresented: $viewing) {
                if let shown = model.preview {
                    // Grows out of the picture tapped, and goes back into the one on screen at the end.
                    PictureViewer().navigationTransition(.zoom(sourceID: shown, in: zoom))
                }
            }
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
                ShareLink(items: model.pictures.map(\.url).filter(model.selection.contains)).disabled(model.selection.isEmpty)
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
        ScrollViewReader { scroll in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: textSize.isAccessibilitySize ? 300 : 160, maximum: textSize.isAccessibilitySize ? 420 : 280), spacing: 10)], alignment: .leading, spacing: 12) {
                    ForEach(model.days) { day in
                        Section {
                            ForEach(day.pictures) { tile($0) }
                        } header: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(day.day, format: .dateTime.weekday(.wide).day().month(.wide)).font(.title3.weight(.semibold))
                                Text("\(day.pictures.count)").foregroundStyle(.secondary).monospacedDigit()
                                Spacer()
                            }
                            .padding(.top, 8).padding(.leading, 3)
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            .refreshable { model.checkNow(); try? await Task.sleep(for: .seconds(1)) }
            // Behind the viewer, so that closing it goes back to the right place.
            .onChange(of: model.preview) { if viewing, let shown = model.preview { scroll.scrollTo(shown) } }
        }
    }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: model.selection.contains(picture.url),
                    isSaved: model.savedToPhotos.contains(picture.url.lastPathComponent), isSelecting: selecting, zoom: zoom) { model.saveToPhotos([picture.url]) }
            .onTapGesture {
                if selecting { model.selection.formSymmetricDifference([picture.url]) } else { model.preview = picture.url; viewing = true }
            }
            .accessibilityAction(named: "Delete") { deleting = picture.url }
            .contextMenu {
                if !model.areSaved([picture.url]) {
                    Button { model.saveToPhotos([picture.url]) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                }
                ShareLink(item: picture.url)
                Divider()
                Button(role: .destructive) { deleting = picture.url } label: { Label("Delete", systemImage: "trash") }
            }
            .modifier(DeleteDialog(isPresented: Binding(get: { deleting == picture.url }, set: { if !$0, deleting == picture.url { deleting = nil } }), urls: [picture.url]))
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let problem = model.problem {
                ProblemBanner(text: problem)
            } else if let warning = model.card?.warning {
                Button { model.showsSettings = true } label: { ProblemBanner(text: warning) }.buttonStyle(.plain).accessibilityHint("Opens the settings")
            }
            Button { model.isCapturing ? model.stop() : model.start(model.mode) } label: {
                Label(model.isCapturing ? "Stop" : model.mode.startTitle, systemImage: model.isCapturing ? "stop.fill" : "record.circle")
                    .font(.headline).frame(minWidth: 180).padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent).tint(model.isCapturing ? .red : .accentColor)
            .disabled(model.link != .online || model.changingCapture)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)  // as the system does for its own bars: beyond, it hides the pictures
        .padding(.horizontal, 16).padding(.bottom, 8)
        .sensoryFeedback(.impact, trigger: model.isCapturing)
    }
}

struct ProblemBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// Attached to what was tapped: iOS opens it from there.
struct DeleteDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    let urls: Set<URL>
    var onDelete: () -> Void = {}

    func body(content: Content) -> some View {
        let choice = model.areOnCamera(urls), items = urls.count == 1 ? "Delete" : "Delete \(urls.count) Items"
        content.confirmationDialog(choice ? "\(items) from:" : "Delete from this \(deviceName)?", isPresented: $isPresented, titleVisibility: .visible) {
            if choice {
                Button("\(deviceName) and Camera", role: .destructive) { model.trashHereAndOnCamera(urls); onDelete() }
                Button("\(deviceName) Only", role: .destructive) { model.trash(urls); onDelete() }
            } else {
                Button(items, role: .destructive) { model.trash(urls); onDelete() }
            }
        } message: { Text("Copies saved to Photos or on other devices stay there.") }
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
            Section {
                Toggle("Start again after a battery change", isOn: $resume)
            } footer: { Text("Works while this app is open.") }
            Section("Camera Address") {
                TextField("mynaturewatchcamera.local", text: $draft)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit(apply)
                NavigationLink("Find Camera") { FindCamera(isPage: true) }
            }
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
