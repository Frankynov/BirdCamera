import BirdCameraCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("address") private var address = ""
    @AppStorage("folder") private var folder = ""
    @AppStorage("deleteFromCamera") private var deleteFromCamera = true
    @AppStorage("resume") private var resume = true
    @State private var draft = ""
    @State private var choosing = false
    @State private var finding = false

    var body: some View {
        Form {
            Section("Camera") {
                TextField("Address", text: $draft, prompt: Text("mynaturewatchcamera.local"))
                    .onSubmit(apply)
                LabeledContent("On your network") { Button("Find Camera…") { finding = true } }
                Toggle(isOn: $resume) {
                    Text("Start capturing again after a battery change")
                    Text("Works while Bird Camera is open, and only if you hadn't stopped the capture yourself.")
                }
            }
            Section("Pictures") {
                LabeledContent("Folder") {
                    HStack {
                        Text(folder.replacingOccurrences(of: "/Users/\(NSUserName())/", with: "~/")).lineLimit(1).truncationMode(.middle).help(folder)
                        Button("Choose…") { choosing = true }
                    }
                }
                DownloadToggle()
                Toggle(isOn: $deleteFromCamera) {
                    Text("Remove pictures from the camera once collected")
                    Text("Only after the copy has been read back and matches.")
                }
                .onChange(of: deleteFromCamera) { if model.link == .online { model.collect() } }
                CacheRow()
            }
            Section { WelcomeAgain() }
        }
        .formStyle(.grouped)
        .frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .onAppear { draft = address }
        .onChange(of: address) { draft = address }
        .sheet(isPresented: $finding) { FindCamera().environment(model) }
        .onDisappear(perform: apply)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            Settings.choose(folder: url)
            model.reload()
            model.reconnect()
        }
    }

    private func apply() {
        guard draft != address else { return }
        guard CameraClient.url(from: draft) != nil else { draft = address; return }
        address = draft
        model.reconnect()
    }
}
