import Foundation

enum NativeHumanCopy {
    static func eventStreamTitle(_ state: EventStreamState) -> String? {
        switch state {
        case .off: return nil
        case .connecting: return "Connecting…"
        case .live: return "Live updates connected"
        case .reconnecting: return "Reconnecting…"
        case .checkingRegularly: return "Checking for changes"
        }
    }

    static func eventStreamDetail(_ state: EventStreamState) -> String? {
        switch state {
        case .off: return nil
        case .connecting: return "Getting the latest from your agents."
        case .live: return "New changes will appear as they arrive."
        case .reconnecting:
            return "Live updates are paused. Reconnecting; showing the latest we have."
        case .checkingRegularly:
            return "Live updates aren't available. We'll check for changes regularly."
        }
    }

    static func connectionSummary(
        _ state: ConnectionState,
        environmentName: String,
        eventStreamState: EventStreamState
    ) -> String {
        if eventStreamState == .connecting, state != .simulated {
            return "You're viewing \(environmentName). Connecting to your agents."
        }
        let keepsTrying = eventStreamState == .reconnecting ? " We'll keep trying." : ""
        switch state {
        case .live:
            switch eventStreamState {
            case .live:
                return "You're viewing \(environmentName). Live updates are connected."
            case .reconnecting:
                return "You're viewing \(environmentName). Live updates are paused. Reconnecting; showing the latest we have."
            case .checkingRegularly:
                return "You're viewing \(environmentName). Live updates aren't available. We'll check for changes regularly."
            case .off, .connecting:
                return "You're viewing \(environmentName). The latest board check succeeded."
            }
        case .cached: return "Couldn't reach your agents. Showing the latest saved copy.\(keepsTrying)"
        case .offline: return "Couldn't reach your agents. No saved copy is available yet.\(keepsTrying)"
        case .simulated: return "Demo data — not your real board."
        }
    }

    static func feedExplanation(_ status: NativeFeedStatus) -> String {
        switch status {
        case .live: "This section is up to date."
        case .cached: "We couldn't load the latest copy. Showing what was saved."
        case .offline: "Couldn't reach your agents. Nothing has been saved here yet."
        case .demo: "Demo data — not your real board."
        case .capabilityOff: "This part isn't available for this connection."
        }
    }

    static func feedStatusLabel(_ status: NativeFeedStatus) -> String {
        switch status {
        case .live: "UP TO DATE"
        case .cached: "SAVED COPY"
        case .offline: "UNAVAILABLE"
        case .demo: "DEMO"
        case .capabilityOff: "NOT TURNED ON"
        }
    }

    static func eventLabel(_ type: String?) -> String {
        guard let type, !type.isEmpty else { return "Update" }
        switch type {
        case "completed": return "Finished"
        case "blocked": return "Stuck"
        case "gave_up": return "Work stopped"
        case "worker_lost": return "Work stopped unexpectedly"
        case "protocol_violation": return "Unexpected response"
        case "heartbeat": return "Agent checked in"
        case "claimed": return "Work started"
        case "spawned": return "Agent started"
        case "reclaimed": return "Work started again"
        case "created": return "Task created"
        case "commented": return "Note added"
        case "rate_limited": return "Work delayed"
        case "unblocked": return "No longer stuck"
        case "crashed": return "Work stopped unexpectedly"
        default: return "Other update"
        }
    }

    static func notificationLabel(
        eventType: String,
        notificationClass: HermesNotificationClass
    ) -> String {
        switch notificationClass {
        case .completed: "Finished"
        case .failed: eventLabel(eventType)
        case .blocked: "Task is stuck"
        case .approvalRequired: "Needs your review"
        }
    }

    static func notificationMessage(_ notification: HermesNotification) -> String {
        let detail = notification.message.trimmingCharacters(in: .whitespacesAndNewlines)
        switch notification.notificationClass {
        case .completed:
            return detail.isEmpty ? "The board marks this task as finished." : detail
        case .blocked:
            return detail.isEmpty ? "The board marks this task as stuck." : detail
        case .approvalRequired:
            let readableDetail = detail.replacingOccurrences(
                of: #"^\s*review-required:\s*"#,
                with: "",
                options: [.regularExpression, .caseInsensitive])
            return readableDetail.isEmpty
                ? "This task is waiting for your review."
                : "This task needs your review: \(readableDetail)"
        case .failed:
            return detail.isEmpty
                ? "\(eventLabel(notification.eventType)) on this task."
                : detail
        }
    }

    static func agentDisplayName(_ callsign: String) -> String {
        switch callsign {
        case "antman": "Ant-Man"
        case "captainmarvel": "Captain Marvel"
        case "doctorstrange": "Doctor Strange"
        case "ironman": "Iron Man"
        default: callsign.capitalized
        }
    }

    /// "UP TO DATE" as "Up to date", for labels that sit beside other words.
    static func sentenceCase(_ label: String) -> String {
        label.prefix(1).uppercased() + label.dropFirst().lowercased()
    }

    static func assigneeDisplayName(_ rawName: String) -> String {
        let canonical = AgentRoster.canonicalAssignee(rawName)
        if canonical == "unassigned" { return "Unassigned" }
        return AgentRoster.profile(callsign: canonical).map { agentDisplayName($0.callsign) } ?? rawName
    }

    static func taskAttentionCopy(_ count: Int) -> String {
        count == 1 ? "1 task needs your attention." : "\(count) tasks need your attention."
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
        case _ where eventStream == .connecting && connection != .simulated:
            badge = ("CONNECTING", .neutral)
        case .live:
            switch eventStream {
            case .live: badge = ("CONNECTED", .live)
            case .reconnecting: badge = ("RECONNECTING", .cached)
            case .checkingRegularly: badge = ("CHECKING FOR CHANGES", .neutral)
            case .off, .connecting: badge = ("CHECKED", .neutral)
            }
        case .cached:
            badge = ("SAVED COPY", .cached)
        case .offline:
            badge = ("UNAVAILABLE", .offline)
        case .simulated:
            badge = ("DEMO", .neutral)
        }

        let bannerTone: NativeStatusTone?
        switch eventStream {
        case .off: bannerTone = nil
        case .connecting: bannerTone = .neutral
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
        } else if eventStream == .reconnecting {
            switch connection {
            case .cached:
                detail = "Couldn't reach your agents. Showing the latest saved copy; we'll keep trying."
            case .offline:
                detail = "Couldn't reach your agents. Nothing has been saved here yet; we'll keep trying."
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
