import Foundation

enum NativeHumanCopy {
    static func eventStreamTitle(_ state: EventStreamState) -> String? {
        switch state {
        case .off: return nil
        case .live: return "Live updates on"
        case .reconnecting: return "Reconnecting…"
        case .checkingRegularly: return "Checking regularly"
        }
    }

    static func eventStreamDetail(_ state: EventStreamState) -> String? {
        switch state {
        case .off: return nil
        case .live: return "Changes will appear here as they happen."
        case .reconnecting:
            return "Live updates paused. We're reconnecting — showing the latest we have."
        case .checkingRegularly:
            return "Live updates aren't available, so we'll check for changes regularly."
        }
    }

    static func connectionSummary(
        _ state: ConnectionState,
        environmentName: String,
        eventStreamState: EventStreamState
    ) -> String {
        switch state {
        case .live:
            switch eventStreamState {
            case .live:
                return "You're viewing \(environmentName). Everything's up to date."
            case .reconnecting:
                return "You're viewing \(environmentName). Live updates are paused while we reconnect; showing the latest we have."
            case .checkingRegularly:
                return "You're viewing \(environmentName). Live updates aren't available, so we'll check for changes regularly."
            case .off:
                return "You're viewing \(environmentName). The latest board check succeeded."
            }
        case .cached: return "We couldn't reach the bridge. Showing the last board we saved."
        case .offline: return "We couldn't reach the bridge. There's no saved board to show yet."
        case .simulated: return "Demo data — not your real board."
        }
    }

    static func feedExplanation(_ status: NativeFeedStatus) -> String {
        switch status {
        case .live: "This section is up to date."
        case .cached: "We couldn't load the latest copy. Showing what was saved."
        case .offline: "We couldn't reach the bridge, and nothing has been saved here yet."
        case .demo: "Demo data — not your real board."
        case .capabilityOff: "This part isn't turned on for this environment."
        }
    }

    static func feedStatusLabel(_ status: NativeFeedStatus) -> String {
        switch status {
        case .live: "UP TO DATE"
        case .cached: "CACHED"
        case .offline: "OFFLINE"
        case .demo: "DEMO"
        case .capabilityOff: "OFF"
        }
    }

    static func eventLabel(_ type: String?) -> String {
        guard let type, !type.isEmpty else { return "Update" }
        switch type {
        case "completed": return "Finished"
        case "blocked": return "Blocked"
        case "gave_up": return "Gave up"
        case "worker_lost": return "Work stopped unexpectedly"
        case "protocol_violation": return "Unexpected bridge response"
        default: return type.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func notificationLabel(
        eventType: String,
        notificationClass: HermesNotificationClass
    ) -> String {
        switch notificationClass {
        case .completed: "Finished"
        case .failed: eventLabel(eventType)
        case .blocked: "Blocked"
        case .approvalRequired: "Needs your approval"
        }
    }

    static func notificationMessage(_ notification: HermesNotification) -> String {
        let detail = notification.message.trimmingCharacters(in: .whitespacesAndNewlines)
        switch notification.notificationClass {
        case .completed:
            return detail.isEmpty ? "This task was marked finished." : detail
        case .blocked:
            return detail.isEmpty ? "This task is blocked." : detail
        case .approvalRequired:
            let readableDetail = detail.replacingOccurrences(
                of: #"^\s*review-required:\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive])
            return readableDetail.isEmpty
                ? "This task is waiting for your approval."
                : "This task needs your approval: \(readableDetail)"
        case .failed:
            return detail.isEmpty
                ? "\(eventLabel(notification.eventType)) on this task."
                : detail
        }
    }

    static func agentDisplayName(_ callsign: String) -> String {
        callsign.capitalized
    }

    static func assigneeDisplayName(_ rawName: String) -> String {
        let canonical = AgentRoster.canonicalAssignee(rawName)
        if canonical == "unassigned" { return "Unassigned" }
        return AgentRoster.profile(callsign: canonical)?.callsign.capitalized ?? rawName
    }

    static func taskAttentionCopy(_ count: Int) -> String {
        count == 1 ? "1 task needs you." : "\(count) tasks need you."
    }
}

enum NativeStatusTone: Equatable {
    case live
    case cached
    case offline
    case neutral
}

struct NativeStatusPresentation: Equatable {
    var badgeTitle: String
    var badgeTone: NativeStatusTone
    var bannerMessage: String?
    var bannerTone: NativeStatusTone?

    static func derive(
        connection: ConnectionState,
        eventStream: EventStreamState
    ) -> NativeStatusPresentation {
        let badge: (title: String, tone: NativeStatusTone)
        switch connection {
        case .live:
            switch eventStream {
            case .live: badge = ("LIVE", .live)
            case .reconnecting: badge = ("RECONNECTING", .cached)
            case .checkingRegularly: badge = ("CHECKING REGULARLY", .neutral)
            case .off: badge = ("CHECKED", .neutral)
            }
        case .cached:
            badge = ("CACHED", .cached)
        case .offline:
            badge = ("OFFLINE", .offline)
        case .simulated:
            badge = ("DEMO", .neutral)
        }

        let bannerTone: NativeStatusTone?
        switch eventStream {
        case .off: bannerTone = nil
        case .live: bannerTone = .live
        case .reconnecting: bannerTone = .cached
        case .checkingRegularly: bannerTone = .neutral
        }

        var detail = NativeHumanCopy.eventStreamDetail(eventStream)
        if eventStream == .live {
            switch connection {
            case .cached:
                detail = "Live updates are connected, but some board details may still be out of date."
            case .offline:
                detail = "Live updates are connected, but no saved board is available yet."
            case .live, .simulated:
                break
            }
        }

        let bannerMessage: String?
        if connection == .simulated {
            bannerMessage = nil
        } else if let title = NativeHumanCopy.eventStreamTitle(eventStream),
                  let detail {
            let separator = title.hasSuffix("…") ? " " : ". "
            bannerMessage = "\(title)\(separator)\(detail)"
        } else {
            bannerMessage = nil
        }

        return NativeStatusPresentation(
            badgeTitle: badge.title,
            badgeTone: badge.tone,
            bannerMessage: bannerMessage,
            bannerTone: connection == .simulated ? nil : bannerTone)
    }
}
