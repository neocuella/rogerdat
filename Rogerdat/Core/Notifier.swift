import AppKit
import UserNotifications

/// macOS notifications for agents that finish, fail or need the user. "Needs you" notifications
/// carry a Reply action; clicking any notification opens that agent.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    nonisolated private static let needsYouCategory = "AGENT_NEEDS_YOU"
    nonisolated private static let updateCategory = "AGENT_UPDATE"
    nonisolated private static let replyAction = "REPLY"

    weak var store: AppStore?

    func setUp(store: AppStore) {
        self.store = store
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyAction, title: "Reply", options: [],
            textInputButtonTitle: "Send", textInputPlaceholder: "Your answer…")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.needsYouCategory, actions: [reply], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.updateCategory, actions: [], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(agent: AgentConfig, status: AgentStatus, note: String, message: String) {
        let content = UNMutableNotificationContent()
        switch status {
        case .needsYou:
            content.title = note.hasPrefix("Blocked") ? "\(agent.name) needs permission" : "\(agent.name) has a question"
            content.categoryIdentifier = note.hasPrefix("Blocked") ? Self.updateCategory : Self.needsYouCategory
        case .error:
            content.title = switch FailureReason(note) {
            case .connection: "\(agent.name) lost the connection"
            case .signIn: "\(agent.name)'s subscription isn't signed in"
            case .threadInUse: "\(agent.name)'s thread is open in another app"
            case .other: "\(agent.name) ran into a problem"
            }
            content.categoryIdentifier = Self.updateCategory
        case .rateLimited:
            content.title = "\(agent.name) hit the usage limit"
            content.categoryIdentifier = Self.updateCategory
        case .done:
            content.title = "\(agent.name) finished"
            content.categoryIdentifier = Self.updateCategory
        case .idle, .working, .interrupted:
            return
        }
        let body = status == .needsYou || status == .done ? message : note
        content.body = String(body.split(separator: "\n").first { !$0.isEmpty } ?? "").prefix(200).description
        content.sound = status == .done ? nil : .default
        content.userInfo = ["agentID": agent.id.uuidString]
        content.threadIdentifier = agent.id.uuidString
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func postUsageWarning(account: Account, percent: Double, resetsAt: Date?) {
        let content = UNMutableNotificationContent()
        content.title = "\(account.label) is at \(Int(percent))% of its 5-hour limit"
        content.body = resetsAt.map { "Resets \($0.formatted(date: .omitted, time: .shortened)). Consider moving busy agents to another subscription." }
            ?? "Consider moving busy agents to another subscription."
        content.categoryIdentifier = Self.updateCategory
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let idString = info["agentID"] as? String, let id = UUID(uuidString: idString) else { return }
        let reply = (response as? UNTextInputNotificationResponse)?.userText
        let isReply = response.actionIdentifier == Self.replyAction
        await MainActor.run {
            guard let store = self.store else { return }
            if isReply, let reply, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store.runtime(for: id).send(reply)
            } else {
                store.reveal(id)
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
