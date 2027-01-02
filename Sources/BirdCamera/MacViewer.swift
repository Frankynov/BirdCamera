import AVFoundation
import BirdCameraCore
import SwiftUI

/// One picture in the whole window, over the others. Arrows or two fingers for the next one, Space or Escape to go back.
/// What isn't here yet is fetched first: a video plays while it arrives.
struct MacViewer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var film = Film()
    @State private var cannotCome = false
    @State private var resumesLive = false
    /// Its place among the others, to show the next one once it's deleted.
    @State private var place = 0

    /// What the player holds.
    @MainActor @Observable final class Film {
        @ObservationIgnored let player = AVPlayer()
        private(set) var url: URL?
        @ObservationIgnored private var source: VideoSource?

        func open(_ url: URL, file: URL? = nil, source: VideoSource? = nil, plays: Bool) {
            // It was watched while it arrived: it goes on. Unless the system gave up, after two minutes without a single byte.
            guard url != self.url || player.currentItem?.status == .failed else { return }
            self.source = source
            self.url = url
            player.replaceCurrentItem(with: source.map { AVPlayerItem(asset: $0.asset) } ?? AVPlayerItem(url: file ?? url))
            if plays { player.play() }
        }
        func close() {
            guard url != nil else { return }
            url = nil
            source = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private struct Wish: Equatable { let url: URL?, isReady: Bool, isOnline: Bool }

    var body: some View {
        let pictures = model.inOrder, picture = pictures.first { $0.url == model.preview }
        ZStack(alignment: .top) {
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()  // also behind the toolbar, where the grid would show
            if let picture {
                Stage(pictures: pictures, picture: picture, film: film.url == picture.url ? film.player : nil, camera: model.camera,
                      go: { model.preview = $0.url }, close: { model.preview = nil }, delete: { model.askToDelete([picture.url]) })
                if picture.file == nil { arrival(of: picture).padding(12) }
            }
        }
        .task(id: Wish(url: picture?.url, isReady: picture?.file != nil, isOnline: model.link == .online)) { await play(picture) }
        .onChange(of: model.preview, initial: true) { place = pictures.firstIndex { $0.url == model.preview } ?? place }
        .onChange(of: pictures) {
            if let now = pictures.firstIndex(where: { $0.url == model.preview }) { place = now }
            else { model.preview = pictures.isEmpty ? nil : pictures[min(place, pictures.count - 1)].url }
        }
        .onAppear { resumesLive = model.pauseLive() }
        .onDisappear { film.close(); if resumesLive, model.isLive { model.continueLive() } }
        .accessibilityElement(children: .contain).accessibilityLabel(picture?.spokenName ?? "")
    }

    private func play(_ picture: BirdPicture?) async {
        cannotCome = false
        guard let picture else { return film.close() }
        if film.url != picture.url { film.close() }
        // With an arrow held down, the pictures only pass by.
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        if let file = picture.file {
            if picture.isVideo { film.open(picture.url, file: file, plays: !reduceMotion) }
            return
        }
        guard model.link == .online else { return }
        while !Task.isCancelled {
            guard let incoming = await model.open(picture) else { cannotCome = model.link == .online; return }
            guard !Task.isCancelled else { return }
            if picture.isVideo { film.open(picture.url, source: VideoSource(incoming), plays: !reduceMotion) }
            while incoming.state == .arriving { do { try await Task.sleep(for: .milliseconds(300)) } catch { return } }
            if incoming.state == .finished { return }  // and the list will soon say so
            film.close()
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func arrival(of picture: BirdPicture) -> some View {
        HStack(spacing: 10) {
            if model.link == .connecting { ProgressView().controlSize(.small); Text("Looking for the camera…") }
            else if model.link == .offline { Text("The camera can't be reached. The full \(picture.isVideo ? "video" : "photo") comes when it's back.") }
            else if cannotCome { Text("The camera can't send this one. This is its small picture.") }
            else if model.transfers.file == picture.remote {
                Text(model.transfers.sizeText.map { "Downloading, \($0)" } ?? "Downloading…").monospacedDigit()
                ProgressView(value: model.transfers.fraction).frame(width: 120)
            } else { ProgressView().controlSize(.small); Text("Waiting for the camera…") }
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: .capsule)
    }
}

private struct Stage: NSViewRepresentable {
    let pictures: [BirdPicture]
    let picture: BirdPicture
    let film: AVPlayer?
    let camera: CameraClient?
    let go: (BirdPicture) -> Void, close: () -> Void, delete: () -> Void

    func makeNSView(context: Context) -> PictureStage { PictureStage() }
    func updateNSView(_ stage: PictureStage, context: Context) {
        stage.pictures = pictures
        stage.camera = camera
        stage.go = go
        stage.close = close
        stage.delete = delete
        stage.show(picture, film: film)
    }
}
