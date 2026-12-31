import Foundation

/// What stood between this app and the board, as far as the app can tell.
enum ConnectionTrouble: String, Codable, Equatable {
    /// This device had no internet.
    case device
    /// Nothing answered at the computer's address.
    case computer
    /// The computer answered, the board didn't.
    case board
    /// The computer answered and said no to this device.
    case refused

    /// Nil when the attempt was only called off, which says nothing.
    static func of(_ error: Error, computerAnswered: Bool) -> ConnectionTrouble? {
        if error is CancellationError { return nil }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return nil
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .device
            default: return computerAnswered ? .board : .computer
            }
        }
        if case .http(let status, _)? = error as? BridgeError {
            return status == 401 || status == 403 ? .refused : .board
        }
        return computerAnswered ? .board : .computer
    }

    /// For the list of interruptions. `device` is "This phone".
    func pastTitle(on device: String) -> String {
        switch self {
        case .device: "\(device) had no internet"
        case .computer: "Your computer didn’t answer"
        case .board: "The board had stopped"
        case .refused: "Your computer turned this app away"
        }
    }

    func nowTitle(on device: String) -> String {
        switch self {
        case .device: "\(device) has no internet"
        case .computer: "Can’t reach your computer"
        case .board: "The board doesn’t answer"
        case .refused: "Your computer turned this app away"
        }
    }

    var hint: String {
        switch self {
        case .device: "Check the Wi-Fi or mobile data."
        case .computer: "It may be off, asleep or without internet."
        case .board: "Your computer is on, but the board on it has stopped."
        case .refused: "Connect it again under Settings, Technical details."
        }
    }
}

struct ConnectionInterruption: Codable, Equatable, Identifiable {
    var trouble: ConnectionTrouble
    /// The last good check before it.
    var missedFrom: Date?
    var noticed: Date
    var backBy: Date?

    var id: Date { noticed }

    func words(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let start = ConnectionWatch.time(missedFrom ?? noticed, now: now, timeZone: timeZone)
        guard let backBy else { return "Missed since \(start)" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let isSameDay = calendar.isDate(backBy, inSameDayAs: missedFrom ?? noticed)
        let end = isSameDay
            ? HumanTimeFormatter.clock(backBy, timeZone: timeZone)
            : ConnectionWatch.time(backBy, now: now, timeZone: timeZone)
        return "Missed from \(start), back by \(end)"
    }
}

/// What this device saw of one connection. It only knows what happened while
/// the app was open, and the words on the page say so.
struct ConnectionWatch: Codable, Equatable {
    /// The first good check after the last trouble, or the first one ever.
    var goodSince: Date?
    var lastGood: Date?
    var lastTried: Date?
    /// Newest first.
    var interruptions: [ConnectionInterruption] = []

    static let mostInterruptions = 20

    var current: ConnectionInterruption? {
        guard let first = interruptions.first, first.backBy == nil else { return nil }
        return first
    }

    mutating func record(_ trouble: ConnectionTrouble?, at date: Date) {
        lastTried = date
        guard let trouble else {
            if current != nil {
                interruptions[0].backBy = date
                goodSince = date
            } else if goodSince == nil {
                goodSince = date
            }
            lastGood = date
            return
        }
        goodSince = nil
        if let current {
            // Once this device is online again, the reason behind it shows.
            if current.trouble == .device { interruptions[0].trouble = trouble }
            return
        }
        interruptions.insert(
            ConnectionInterruption(trouble: trouble, missedFrom: lastGood, noticed: date, backBy: nil),
            at: 0)
        interruptions = Array(interruptions.prefix(Self.mostInterruptions))
    }

    /// "7:10 AM" today, "Wed 8:04 PM" this week, "Dec 3, 8:04 PM" before that.
    static func time(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let clock = HumanTimeFormatter.clock(date, timeZone: timeZone)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = (0..<7).contains(days) ? "EEE" : "MMM d,"
        return "\(formatter.string(from: date)) \(clock)"
    }
}

struct ConnectionWatchStore {
    static let keyPrefix = "hermes.connection-watch.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(environmentID: String) -> ConnectionWatch {
        defaults.data(forKey: key(environmentID))
            .flatMap { try? JSONDecoder().decode(ConnectionWatch.self, from: $0) } ?? ConnectionWatch()
    }

    func save(_ watch: ConnectionWatch, environmentID: String) {
        guard let data = try? JSONEncoder().encode(watch) else { return }
        defaults.set(data, forKey: key(environmentID))
    }

    func clear(environmentID: String) {
        defaults.removeObject(forKey: key(environmentID))
    }

    private func key(_ environmentID: String) -> String { "\(Self.keyPrefix).\(environmentID)" }
}

/// "What we can see": each part of the way from this device to the agents,
/// with no more certainty than the app has.
struct ConnectionPageModel: Equatable {
    struct Row: Equatable, Identifiable {
        enum Tone: Equatable { case good, trouble, quiet }

        var id: String
        var title: String
        var words: String
        var tag: String
        var tone: Tone
    }

    struct Facts {
        /// "This phone"
        var device: String
        var connection: ConnectionState
        var liveUpdates: EventStreamState
        var isOtherComputer = false
        var watch: ConnectionWatch
        var boardFrom: Date?
        var lastChange: Date?
        var isChecking = false
        var notifications: (tag: String, words: String, isOn: Bool)
    }

    var title: String
    var words: String
    var isGood: Bool
    var rows: [Row]

    static func derive(
        _ facts: Facts,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> ConnectionPageModel {
        let isLive = facts.connection == .live
        let trouble = isLive ? nil : facts.watch.current?.trouble
        let since = facts.watch.goodSince.map { "Since \(ConnectionWatch.time($0, now: now, timeZone: timeZone))" }
        let lastGood = facts.watch.lastGood.map {
            "Last answered \(ConnectionWatch.time($0, now: now, timeZone: timeZone))"
        }

        var title = "Not checked yet"
        var words = "The app looks as soon as it can."
        if facts.connection == .simulated {
            title = "This is the demo"
            words = "No computer is contacted."
        } else if facts.isOtherComputer {
            title = "This isn’t the computer you saved"
            words = "Reading and changing stop until it matches again. See Settings, Technical details."
        } else if isLive {
            title = "Everything is running"
            let checked = facts.watch.lastGood.map { checkedWords($0, now: now, timeZone: timeZone) }
            words = [
                facts.watch.goodSince.map {
                    "No trouble seen since \(ConnectionWatch.time($0, now: now, timeZone: timeZone))."
                },
                checked,
            ].compactMap { $0 }.joined(separator: " ")
        } else if let trouble {
            title = trouble.nowTitle(on: facts.device)
            words = trouble.hint
        } else if facts.isChecking {
            title = "Checking…"
            words = "One moment."
        }

        var rows: [Row] = []
        func row(_ id: String, _ title: String, _ words: String, _ tag: String, _ tone: Row.Tone) {
            rows.append(Row(id: id, title: title, words: words, tag: tag, tone: tone))
        }

        switch trouble {
        case nil where isLive:
            row("device", facts.device, since ?? "Checked just now", "Online", .good)
            row("computer", "Your computer", since ?? "Checked just now", "Answering", .good)
        case nil:
            row("device", facts.device, "Not checked yet", "Can’t tell", .quiet)
            row("computer", "Your computer", lastGood ?? "Not checked yet", "Can’t tell", .quiet)
        case .device?:
            row("device", facts.device, "No Wi-Fi or mobile data", "Offline", .trouble)
            row("computer", "Your computer", lastGood ?? "Never answered yet", "Can’t tell", .quiet)
        case .computer?:
            row("device", facts.device, "Your computer’s address didn’t answer", "Has internet", .good)
            row("computer", "Your computer", lastGood ?? "Never answered yet", "Not answering", .trouble)
        case .board?, .refused?:
            row("device", facts.device, "It reached your computer", "Online", .good)
            row("computer", "Your computer", "It answered just now", "Answering", .good)
        }

        if isLive {
            let words = facts.lastChange.map {
                "Last change \(relative($0, now: now, timeZone: timeZone))"
            } ?? "Checked just now"
            row("board", "The board", words, "Up to date", .good)
        } else {
            let saved = facts.boardFrom.map {
                "Showing the one from \(HumanTimeFormatter.moment($0, relativeTo: now, timeZone: timeZone))"
            } ?? "None is saved on this device"
            switch trouble {
            case .board?: row("board", "The board", saved, "Not answering", .trouble)
            case .refused?: row("board", "The board", saved, "Closed to this app", .trouble)
            default: row("board", "The board", saved, facts.boardFrom == nil ? "Nothing yet" : "Saved copy", .quiet)
            }
        }

        switch facts.liveUpdates {
        case .live:
            row("live", "Live updates", "Changes appear by themselves", "On", .good)
        case .reconnecting:
            row("live", "Live updates", "Trying again by itself", "Interrupted", .trouble)
        case .checkingRegularly:
            row("live", "Live updates", "The app checks regularly instead", "Checking", .quiet)
        default:
            row("live", "Live updates", isLive ? "The board is checked when you open or pull a page" : "They wait for the board", "Off", .quiet)
        }

        row(
            "notifications", "Notifications", facts.notifications.words, facts.notifications.tag,
            facts.notifications.isOn ? .good : .quiet)
        row("model", "The agents’ AI model", "The board doesn’t report it", "Can’t tell", .quiet)

        return ConnectionPageModel(title: title, words: words, isGood: isLive && !facts.isOtherComputer, rows: rows)
    }

    private static func checkedWords(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        now.timeIntervalSince(date) < 90
            ? "Checked just now."
            : "Checked at \(ConnectionWatch.time(date, now: now, timeZone: timeZone))."
    }

    private static func relative(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        HumanTimeFormatter.label(
            ISO8601DateFormatter().string(from: date), relativeTo: now, timeZone: timeZone)
    }
}
