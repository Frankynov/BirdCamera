import BirdCameraCore
import QuickLook
import SwiftUI

struct PhoneView: View {
    @Environment(AppModel.self) private var model
    @State private var selecting = false
    @State private var confirmsDelete = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            VStack(spacing: 0) {
                if model.isLive { LivePicture() }
                if model.days.isEmpty { EmptyPictures() } else { grid }
            }
            .navigationTitle("Bird Camera")
            .navigationSubtitle(model.shortStatus)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) { if !selecting { bottomBar } }
        }
        .quickLookPreview($model.preview, in: model.pictures.map(\.url))
        .sheet(isPresented: $model.findsCamera) { FindCamera().environment(model) }
        .sheet(isPresented: $model.showsSettings) { SettingsSheet().environment(model) }
        .confirmationDialog("Delete from this device?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button(model.selection.count == 1 ? "Delete 1 Picture" : "Delete \(model.selection.count) Pictures", role: .destructive) {
                model.trash(model.selection)
                endSelecting()
            }
        } message: { Text("Copies on your Mac or in Photos are not touched.") }
    }

    private func endSelecting() { selecting = false; model.selection = [] }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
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
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button { selecting = true } label: { Label("Select", systemImage: "checkmark.circle") }.disabled(model.days.isEmpty)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { withAnimation { model.toggleLive() } } label: {
                    Label(model.isLive ? "Hide Live View" : "Live View", systemImage: model.isLive ? "eye.slash" : "eye")
                }
                .disabled(model.link != .online)
                Button { model.showsSettings = true } label: { Label("Adjust", systemImage: "slider.horizontal.3") }
            }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 10)], alignment: .leading, spacing: 12) {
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
                    isSaved: model.savedToPhotos.contains(picture.url.lastPathComponent)) { model.saveToPhotos([picture.url]) }
            .onTapGesture {
                if selecting { model.selection.formSymmetricDifference([picture.url]) } else { model.preview = picture.url }
            }
            .contextMenu {
                Button { model.saveToPhotos([picture.url]) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                    .disabled(model.savedToPhotos.contains(picture.url.lastPathComponent))
                ShareLink(item: picture.url)
                Divider()
                Button(role: .destructive) { model.selection = [picture.url]; confirmsDelete = true } label: { Label("Delete", systemImage: "trash") }
            }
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
        .padding(.horizontal, 16).padding(.bottom, 8)
        .sensoryFeedback(.impact, trigger: model.isCapturing)
    }
}

struct LivePicture: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Rectangle().fill(.black)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = model.liveImage { Image(platform: image).resizable().interpolation(.high).scaledToFit() } else { ProgressView().tint(.white) }
            }
            .frame(maxWidth: .infinity, maxHeight: 420).background(.black, ignoresSafeAreaEdges: .horizontal)
            .accessibilityLabel("Live view")
    }
}

/// Half height, and the picture above stays live: the effect of each choice is visible.
struct SettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("address") private var address = ""
    @AppStorage("deleteFromCamera") private var deleteFromCamera = false
    @AppStorage("resume") private var resume = true
    @State private var draft = ""
    @State private var finding = false

    var body: some View {
        NavigationStack {
            CameraPanel {
                Section {
                    Toggle("Start again after a battery change", isOn: $resume)
                } footer: { Text("Works while this app is open.") }
                Section {
                    Toggle("Remove pictures from the camera", isOn: $deleteFromCamera)
                } footer: { Text("Leave this off if your Mac collects the pictures. Otherwise they end up partly here and partly on the Mac.") }
                Section("Camera Address") {
                    TextField("mynaturewatchcamera.local", text: $draft)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                        .onSubmit(apply)
                    Button("Find Camera…") { finding = true }
                }
            }
            .navigationTitle("Adjust").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .onAppear { draft = address }
        .onChange(of: address) { draft = address }
        .sheet(isPresented: $finding) { FindCamera().environment(model) }
        .onDisappear(perform: apply)
    }

    private func apply() {
        guard draft != address else { return }
        guard CameraClient.url(from: draft) != nil else { draft = address; return }
        address = draft
        model.reconnect()
    }
}
