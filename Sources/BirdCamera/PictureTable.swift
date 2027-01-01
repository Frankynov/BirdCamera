import BirdCameraCore
import SwiftUI

private extension BirdPicture {
    var kindRank: Int { isVideo ? 1 : 0 }
    var sizeRank: Int64 { size ?? -1 }
    var placeRank: Int { isHere ? 2 : isOpened ? 1 : 0 }
}

/// The pictures as a list, in any order.
struct PictureTable<Menu: View>: View {
    @Environment(AppModel.self) private var model
    let open: (Set<URL>) -> Void
    @ViewBuilder let menu: (Set<URL>) -> Menu
    @State private var order = [KeyPathComparator(\BirdPicture.date, order: .reverse)]
    @AppStorage("listColumns") private var columns: TableColumnCustomization<BirdPicture>
    /// Sorted once, not at each drawing.
    @State private var sorted: [BirdPicture] = []

    init(open: @escaping (Set<URL>) -> Void, @ViewBuilder menu: @escaping (Set<URL>) -> Menu) {
        self.open = open
        self.menu = menu
        _columns = AppStorage(wrappedValue: TableColumnCustomization<BirdPicture>(), "listColumns")
    }

    var body: some View {
        @Bindable var model = model
        ScrollViewReader { scroller in
            Table(of: BirdPicture.self, selection: $model.selection, sortOrder: $order, columnCustomization: $columns) {
                TableColumn("Picture") { picture in
                    SmallPicture(picture: picture).frame(width: 71, height: 40).clipShape(.rect(cornerRadius: 4))
                        .overlay(alignment: .bottomLeading) { ArrivalBadge(picture: picture, size: 16).padding(3) }
                        .accessibilityHidden(true)
                        .environment(model)  // the cells of a table don't get it by themselves
                }
                .width(75).customizationID("picture").disabledCustomizationBehavior(.visibility)
                TableColumn("Date", value: \.date) { Text($0.date, format: .dateTime.weekday(.abbreviated).day().month().hour().minute().second()).monospacedDigit() }
                    .width(min: 130, ideal: 190).customizationID("date")
                TableColumn("Kind", value: \.kindRank) { Text($0.isVideo ? "Video" : "Photo") }.width(min: 50, ideal: 70).customizationID("kind")
                TableColumn("Size", value: \.sizeRank) { Text($0.size?.formatted(.byteCount(style: .file)) ?? "–").monospacedDigit() }.width(min: 60, ideal: 80).customizationID("size")
                TableColumn("Where", value: \.placeRank) { Text($0.isHere ? "On this Mac" : $0.isOpened ? "Opened, not kept" : "On the camera").foregroundStyle(.secondary) }.width(min: 90, ideal: 120).customizationID("where")
                TableColumn("Photos") { picture in
                    if model.savedToPhotos.contains(picture.name) { Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityLabel("Saved to Photos") }
                    else if model.savingLater.contains(picture.name) { Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Saving to Photos") }
                }
                .width(50).customizationID("photos")
            } rows: {
                ForEach(sorted) { picture in
                    TableRow(picture).itemProvider { picture.file.flatMap { NSItemProvider(contentsOf: $0) } }
                }
            }
            // Otherwise, rows that were never drawn count for less than their height, and scrolling to one misses it.
            .environment(\.defaultMinListRowHeight, 46)
            .contextMenu(forSelectionType: URL.self, menu: menu) { open($0) }  // also Return and a double-click
            .onKeyPress(keys: [.space], phases: .down) { _ in guard !model.selection.isEmpty else { return .ignored }; open(model.selection); return .handled }
            .onDeleteCommand { model.askToDelete(model.selection) }
            .onChange(of: order, initial: true) { sort() }
            .onChange(of: model.pictures) { sort() }
            .onDisappear { model.listed = nil }
            .onChange(of: model.preview) { if let url = model.preview { scroller.scrollTo(url) } }
            .onAppear { if let first = sorted.first(where: { model.selection.contains($0.url) }) { scroller.scrollTo(first.url) } }
        }
    }

    private func sort() {
        sorted = model.pictures.sorted(using: order)
        model.listed = sorted
    }
}
