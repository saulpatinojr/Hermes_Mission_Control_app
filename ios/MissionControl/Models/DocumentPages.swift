import Foundation

/// What kind of thing a saved document is, in words, and whether this app can
/// show it.
enum DocumentKind: Equatable {
    case text
    case picture
    case pdf
    case sound
    case video
    case other

    static func of(_ output: HermesOutput) -> DocumentKind {
        let type = output.contentType.lowercased().split(separator: ";").first.map { String($0) } ?? ""
        if type.hasPrefix("text/") { return .text }
        if type.hasPrefix("image/") { return .picture }
        if type.hasPrefix("audio/") { return .sound }
        if type.hasPrefix("video/") { return .video }
        if type == "application/pdf" { return .pdf }
        let readable = ["application/json", "application/xml", "application/yaml", "application/x-yaml",
                        "application/toml", "application/javascript", "application/x-sh"]
        if readable.contains(type) { return .text }
        return output.kind == .text || output.kind == .log ? .text : .other
    }

    var label: String {
        switch self {
        case .text: "Text"
        case .picture: "Picture"
        case .pdf: "PDF"
        case .sound: "Sound"
        case .video: "Video"
        case .other: "File"
        }
    }

    var canBeRead: Bool { self == .text }
}

struct DocumentRow: Equatable, Identifiable {
    var output: HermesOutput
    var title: String
    var taskTitle: String?
    var kind: DocumentKind
    var date: Date?

    var id: String { OutputHumanTitle.key(taskID: output.taskId, outputID: output.id) }

    var author: String { AgentRoster.canonicalAssignee(output.producingAgent) }

    init(output: HermesOutput, task: HermesRequest?, terms: OutputPlainTerms?) {
        self.output = output
        let heading = terms?.titleHeading?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title = heading.isEmpty ? OutputHumanTitle.cleanedFilename(output.title) : heading
        taskTitle = task?.title
        kind = DocumentKind.of(output)
        date = HumanTimeFormatter.date(from: output.createdAt)
    }

    func words(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        if !output.available { return "\(kind.label), no longer on your computer" }
        if !kind.canBeRead { return "\(kind.label), opens on your computer only" }
        return "\(kind.label), \(HumanTimeFormatter.label(output.createdAt, relativeTo: now, timeZone: timeZone))"
    }

    func matches(_ query: String) -> Bool {
        PageSearch.matches(query, in: [
            title, output.title, taskTitle ?? "",
            NativeHumanCopy.assigneeDisplayName(output.producingAgent),
        ])
    }
}

struct DocumentDay: Equatable, Identifiable {
    var title: String
    var rows: [DocumentRow]
    var id: String { title }

    /// Newest day first, newest document first; the ones without a date last.
    static func group(
        _ rows: [DocumentRow],
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [DocumentDay] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        let sorted = rows.sorted { left, right in
            switch (left.date, right.date) {
            case (.some(let first), .some(let second)) where first != second: return first > second
            case (.some, .none): return true
            case (.none, .some): return false
            default: return left.id < right.id
            }
        }
        var days: [DocumentDay] = []
        for row in sorted {
            let title: String
            if let date = row.date {
                let back = calendar.dateComponents(
                    [.day],
                    from: calendar.startOfDay(for: date),
                    to: calendar.startOfDay(for: now)).day ?? 0
                switch back {
                case ...0: title = "Today"
                case 1: title = "Yesterday"
                default:
                    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                    formatter.dateFormat = sameYear ? "EEEE, MMM d" : "MMM d, yyyy"
                    title = formatter.string(from: date)
                }
            } else {
                title = "Without a date"
            }
            if days.last?.title == title {
                days[days.count - 1].rows.append(row)
            } else {
                days.append(DocumentDay(title: title, rows: [row]))
            }
        }
        return days
    }
}

/// A document cut into the pieces a page is made of. It understands the plain
/// Markdown agents write and leaves everything else as it is.
enum DocumentBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `mark` is the dot or number in front.
    case item(mark: String, text: String, depth: Int)
    case quote(String)
    /// Kept in fixed-width letters: code, tables and other laid-out text.
    case fixed(String)
    case line

    static func parse(_ source: String) -> [DocumentBlock] {
        var lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        // Settings between two "---" lines at the top are for the computer.
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            lines.removeSubrange(0...end)
        }

        var blocks: [DocumentBlock] = []
        var paragraph: [String] = []
        var fixed: [String]?
        var fence = ""

        func endParagraph() {
            let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fixed, !fence.isEmpty {
                if line.hasPrefix(fence) {
                    blocks.append(.fixed(open.joined(separator: "\n")))
                    fixed = nil
                    fence = ""
                } else {
                    fixed = open + [raw]
                }
                continue
            }
            if let table = fixed {
                if line.hasPrefix("|") {
                    fixed = table + [line]
                    continue
                }
                blocks.append(.fixed(table.joined(separator: "\n")))
                fixed = nil
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                endParagraph()
                fence = String(line.prefix(3))
                fixed = []
            } else if line.hasPrefix("|") {
                endParagraph()
                fixed = [line]
            } else if line.isEmpty {
                endParagraph()
            } else if let heading = heading(line) {
                endParagraph()
                blocks.append(heading)
            } else if isRule(line) {
                endParagraph()
                blocks.append(.line)
            } else if let item = item(raw, line: line) {
                endParagraph()
                blocks.append(item)
            } else if line.hasPrefix(">") {
                endParagraph()
                let text = line.drop { $0 == ">" || $0 == " " }
                if case .quote(let before)? = blocks.last {
                    blocks[blocks.count - 1] = .quote("\(before) \(text)")
                } else {
                    blocks.append(.quote(String(text)))
                }
            } else if raw.hasPrefix("  "), paragraph.isEmpty,
                      case .item(let mark, let text, let depth)? = blocks.last {
                // The next line of the same point.
                blocks[blocks.count - 1] = .item(mark: mark, text: "\(text) \(line)", depth: depth)
            } else {
                paragraph.append(line)
            }
        }
        endParagraph()
        if let fixed, !fixed.isEmpty { blocks.append(.fixed(fixed.joined(separator: "\n"))) }
        return blocks
    }

    private static func heading(_ line: String) -> DocumentBlock? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        return text.isEmpty ? nil : .heading(level: level, text: text)
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        return marks.count >= 3 && ["-", "*", "_"].contains { mark in
            marks.allSatisfy { String($0) == mark }
        }
    }

    private static func item(_ raw: String, line: String) -> DocumentBlock? {
        let depth = min(3, raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2)
        for mark in ["- ", "* ", "+ "] where line.hasPrefix(mark) {
            let text = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if text.lowercased().hasPrefix("[x] ") {
                return .item(mark: "✓", text: String(text.dropFirst(4)), depth: depth)
            }
            if text.hasPrefix("[ ] ") {
                return .item(mark: "○", text: String(text.dropFirst(4)), depth: depth)
            }
            return text.isEmpty ? nil : .item(mark: "•", text: text, depth: depth)
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return .item(
            mark: "\(digits).",
            text: rest.dropFirst(2).trimmingCharacters(in: .whitespaces),
            depth: depth)
    }
}

/// Search over everything the app has loaded.
enum PageSearch {
    static func matches(_ query: String, in texts: [String]) -> Bool {
        let words = query.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return false }
        return words.allSatisfy { word in
            texts.contains {
                $0.range(of: String(word), options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    static func tasks(_ query: String, in requests: [HermesRequest]) -> [HermesRequest] {
        requests.filter { task in
            let profile = AgentRoster.profile(callsign: AgentRoster.canonicalAssignee(task.assignee))
            return matches(query, in: [
                task.title, task.body,
                NativeHumanCopy.assigneeDisplayName(task.assignee),
                task.assignee, profile?.source ?? "",
            ])
        }
    }

    static func agents(_ query: String, in cards: [AgentRosterCard]) -> [AgentRosterCard] {
        cards.filter { card in
            let story = AgentStory.story(callsign: card.callsign)
            return matches(query, in: [
                card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName,
                card.displayName,
                LivingOfficeCopy.roleLabel(card.sourceOrRole),
                card.sourceOrRole,
                story?.purpose ?? "",
            ] + (story?.goodAt ?? []))
        }
    }

    /// "Good at: backup and restore" when that is what matched.
    static func agentWords(_ card: AgentRosterCard, query: String) -> String {
        let job = LivingOfficeCopy.roleLabel(card.sourceOrRole)
        let skill = AgentStory.story(callsign: card.callsign)?.goodAt.first { matches(query, in: [$0]) }
        return skill.map { "\(job). Good at: \($0.lowercased())" } ?? job
    }
}
