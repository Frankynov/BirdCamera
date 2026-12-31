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
        _ = AppUpdater.shared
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
        CommandGroup(after: .appInfo) {
            if AppUpdater.shared.isAvailable { Button("Check for Updates…") { AppUpdater.shared.checkForUpdates() } }
        }
        CommandGroup(after: .newItem) {
            Button { model.openSelection() } label: { Label("Open Picture", systemImage: "eye") }.keyboardShortcut("o").disabled(model.selection.isEmpty)
            Button { model.saveToPhotos(model.selection) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s").disabled(model.areSaved(model.selection))
            Divider()
            Button { NSWorkspace.shared.activateFileViewerSelecting(Array(model.selection)) } label: { Label("Show in Finder", systemImage: "folder") }
                .disabled(model.selection.isEmpty)
            Button { NSWorkspace.shared.open(model.folder.url) } label: { Label("Open Picture Folder", systemImage: "folder") }.disabled(!model.folder.isAvailable)
            Divider()
            Button { model.trash(model.selection) } label: { Label("Move to Trash", systemImage: "trash") }
                .keyboardShortcut(.delete).disabled(model.selection.isEmpty)
        }
        CommandGroup(before: .toolbar) {
            Button { model.toggleLive() } label: { Label(model.isLive ? "Hide Live View" : "Show Live View", systemImage: model.isLive ? "eye.slash" : "eye") }
                .keyboardShortcut("l").disabled(model.link != .online)
            Divider()
        }
        CommandMenu("Camera") {
            Button("Capture Photos") { model.start(.photo) }.keyboardShortcut("1").disabled(model.link != .online || model.session?.capture == .photo)
            Button("Capture Videos") { model.start(.video) }.keyboardShortcut("2").disabled(model.link != .online || model.session?.capture == .video)
            Button("Capture a Timelapse") { model.start(.timelapse) }.keyboardShortcut("3").disabled(model.link != .online || model.session?.capture == .timelapse)
            Button("Stop Capture") { model.stop() }.keyboardShortcut(".").disabled(!model.isCapturing)
            Divider()
            Button("Adjust") { model.showsSettings = true }.keyboardShortcut("j").disabled(model.link != .online)
            Divider()
            Button("Find Camera…") { model.findsCamera = true }
            Button("Check Now") { model.checkNow() }.keyboardShortcut("r")
        }
    }
}
