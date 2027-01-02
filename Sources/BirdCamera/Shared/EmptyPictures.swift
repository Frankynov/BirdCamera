import BirdCameraCore
import SwiftUI

struct EmptyPictures: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.hasLoaded { message } else { Color.clear }
    }

    private var message: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: { Text(help) } actions: {
            if model.link == .offline, model.absence == .silent { Button("Find Camera…") { model.findsCamera = true }.buttonStyle(.borderedProminent) }
            #if os(iOS)
            if model.link == .offline, model.absence == .notAllowed, let page = URL(string: UIApplication.openSettingsURLString) {
                Link("Open Settings", destination: page).buttonStyle(.borderedProminent)
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: LocalizedStringKey {
        switch model.link {
        case .connecting: "Looking for the Camera"
        case .online: model.hasListed ? "No Birds Yet" : "Camera Found"
        case .offline:
            switch model.absence { case .silent: "Camera Not Found"; case .notAllowed: "Network Access Is Off"; case .noNetwork: "Not Connected to Wi-Fi" }
        }
    }

    private var symbol: String {
        switch model.link {
        case .connecting: "wifi"
        case .online: "bird"
        case .offline: model.absence == .notAllowed ? "lock" : "wifi.slash"
        }
    }

    private var help: String {
        switch model.link {
        case .connecting: "This can take up to half a minute."
        case .online:
            !model.hasListed ? "Asking for its pictures…"
                : model.isCapturing ? "Pictures appear here as soon as something moves." : "Start the capture, and pictures will appear here by themselves."
        case .offline:
            switch model.absence {
            case .silent: "Check that the camera has power and is on the same Wi-Fi as this device.\nIt will appear here by itself."
            case .notAllowed: FindCamera.accessHelp
            case .noNetwork: "Connect this device to the same Wi-Fi as the camera.\nIt will appear here by itself."
            }
        }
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
