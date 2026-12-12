import AppKit
import AutoGitCore
import UserNotifications

/// Posts the summary notice of a fetch or a pass (NTF-1). Only the Rounds app posts: a bare `swift run` binary has no
/// bundle ID, and demo mode shows no real changes.
@MainActor
enum Notifier {
    static let key = "notify"
    private static let clicks = NoticeClicks()

    static var canPost: Bool { Bundle.main.bundleIdentifier == "com.henryqw.rounds" && !Demo.isOn }

    /// The switch "Notify about changes" of the Notifications page of Rounds Settings: on until the user turns it off.
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Takes the clicks at launch, so a notice from an earlier run opens My PRs too.
    static func start() {
        if canPost { UNUserNotificationCenter.current().delegate = clicks }
    }

    /// Asks for authorization at the first notice; macOS asks the user one time and then keeps the answer.
    static func post(_ notice: Notice?) {
        guard let notice, isOn, canPost, AutoGitFeature.isEnabled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = clicks
        let (title, body) = (notice.title, notice.body)
        Task {
            do {
                // The user can turn House Rules off while macOS asks.
                guard try await center.requestAuthorization(options: [.alert]), AutoGitFeature.isEnabled else { return }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            } catch {
                NSLog("House Rules cannot post a notification: %@", error.localizedDescription)
            }
        }
    }

    /// A click on a notice opens My PRs through the View menu item, which calls `AutoGitModel.show` as the user's click does.
    static func openMyPRs() {
        guard let key = Page.myPRs.key, let (menu, index) = Demo.menuItem(String(key.character), in: NSApp.mainMenu) else { return }
        menu.performActionForItem(at: index)
    }
}

/// Shows a notice also while House Rules is in front, and opens My PRs on a click.
private final class NoticeClicks: NSObject, UNUserNotificationCenterDelegate, Sendable {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in Notifier.openMyPRs() }
        completionHandler()
    }
}
