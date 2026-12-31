import SwiftUI

@main struct BirdCameraApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Bird Camera", id: "main") {
            ContentView().environment(delegate.model).frame(minWidth: 620, minHeight: 420)
        }
        .defaultSize(width: 980, height: 680)
        .windowResizability(.contentMinSize)
        .commands { CameraCommands(model: delegate.model) }
        SwiftUI.Settings { SettingsView().environment(delegate.model) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.register()
        model.begin()
    }
    func applicationDidChangeOcclusionState(_ notification: Notification) {
        model.setVisible(NSApp.occlusionState.contains(.visible))
    }
    /// Closing the window ends every contact with the camera.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct CameraCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Picture") { model.openSelection() }.keyboardShortcut("o").disabled(model.selection.isEmpty)
            Button("Save to Photos") { model.saveToPhotos(model.selection) }.keyboardShortcut("s").disabled(model.selection.isEmpty)
        }
        CommandMenu("Camera") {
            Button("Capture Photos") { model.start(.photo) }.keyboardShortcut("1").disabled(model.link != .online || model.session?.capture == .photo)
            Button("Capture Videos") { model.start(.video) }.keyboardShortcut("2").disabled(model.link != .online || model.session?.capture == .video)
            Button("Capture a Timelapse") { model.start(.timelapse) }.keyboardShortcut("3").disabled(model.link != .online || model.session?.capture == .timelapse)
            Button("Stop Capture") { model.stop() }.keyboardShortcut(".").disabled(!model.isCapturing)
            Divider()
            Button(model.isLive ? "Hide Live View" : "Show Live View") { model.toggleLive() }.keyboardShortcut("l").disabled(model.link != .online)
            Button("Find Camera…") { model.findsCamera = true }
            Button("Check Now") { model.checkNow() }.keyboardShortcut("r")
        }
    }
}
