import Sparkle

/// Automatic updates (Sparkle), from the latest GitHub release. The feed address and the signing key come from
/// Info.plist, written by build.sh: a copy built without them never checks.
@MainActor final class AppUpdater {
    static let shared = AppUpdater()
    private let controller: SPUStandardUpdaterController?

    private init() {
        controller = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? nil
            : SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var isAvailable: Bool { controller != nil }
    func checkForUpdates() { controller?.checkForUpdates(nil) }
}
