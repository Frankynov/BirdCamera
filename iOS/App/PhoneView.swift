import BirdCameraCore
import QuickLook
import SwiftUI

struct PhoneView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selecting = false
    @State private var confirmsDelete = false
    /// The one picture being deleted from its own menu.
    @State private var deleting: URL?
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
        }
        .quickLookPreview($model.preview, in: model.pictures.map(\.url))
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
    }

    private func endSelecting() { selecting = false; model.selection = [] }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        if selecting {
            ToolbarItem(placement: .topBarTrailing) { Button("Done", role: .confirm) { endSelecting() } }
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
                Button { withAnimation { model.toggleLive() } } label: {
                    Label(model.isLive ? "Hide Live View" : "Show Live View", systemImage: model.isLive ? "eye.slash" : "eye")
                }
                .disabled(model.link != .online)
                Button { model.showsSettings = true } label: { Label("Adjust", systemImage: "slider.horizontal.3") }
                    // On the iPad, next to the live view rather than over it. The iPhone makes it a sheet.
                    .popover(isPresented: $model.showsSettings) { SettingsSheet(isPopover: windowWidth == .regular).environment(model).frame(idealWidth: 400, idealHeight: 640) }
            }
        }
    }

    private var grid: some View {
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
    }

    private func tile(_ picture: BirdPicture) -> some View {
        PictureTile(picture: picture, isSelected: model.selection.contains(picture.url),
                    isSaved: model.savedToPhotos.contains(picture.url.lastPathComponent), isSelecting: selecting) { model.saveToPhotos([picture.url]) }
            .onTapGesture {
                if selecting { model.selection.formSymmetricDifference([picture.url]) } else { model.preview = picture.url }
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
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .rect(cornerRadius: 16))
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

/// Attached to what was tapped: iOS opens it from there.
struct DeleteDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    let urls: Set<URL>
    var onDelete: () -> Void = {}

    func body(content: Content) -> some View {
        content.confirmationDialog("Delete from this \(UIDevice.current.model)?", isPresented: $isPresented, titleVisibility: .visible) {
            Button(urls.count == 1 ? "Delete" : "Delete \(urls.count) Items", role: .destructive) { model.trash(urls); onDelete() }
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

/// Half height, and the picture above stays live: the effect of each choice is visible.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The size of the window, not of the panel.
    let isPopover: Bool
    @AppStorage("address") private var address = ""
    @AppStorage("deleteFromCamera") private var deleteFromCamera = false
    @AppStorage("resume") private var resume = true
    @State private var draft = ""

    var body: some View {
        NavigationStack {
            CameraPanel {
                Section {
                    Toggle("Start again after a battery change", isOn: $resume)
                } footer: { Text("Works while this app is open.") }
                Section {
                    Toggle("Remove pictures from the camera", isOn: $deleteFromCamera)
                } footer: { Text("Leave this off if another device also collects the pictures. Otherwise each one ends up with only some of them.") }
                Section("Camera Address") {
                    TextField("mynaturewatchcamera.local", text: $draft)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                        .onSubmit(apply)
                    NavigationLink("Find Camera") { FindCamera(isPage: true) }
                }
            }
            .navigationTitle("Adjust").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        // Next to the live view, the glass of the panel would be over black: too dark to read.
        .presentationBackground { if isPopover { Color(.systemGroupedBackground) } else { Rectangle().fill(.regularMaterial) } }
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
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
