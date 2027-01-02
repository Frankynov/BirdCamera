import BirdCameraCore
import SwiftUI

/// Scans the network and lists the cameras it finds. Only runs while it's open.
struct FindCamera: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Pushed inside the iPhone's Adjust sheet, rather than a sheet over a sheet.
    var isPage = false
    @State private var cameras: [FoundCamera] = []
    @State private var progress = 0.0
    @State private var scanning = true
    @State private var notAllowed = false
    @State private var noNetwork = false
    @State private var round = 0
    /// A busy camera can miss the search although it's the one in use.
    private var isConnected: Bool { model.link == .online }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            Text("Find Camera").font(.headline).padding(.top, 18)
            content.frame(height: 270)
            HStack {
                Button("Search Again") { round += 1 }.disabled(scanning)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 420)
        .task(id: round) { await scan() }
        #else
        Group { if isPage { page } else { NavigationStack { page } } }
            .task(id: round) { await scan() }
        #endif
    }

    #if os(iOS)
    private var page: some View {
        content
            .navigationTitle("Find Camera").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isPage { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
                ToolbarItem(placement: .primaryAction) {
                    Button { round += 1 } label: { Label("Search Again", systemImage: "arrow.clockwise") }.disabled(scanning)
                }
            }
    }
    #endif

    @ViewBuilder private var content: some View {
        if cameras.isEmpty, !scanning {
            ContentUnavailableView {
                Label(notAllowed ? "Network Access Is Off" : isConnected ? "No Other Camera Found" : noNetwork ? "Not Connected to Wi-Fi" : "No Camera Found",
                      systemImage: notAllowed ? "lock" : isConnected ? "camera" : "wifi.slash")
            } description: {
                Text(notAllowed ? Self.accessHelp : isConnected ? "Bird Camera is connected to \(Settings.address)."
                     : noNetwork ? "Connect this device to the same Wi-Fi as the camera, then search again." : Self.notFoundHelp)
            }
        } else {
            Form {
                Section {
                    ForEach(cameras) { row($0) }
                    if scanning {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Searching your network…").foregroundStyle(.secondary)
                            ProgressView(value: progress)
                        }
                        .padding(.vertical, 4)
                    }
                } footer: {
                    if !cameras.isEmpty { Text("Choose your camera to connect to it.").frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func row(_ camera: FoundCamera) -> some View {
        Button {
            model.connect(to: camera.address)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "camera.fill").foregroundStyle(.tint).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(camera.address).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
                    Text(detail(camera)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if camera.address == Settings.address { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Current camera") }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func detail(_ camera: FoundCamera) -> String {
        let state = camera.capture.map { "Capturing \($0.title.lowercased())" } ?? "Stopped"
        return camera.address == camera.ip ? state : "\(camera.ip) · \(state)"
    }

    private func scan() async {
        cameras = []; progress = 0; notAllowed = false; scanning = true
        let search = NetworkScan(port: Settings.scanPort)
        noNetwork = search.hosts.isEmpty
        for await event in search.events() {
            switch event {
            case .progress(let value): progress = value
            case .found(let camera): withAnimation { cameras.append(camera) }
            case .notAllowed: notAllowed = true
            }
        }
        if !Task.isCancelled { withAnimation { scanning = false } }
    }

    private static let notFoundHelp = "Check that the camera has power and is on the same Wi-Fi as this device. It needs about two minutes to start.\n\nIf it has never joined your Wi-Fi, connect this device to the camera's own Wi-Fi."
    #if os(macOS)
    static let accessHelp = "Allow Bird Camera in System Settings → Privacy & Security → Local Network."
    #else
    static let accessHelp = "Allow Local Network for Bird Camera in the Settings app."
    #endif
}
