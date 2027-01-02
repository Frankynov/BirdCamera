import BirdCameraCore
import SwiftUI

/// What the camera's SD card holds, how much room is left, and ways to make some.
struct CardSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("deleteFromCamera") private var deleteFromCamera = false
    @State private var confirms = false

    var body: some View {
        let safe = model.safeToDeleteFromCamera, others = model.onCamera.count - safe.count
        Section {
            if model.link == .online, model.hasListed {
                LabeledContent("Photos and videos") { Text(summary).monospacedDigit().contentTransition(.numericText()) }
                    .task(id: model.onCamera) { await model.measureCard() }
                if let card = model.card { CardBar(card: card) }
            }
            CardSizePicker()
            if model.cardSize > 0 { CardNoticeToggle() }
        } header: { Text("Camera's SD Card") } footer: {
            Text(model.cardSize == 0 ? "Choose the size printed on the card to see how much room is left." : Self.noticeHelp)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            #if os(iOS)
            Toggle("Delete once collected", isOn: $deleteFromCamera).onChange(of: deleteFromCamera) { if model.link == .online { model.collect() } }
            #endif
            if let left = model.emptying {
                HStack { ProgressView().controlSize(.small); Text("Deleting, \(left) left…").foregroundStyle(.secondary).monospacedDigit() }
            } else if model.link == .online, model.hasListed {
                Button("Delete Collected Items…", role: .destructive) { confirms = true }
                    .disabled(safe.isEmpty)
                    .confirmationDialog(safe.count == 1 ? "Delete 1 item from the camera?" : "Delete \(safe.count) items from the camera?",
                                        isPresented: $confirms, titleVisibility: .visible) {
                        Button("Delete from Camera", role: .destructive) { model.deleteFromCamera(safe) }
                    } message: {
                        Text((safe.count == 1 ? "It's on this \(deviceName) already, or you've deleted it here." : "They're on this \(deviceName) already, or you've deleted them here.")
                             + (others > 0 ? " \(others) not collected yet will stay on the camera." : ""))
                    }
            }
        } footer: {
            #if os(iOS)
            Text("Each one is deleted only after its copy here has been checked. Leave “Delete once collected” off if another device also collects them.")
            #endif
        }
    }

    private var summary: String {
        guard !model.onCamera.isEmpty else { return "None" }
        return "\(model.onCamera.count)" + (model.cardBytes.map { " · " + $0.formatted(.byteCount(style: .file)) } ?? "")
    }

    #if os(iOS)
    private static let noticeHelp = "The room left is an estimate, as the camera doesn't tell. For the notification, the app looks at the camera a few times a day, when you're at home and iOS lets it."
    #else
    private static let noticeHelp = "The room left is an estimate, as the camera doesn't tell. The notification needs Bird Camera to be open."
    #endif
}

private struct CardBar: View {
    let card: CardSpace

    var body: some View {
        let color: Color = switch card.level { case .fine: .accentColor; case .low: .orange; case .full: .red }
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: card.fraction).tint(color)
            HStack(spacing: 5) {
                if card.level > .fine { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(color) }
                Text(card.level == .full ? "Probably full" : card.leftText).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Room on the card").accessibilityValue(card.level == .full ? "Probably full" : card.leftText)
    }
}

private struct CardSizePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Picker("Card size", selection: $model.cardSize) {
            if model.cardSize == 0 { Text("Not set").tag(0) }
            ForEach(CardSpace.sizes, id: \.self) { Text(verbatim: "\($0) GB").tag($0) }
        }
    }
}

/// At the first connection to a camera.
struct CardSizeQuestion: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            form
            HStack {
                Button("Not Now", role: .cancel) { skip() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(model.cardSize == 0)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420).fixedSize(horizontal: false, vertical: true)
        #else
        NavigationStack {
            form.toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not Now", role: .cancel) { skip() } }
                ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() }.disabled(model.cardSize == 0) }
            }
        }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "sdcard").font(.system(size: 40)).foregroundStyle(.tint).accessibilityHidden(true)
                    Text("How big is your camera's SD card?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("The size is printed on the card. Bird Camera can then show how much room is left, and warn you before the camera has to stop.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            Section {
                CardSizePicker()
                if model.cardSize > 0 { CardNoticeToggle() }
            } footer: { Text("You can change this later \(Self.place).").frame(maxWidth: .infinity, alignment: .leading) }
        }
        .formStyle(.grouped)
    }

    #if os(macOS)
    private static let place = "with the Adjust button"
    #else
    private static let place = "in the settings"
    #endif

    private func skip() { model.cardSize = 0; dismiss() }
}

@MainActor var deviceName: String {
    #if os(iOS)
    UIDevice.current.model
    #else
    "Mac"
    #endif
}
