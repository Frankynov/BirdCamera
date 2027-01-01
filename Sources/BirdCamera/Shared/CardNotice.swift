import BirdCameraCore
import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

/// The notification that the camera's card is almost full: once when it runs low, once more when it's full.
enum CardNotice {
    private static let id = "card"

    static func allow() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// The system shows nothing while the app is in front: the warning is in the window by then.
    static func update(_ card: CardSpace) {
        let before = Settings.cardLevelNotified
        Settings.cardLevelNotified = card.level.rawValue
        if card.level == .fine, before > 0 { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id]) }
        guard Settings.notifiesCard, card.level.rawValue > before else { return }
        let content = UNMutableNotificationContent()
        content.title = card.level == .full ? "Camera card probably full" : "Camera card almost full"  // longer ones are cut off
        content.body = card.advice
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    #if os(iOS)
    static let task = "be.fgilbert.birdcamera.card"

    /// iOS chooses the moment, and skips it if the app is hardly ever used.
    static func scheduleCheck() {
        guard Settings.notifiesCard, Settings.cardSize > 0 else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: task); return }
        let request = BGAppRefreshTaskRequest(identifier: task)
        request.earliestBeginDate = .now.addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif
}

extension CardSpace {
    /// An estimate: no more digits than it deserves.
    var leftText: String {
        let step: Double = left >= 10_000_000_000 ? 1e9 : 1e8
        return "About \(Int64((Double(left) / step).rounded() * step).formatted(.byteCount(style: .file))) left"
    }


    var warningTitle: String { level == .full ? "The camera's SD card is probably full" : "The camera's SD card is almost full" }
    var advice: String {
        level == .full ? "The camera stops taking pictures until you delete some." : "\(leftText). Delete what you've collected to make room."
    }
    /// Nil while there's enough room.
    var warning: String? { level == .fine ? nil : "\(warningTitle). \(advice)" }
}

/// Asks for the permission when it's turned on, and not before.
struct CardNoticeToggle: View {
    @AppStorage("notifiesCard") private var notifies = false
    @State private var isDenied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Toggle("Notify me when it's almost full", isOn: Binding(get: { notifies }, set: { on in
            guard on else { notifies = false; return }
            Task { notifies = await CardNotice.allow(); isDenied = !notifies }
        }))
        if isDenied {
            Button("Allow Notifications in Settings…") {
                #if os(iOS)
                let page = UIApplication.openNotificationSettingsURLString
                #else
                let page = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                #endif
                if let url = URL(string: page) { openURL(url) }
            }
        }
    }
}
