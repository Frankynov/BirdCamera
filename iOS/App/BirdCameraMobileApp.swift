import SwiftUI

@main struct BirdCameraMobileApp: App {
    @State private var model = AppModel()
    @State private var hasBegun = false
    @Environment(\.scenePhase) private var phase

    init() { Settings.register() }

    var body: some Scene {
        WindowGroup {
            PhoneView().environment(model)
                .onChange(of: phase, initial: true) {
                    switch phase {
                    case .active:
                        if hasBegun { model.setVisible(true) } else { hasBegun = true; model.begin() }
                    case .background: model.suspend(); CardNotice.scheduleCheck()
                    default: break
                    }
                }
        }
        .backgroundTask(.appRefresh(CardNotice.task)) {
            await CardNotice.scheduleCheck()
            await model.checkCardInBackground()
        }
    }
}
