import BirdCameraCore
import SwiftUI

/// Everything by itself, or only what's opened.
struct DownloadToggle: View {
    @Environment(AppModel.self) private var model
    @AppStorage("downloadsAll") private var downloadsAll = true

    var body: some View {
        Toggle(isOn: $downloadsAll) {
            Text("Download everything automatically")
            #if os(macOS)
            Text("When off, only small pictures come by themselves. Open one to watch it, then keep or discard it.")
            #endif
        }
        .onChange(of: downloadsAll) { model.changedDownloads() }
    }
}

/// How much the cache takes, and a way to empty it.
struct CacheRow: View {
    @Environment(AppModel.self) private var model
    @State private var confirms = false

    var body: some View {
        let opened = model.pictures.filter(\.isOpened), lost = opened.count { !model.isOnCamera($0) }
        LabeledContent("Cache") {
            HStack(spacing: 12) {
                Text(model.storage?.cacheBytes.formatted(.byteCount(style: .file)) ?? "").monospacedDigit()
                Button("Clear…") { confirms = true }
                    #if os(iOS)
                    .buttonStyle(.borderless)
                    #endif
                    .disabled((model.storage?.cacheBytes ?? 0) == 0)
                    .confirmationDialog("Clear the cache?", isPresented: $confirms, titleVisibility: .visible) {
                        Button("Clear Cache", role: .destructive) { model.clearCache() }
                    } message: {
                        Text("Small pictures come back when you look at them."
                             + (opened.isEmpty ? "" : " \(opened.count) opened \(opened.count == 1 ? "item" : "items") you haven't kept will go too.")
                             + (lost == 0 ? "" : " \(lost) of them may no longer be on the camera."))
                    }
            }
        }
        .task(id: model.days) { await model.measureStorage() }
    }
}

#if os(iOS)
struct StorageSections: View {
    @Environment(AppModel.self) private var model
    @State private var confirms = false

    var body: some View {
        Section { DownloadToggle() } footer: {
            Text("When off, only small pictures come by themselves. Open one to watch it, then keep or discard it.")
        }
        Section {
            LabeledContent("Downloaded") { Text(summary).monospacedDigit().contentTransition(.numericText()) }
            CacheRow()
            if model.isFreeing {
                HStack { ProgressView().controlSize(.small); Text("Deleting…").foregroundStyle(.secondary) }
            } else {
                let here = model.pictures.filter(\.isHere), there = here.count(where: model.isOnCamera), lost = here.count - there
                let knows = model.link == .online
                Button("Delete Downloaded Items…", role: .destructive) { confirms = true }
                    .disabled(here.isEmpty || model.emptying != nil)
                    .confirmationDialog("Delete downloads from this \(deviceName)?", isPresented: $confirms, titleVisibility: .visible) {
                        if knows, there > 0 { Button(lost == 0 ? "Delete \(Self.items(there))" : "Delete \(Self.items(there)) Still on the Camera", role: .destructive) { model.freeStorage(all: false) } }
                        if lost > 0 || !knows { Button(here.count == 1 ? "Delete 1 Item" : "Delete All \(here.count) Items", role: .destructive) { model.freeStorage(all: true) } }
                    } message: {
                        if !knows { Text("The camera isn't connected right now, so the app can't tell which ones it still has. Any it no longer has would be lost for good.") }
                        else if lost == 0 { Text("They stay on the camera, and you can open them from there.") }
                        else { Text("\(lost) \(lost == 1 ? "is" : "are") no longer on the camera: deleting \(lost == 1 ? "it" : "them") here can't be undone.") }
                    }
            }
        } header: { Text("Storage on This \(deviceName)") } footer: {
            Text("Nothing is deleted from the camera or from Photos. Deleted downloads aren't downloaded again by themselves.")
        }
    }

    private var summary: String {
        guard let storage = model.storage, storage.kept > 0 else { return model.storage == nil ? "" : "None" }
        return "\(storage.kept) · \(storage.keptBytes.formatted(.byteCount(style: .file)))"
    }
    private static func items(_ count: Int) -> String { count == 1 ? "1 Item" : "\(count) Items" }
}
#endif
