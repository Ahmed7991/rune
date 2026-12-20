import AppKit
import UserNotifications

/// Actionable macOS notifications: approve/deny a permission, or reply to a
/// finished session, straight from Notification Center.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    enum Kind { case permission, finished }

    private enum ID {
        static let permission = "rune.permission"
        static let permissionExternal = "rune.permission.external"
        static let finished = "rune.finished"
        static let finishedExternal = "rune.finished.external"
        static let approve = "rune.approve"
        static let deny = "rune.deny"
        static let reply = "rune.reply"
    }

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let approve = UNNotificationAction(identifier: ID.approve, title: "Approve Once", options: [])
        let deny = UNNotificationAction(identifier: ID.deny, title: "Deny", options: [.destructive])
        let reply = UNTextInputNotificationAction(identifier: ID.reply, title: "Reply", options: [],
                                                  textInputButtonTitle: "Send", textInputPlaceholder: "Message Claude…")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: ID.permission, actions: [approve, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: ID.permissionExternal, actions: [], intentIdentifiers: []),
            UNNotificationCategory(identifier: ID.finished, actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: ID.finishedExternal, actions: [], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func post(entry e: QueueEntry, hosted: Bool, kind: Kind) {
        let content = UNMutableNotificationContent()
        let project = projectName(e.projectPath)
        switch kind {
        case .permission:
            content.title = "Permission needed · \(project)"
            content.body = e.hint.map { "\(e.title)\n\($0)" } ?? e.title
            content.categoryIdentifier = hosted ? ID.permission : ID.permissionExternal
            content.sound = .default
            content.interruptionLevel = .timeSensitive
        case .finished:
            content.title = "Claude finished · \(project)"
            content.body = e.title
            content.categoryIdentifier = hosted ? ID.finished : ID.finishedExternal
            content.sound = .default
        }
        content.threadIdentifier = e.projectPath
        content.userInfo = ["sessionID": e.sessionID, "project": e.projectPath, "title": e.title]
        let req = UNNotificationRequest(identifier: "rune.\(e.sessionID)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    static func clear(sessionID: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["rune.\(sessionID)"])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        guard let id = info["sessionID"] as? String, let project = info["project"] as? String else { done(); return }
        let title = info["title"] as? String ?? ""
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let model = AppModel.shared
                switch action {
                case ID.approve, ID.deny:
                    if !model.answerPermission(id, approve: action == ID.approve, focus: false) {
                        AppDelegate.showMainWindow()
                        model.open(sessionID: id, project: project, title: title)
                    }
                case ID.reply:
                    if !model.sendReply(id, text: text ?? "", focus: false) {
                        AppDelegate.showMainWindow()
                        model.open(sessionID: id, project: project, title: title)
                    }
                default:
                    AppDelegate.showMainWindow()
                    model.open(sessionID: id, project: project, title: title)
                }
            }
            done()
        }
    }
}
