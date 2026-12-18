import Foundation
import UserNotifications

final class NotificationServiceExtension: UNNotificationServiceExtension {
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttemptContent: UNMutableNotificationContent?
    private var originalContent: UNNotificationContent?
    private let completionLock = NSLock()

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        self.contentHandler = contentHandler
        originalContent = request.content
        bestAttemptContent = request.content.mutableCopy() as? UNMutableNotificationContent

        let payload = NativePushPayload.parse(
            userInfo: request.content.userInfo,
            title: request.content.title,
            body: request.content.body)
        let agentID = payload?.agentID ?? ""
        if let pictureURL = NativeAgentPictureCatalog.pictureURL(forAgentID: agentID, in: .main),
           let attachment = try? UNNotificationAttachment(
               identifier: "agent-picture",
               url: pictureURL,
               options: nil) {
            bestAttemptContent?.attachments = [attachment]
        }

        completeWithBestContent()
    }

    override func serviceExtensionTimeWillExpire() {
        completeWithBestContent()
    }

    private func completeWithBestContent() {
        completionLock.lock()
        let handler = contentHandler
        let content = bestAttemptContent ?? originalContent
        self.contentHandler = nil
        completionLock.unlock()
        guard let handler, let content else { return }
        handler(content)
    }
}
