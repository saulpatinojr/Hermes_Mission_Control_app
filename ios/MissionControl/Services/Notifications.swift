import Foundation

func deriveNotifications(events: [HermesBoardEvent]) -> [HermesNotification] {
    events.compactMap { event in
        let notificationClass: HermesNotificationClass
        switch event.type {
        case "completed":
            notificationClass = .completed
        case "gave_up", "worker_lost", "protocol_violation":
            notificationClass = .failed
        case "blocked":
            notificationClass = isReviewRequired(event.message)
                || isReviewRequired(event.payloadText)
                ? .approvalRequired
                : .blocked
        default:
            return nil
        }
        return HermesNotification(
            id: String(event.eventId),
            eventId: event.eventId,
            taskId: event.taskId,
            taskTitle: event.taskTitle,
            notificationClass: notificationClass,
            message: event.message,
            createdAt: event.createdAt,
            eventType: event.type)
    }
}

func countUnread(notifications: [HermesNotification], cursor: Int?) -> Int {
    guard let cursor else { return 0 }
    return notifications.reduce(0) { count, notification in
        count + (notification.eventId > cursor ? 1 : 0)
    }
}

private func isReviewRequired(_ text: String) -> Bool {
    text.range(of: "review-required:\\s*", options: [.regularExpression, .caseInsensitive]) != nil
}

struct NotificationCursorStore {
    static let keyPrefix = "hermes.desktop.notifications.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(scope: String) -> String {
        "\(keyPrefix):\(scope)"
    }

    func read(scope: String) -> Int? {
        guard let value = defaults.object(forKey: Self.key(scope: scope)) as? NSNumber else { return nil }
        let cursor = value.intValue
        return cursor >= 0 ? cursor : nil
    }

    func write(eventId: Int, scope: String) {
        guard eventId >= 0 else { return }
        defaults.set(eventId, forKey: Self.key(scope: scope))
    }
}
