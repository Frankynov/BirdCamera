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
        model.launch()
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
    @AppStorage("layout") private var layout = PictureLayout.grid

    private func shows(_ one: PictureLayout) -> Binding<Bool> { Binding { layout == one } set: { _ in layout = one; model.preview = nil } }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if AppUpdater.shared.isAvailable { Button("Check for Updates…") { AppUpdater.shared.checkForUpdates() } }
        }
        CommandGroup(after: .newItem) {
            Button { model.openSelection() } label: { Label("Open Picture", systemImage: "eye") }.keyboardShortcut("o").disabled(model.selection.isEmpty || model.preview != nil)
            Button { model.saveToPhotos(model.selection) } label: { Label("Save to Photos", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s").disabled(model.areSaved(model.selection))
            Divider()
            let here = Set(model.pictures.filter { $0.isHere && model.selection.contains($0.url) }.map(\.url)), away = model.selection.subtracting(here)
            Button { model.download(away) } label: { Label("Keep on This Mac", systemImage: "arrow.down.circle") }.disabled(away.isEmpty || model.link != .online)
            Button { NSWorkspace.shared.activateFileViewerSelecting(Array(here)) } label: { Label("Show in Finder", systemImage: "folder") }.disabled(here.isEmpty)
            Button { NSWorkspace.shared.open(model.folder.url) } label: { Label("Open Picture Folder", systemImage: "folder") }.disabled(!model.folder.isAvailable)
            Divider()
            Button {
                // While someone types, in the settings for instance, the same keys clear the line.
                if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable { text.deleteToBeginningOfLine(nil) } else { model.askToDelete(model.selection) }
            } label: { Label(model.deleteTitle(model.selection), systemImage: "trash") }
                .keyboardShortcut(.delete).disabled(!model.canDelete(model.selection))
        }
        CommandGroup(before: .toolbar) {
            Toggle(isOn: shows(.grid)) { Label("as Grid", systemImage: PictureLayout.grid.symbol) }.keyboardShortcut("1")
            Toggle(isOn: shows(.list)) { Label("as List", systemImage: PictureLayout.list.symbol) }.keyboardShortcut("2")
            Divider()
            Button { model.toggleLive() } label: { Label(model.isLive ? "Hide Live View" : "Show Live View", systemImage: model.isLive ? "eye.slash" : "eye") }
                .keyboardShortcut("l").disabled(model.link != .online || model.preview != nil)
            Divider()
        }
        CommandGroup(before: .help) {
            Button("How Bird Camera Works") { model.showsWelcome = true }.disabled(model.isWelcoming)
        }
        CommandMenu("Camera") {
            Button("Capture Photos") { model.start(.photo) }.disabled(model.link != .online || model.session?.capture == .photo)
            Button("Capture Videos") { model.start(.video) }.disabled(model.link != .online || model.session?.capture == .video)
            Button("Capture a Timelapse") { model.start(.timelapse) }.disabled(model.link != .online || model.session?.capture == .timelapse)
            Button("Stop Capture") { model.stop() }.keyboardShortcut(".").disabled(!model.isCapturing || model.link != .online)
            Divider()
            Button("Adjust") { model.preview = nil; model.showsSettings = true }.keyboardShortcut("j").disabled(model.link != .online)
            Divider()
            Button("Find Camera…") { model.findsCamera = true }
            Button("Check Now") { model.checkNow() }.keyboardShortcut("r")
        }
    }
}
