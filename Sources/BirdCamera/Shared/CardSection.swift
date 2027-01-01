import BirdCameraCore
import SwiftUI

/// What the camera's SD card holds, and ways to make room on it.
/// The camera never says how much room is left: only what its photos and videos take up can be known.
struct CardSection: View {
    @Environment(AppModel.self) private var model
    @AppStorage("deleteFromCamera") private var deleteFromCamera = false
    @State private var confirms = false

    var body: some View {
        let safe = model.safeToDeleteFromCamera, others = model.onCamera.count - safe.count
        Section {
            if model.link == .online {
                LabeledContent("Photos and videos") { Text(summary).monospacedDigit().contentTransition(.numericText()) }
                    .task(id: model.onCamera) { await model.measureCard() }
            }
            #if os(iOS)
            Toggle("Delete once collected", isOn: $deleteFromCamera)
            #endif
            if let left = model.emptying {
                HStack { ProgressView().controlSize(.small); Text("Deleting, \(left) left…").foregroundStyle(.secondary).monospacedDigit() }
            } else if model.link == .online {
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
        } header: { Text("Camera's SD Card") } footer: {
            #if os(iOS)
            Text("Each one is deleted only after its copy here has been checked. Leave “Delete once collected” off if another device also collects them. The camera doesn't tell how much room is left.")
            #else
            Text("The camera doesn't tell how much room is left.").frame(maxWidth: .infinity, alignment: .leading)
            #endif
        }
    }

    private var summary: String {
        guard !model.onCamera.isEmpty else { return "None" }
        return "\(model.onCamera.count)" + (model.cardBytes.map { " · " + $0.formatted(.byteCount(style: .file)) } ?? "")
    }
}

@MainActor var deviceName: String {
    #if os(iOS)
    UIDevice.current.model
    #else
    "Mac"
    #endif
}
