import BirdCameraCore
import SwiftUI

struct EmptyPictures: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.hasLoaded { message } else { Color.clear }
    }

    private var message: some View {
        ContentUnavailableView {
            Label(model.link == .offline ? "Camera Not Found" : "No Birds Yet", systemImage: model.link == .offline ? "wifi.slash" : "bird")
        } description: {
            switch model.link {
            case .offline: Text("Check that the camera has power and is on the same Wi-Fi as this device.\nIt will appear here by itself.")
            case .connecting: Text("Looking for the camera…")
            case .online: Text(model.isCapturing ? "Pictures appear here as soon as something moves." : "Start the capture, and pictures will appear here by themselves.")
            }
        } actions: {
            if model.link == .offline { Button("Find Camera…") { model.findsCamera = true }.buttonStyle(.borderedProminent) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Over the last picture, when the live view has run for three minutes.
struct LivePaused: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 10) {
                Text("Paused to save the camera's battery").foregroundStyle(.white).multilineTextAlignment(.center)
                Button("Continue") { model.continueLive() }.buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .environment(\.colorScheme, .dark)
    }
}
