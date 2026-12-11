import Foundation

struct OutputPlainTerms: Equatable {
    var titleHeading: String?
    var firstParagraph: String?
    var whatThisIs: String?
    var whatIDid: String?
    var whatItMeans: String?
    var needsYou: String?

    var hasPlainSummary: Bool {
        whatThisIs != nil || whatIDid != nil || whatItMeans != nil || needsYou != nil
    }

    private enum Field: Hashable {
        case whatThisIs
        case whatIDid
        case whatItMeans
        case needsYou

        init?(label: String) {
            switch label
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "?:"))
                .lowercased() {
            case "what this is": self = .whatThisIs
            case "what i did", "what the agent did": self = .whatIDid
            case "what it means": self = .whatItMeans
            case "needs you", "needs you?": self = .needsYou
            default: return nil
            }
        }
    }

    static func parse(_ source: String?) -> OutputPlainTerms? {
        guard let source,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let lines = String(source.prefix(65_536)).components(separatedBy: .newlines)
        let firstContentLine = lines.firstIndex {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var frontMatterEnd: Int?
        if let firstContentLine,
           lines[firstContentLine].trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
            frontMatterEnd = lines.indices.dropFirst(firstContentLine + 1).first {
                lines[$0].trimmingCharacters(in: .whitespacesAndNewlines) == "---"
            }
        }

        var titleHeading: String?
        var firstParagraph: String?
        var inPlainTerms = false
        var currentField: Field?
        var currentFieldLines: [String] = []
        var values: [Field: String] = [:]
        var inCodeFence = false

        func saveCurrentField() {
            guard let currentField else { return }
            let value = cleanText(currentFieldLines.joined(separator: " "))
            if !value.isEmpty {
                values[currentField] = value
            }
            currentFieldLines = []
        }

        for index in lines.indices {
            if let frontMatterEnd, index <= frontMatterEnd { continue }
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence { continue }

            let heading = heading(at: index, lines: lines)
            let isBoldLabel = trimmed.hasPrefix("**") || trimmed.hasPrefix("__")
            let headingText = heading?.text ?? (isBoldLabel ? boldLabel(trimmed) : nil)
            if let headingText, isPlainTermsHeader(headingText) {
                saveCurrentField()
                currentField = nil
                inPlainTerms = true
                continue
            }

            if inPlainTerms {
                if let headingText, let field = Field(label: headingText) {
                    saveCurrentField()
                    currentField = field
                    continue
                }
                if let heading {
                    saveCurrentField()
                    currentField = nil
                    inPlainTerms = false
                    if titleHeading == nil,
                       !isFieldLabel(heading.text),
                       !isGenericHeading(heading.text) {
                        titleHeading = cleanText(heading.text)
                    }
                } else if let (field, value) = inlineField(trimmed) {
                    saveCurrentField()
                    currentField = field
                    if !value.isEmpty { currentFieldLines = [value] }
                    continue
                } else if currentField != nil {
                    if trimmed.isEmpty {
                        saveCurrentField()
                        currentField = nil
                    } else {
                        currentFieldLines.append(trimmed)
                    }
                    continue
                }
            }

            if let headingText,
               !isPlainTermsHeader(headingText),
               !isFieldLabel(headingText),
               !isGenericHeading(headingText),
               titleHeading == nil {
                titleHeading = cleanText(headingText)
            }

            guard firstParagraph == nil,
                  !trimmed.isEmpty,
                  heading == nil,
                  !isPlainTermsHeader(headingText ?? ""),
                  inlineField(trimmed) == nil,
                  !trimmed.hasPrefix("{"),
                  !trimmed.hasPrefix("["),
                  !trimmed.hasPrefix("!["),
                  trimmed != "---" else {
                continue
            }
            firstParagraph = cleanText(trimmed)
        }
        saveCurrentField()

        return OutputPlainTerms(
            titleHeading: nonEmpty(titleHeading),
            firstParagraph: nonEmpty(firstParagraph),
            whatThisIs: values[.whatThisIs],
            whatIDid: values[.whatIDid],
            whatItMeans: values[.whatItMeans],
            needsYou: values[.needsYou])
    }

    private static func heading(at index: Int, lines: [String]) -> (level: Int, text: String)? {
        let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
        let level = trimmed.prefix(while: { $0 == "#" }).count
        if (1...6).contains(level) {
            let remainder = trimmed.dropFirst(level)
            guard remainder.first?.isWhitespace == true else { return nil }
            return (level, String(remainder).trimmingCharacters(in: .whitespacesAndNewlines))
        }

        guard index + 1 < lines.count else { return nil }
        let underline = lines[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, underline.count >= 2,
           underline.allSatisfy({ $0 == "=" }) {
            return (1, trimmed)
        }
        if !trimmed.isEmpty, underline.count >= 2,
           underline.allSatisfy({ $0 == "-" }) {
            return (2, trimmed)
        }
        return nil
    }

    private static func inlineField(_ line: String) -> (Field, String)? {
        let cleaned = line
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^[-*>]\s*"#, with: "", options: .regularExpression)
        guard let colon = cleaned.firstIndex(of: ":"),
              let field = Field(label: String(cleaned[..<colon])) else {
            return nil
        }
        let value = String(cleaned[cleaned.index(after: colon)...])
        return (field, cleanText(value))
    }

    private static func boldLabel(_ line: String) -> String? {
        let cleaned = line
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func isPlainTermsHeader(_ value: String) -> Bool {
        value
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            .caseInsensitiveCompare("In plain terms") == .orderedSame
    }

    private static func isFieldLabel(_ value: String) -> Bool {
        Field(label: value) != nil
    }

    private static func isGenericHeading(_ value: String) -> Bool {
        ["full document", "details", "in plain terms"]
            .contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func cleanText(_ value: String) -> String {
        value
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"^[-*>]\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

enum OutputDocumentTextState {
    case notLoaded
    case available
    case unavailable
}

struct OutputDocumentSummary: Equatable {
    var title: String
    var whatThisIs: String
    var whatAgentDid: String
    var whatItMeans: String
    var needsYou: String
    var documentNeedsYouNote: String?

    static func derive(
        output: HermesOutput,
        task: HermesRequest?,
        terms: OutputPlainTerms?,
        textState: OutputDocumentTextState
    ) -> OutputDocumentSummary {
        let title = OutputHumanTitle.derive(output: output, task: task, terms: terms)
        let rawProducer = output.producingAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        let producer = rawProducer.isEmpty ? "" : NativeHumanCopy.assigneeDisplayName(rawProducer)
        let kind = kindLabel(output.kind)
        let metadataDescription: String
        let taskTitle = task?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !taskTitle.isEmpty, !producer.isEmpty {
            metadataDescription = "\(kind) listed for “\(taskTitle)” by \(producer)."
        } else if !taskTitle.isEmpty {
            metadataDescription = "\(kind) listed for “\(taskTitle)”."
        } else if !producer.isEmpty {
            metadataDescription = "\(kind) listed by \(producer)."
        } else {
            metadataDescription = "\(kind) listed on the work board."
        }

        let whatThisIs = terms?.whatThisIs
            ?? terms?.firstParagraph.map { "The document begins: \($0)" }
            ?? metadataDescription
        let whatAgentDid = terms?.whatIDid
            ?? missingSummaryText(
                textState: textState,
                hasPlainSummary: terms?.hasPlainSummary == true,
                missingField: "The plain summary doesn’t say what the agent did.",
                noSummary: "The agent didn’t leave a plain summary for this one.",
                notLoaded: "The document text hasn’t been loaded, so it can’t be checked for a plain summary yet.")
        let whatItMeans = terms?.whatItMeans
            ?? missingSummaryText(
                textState: textState,
                hasPlainSummary: terms?.hasPlainSummary == true,
                missingField: "The plain summary doesn’t say what it means.",
                noSummary: "The agent didn’t leave a plain explanation of what it means.",
                notLoaded: "The document text hasn’t been loaded, so it can’t be checked for a plain explanation yet.")

        let needsYou: String
        if let task {
            switch task.status {
            case .blocked:
                needsYou = "The current board marks this task as stuck."
            case .review:
                needsYou = "The current board says this task is waiting for review."
            case .triage:
                needsYou = "The current board says this task needs sorting."
            case .todo:
                needsYou = "Not started; the current board doesn’t mark it as stuck or waiting for review."
            case .ready:
                needsYou = "Ready to start; the current board doesn’t mark it as stuck or waiting for review."
            case .running:
                needsYou = "Being worked on; the current board doesn’t mark it as stuck or waiting for review."
            case .done:
                needsYou = "The current board marks this task as done."
            case .archived:
                needsYou = "The current board marks this task as put away."
            }
        } else {
            needsYou = "Unknown — this task isn’t on the current board."
        }

        return OutputDocumentSummary(
            title: title,
            whatThisIs: whatThisIs,
            whatAgentDid: whatAgentDid,
            whatItMeans: whatItMeans,
            needsYou: needsYou,
            documentNeedsYouNote: terms?.needsYou)
    }

    private static func kindLabel(_ kind: HermesOutputKind) -> String {
        switch kind {
        case .file: "A file"
        case .text: "A text document"
        case .log: "A work log"
        case .attachment: "An attachment"
        }
    }

    private static func missingSummaryText(
        textState: OutputDocumentTextState,
        hasPlainSummary: Bool,
        missingField: String,
        noSummary: String,
        notLoaded: String
    ) -> String {
        switch textState {
        case .available:
            return hasPlainSummary ? missingField : noSummary
        case .notLoaded:
            return notLoaded
        case .unavailable:
            return "The document text isn’t available to check for a plain summary."
        }
    }
}

enum OutputHumanTitle {
    static func key(taskID: String, outputID: String) -> String {
        "\(taskID.utf8.count):\(taskID)\(outputID)"
    }

    static func derive(
        output: HermesOutput,
        task: HermesRequest?,
        terms: OutputPlainTerms?
    ) -> String {
        if let heading = terms?.titleHeading, !heading.isEmpty {
            return heading
        }
        if let task {
            let taskTitle = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawProducer = output.producingAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            let producer = rawProducer.isEmpty ? "" : NativeHumanCopy.assigneeDisplayName(rawProducer)
            if !taskTitle.isEmpty {
                return producer.isEmpty ? taskTitle : "\(taskTitle) · \(producer)"
            }
        }
        return cleanedFilename(output.title)
    }

    static func cleanedFilename(_ value: String) -> String {
        let slashNormalized = value.replacingOccurrences(of: "\\", with: "/")
        let basename = slashNormalized.split(separator: "/").last.map { String($0) } ?? value
        let withoutExtension = (basename as NSString).deletingPathExtension
        let words = withoutExtension
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? "Untitled document" : words.localizedCapitalized
    }
}
