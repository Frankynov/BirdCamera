import BirdCameraCore
import SwiftUI

struct EmptyPictures: View {
    @Environment(AppModel.self) private var model

    var body: some View {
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
