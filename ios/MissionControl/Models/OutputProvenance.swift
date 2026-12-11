import Foundation

enum OutputConfidence: String, Equatable {
    case verified
    case partial
    case external

    var explanation: String {
        switch self {
        case .verified: "This text is saved with the task details."
        case .partial: "This saved file can change after it is recorded."
        case .external: "This item is outside the files the agent connection can read."
        }
    }
}

struct OutputProvenancePerson: Equatable, Identifiable {
    var profile: String?
    var taskID: String?
    var runID: String?
    var recordedAt: String?
    var outcome: String?
    var id: String {
        [profile, taskID, runID, recordedAt, outcome]
            .compactMap { $0 }
            .joined(separator: "|")
    }
}

struct HermesOutputProvenance: Equatable {
    var outputID: String?
    var taskID: String?
    var kind: String?
    var title: String?
    var confidence: OutputConfidence?
    var unknownConfidence: String?
    var available: Bool?
    var size: Int?
    var fileMtime: String?
    var sha256: String?
    var origin: String?
    var lastRecordedBy: String?
    var contributors: [OutputProvenancePerson]
    var references: [OutputProvenancePerson]
    var basis: String?
    var note: String?

    static func decode(_ data: Data) throws -> HermesOutputProvenance {
        guard let raw = try? JSONSerialization.jsonObject(with: data) else {
            throw OutputProvenanceDecodeError.invalidResponse
        }
        return try map(raw)
    }

    static func map(_ payload: Any) throws -> HermesOutputProvenance {
        guard let root = NativeReadJSON.object(payload),
              NativeReadJSON.bool(root["ok"]) == true else {
            throw OutputProvenanceDecodeError.invalidResponse
        }
        let rawConfidence = NativeReadJSON.string(root["confidence"])
        return HermesOutputProvenance(
            outputID: NativeReadJSON.string(root["output_id"]),
            taskID: NativeReadJSON.string(root["task_id"]),
            kind: NativeReadJSON.string(root["kind"]),
            title: NativeReadJSON.string(root["title"]),
            confidence: rawConfidence.flatMap(OutputConfidence.init(rawValue:)),
            unknownConfidence: rawConfidence.flatMap {
                OutputConfidence(rawValue: $0) == nil ? $0 : nil
            },
            available: NativeReadJSON.bool(root["available"]),
            size: NativeReadJSON.count(root["size"]),
            fileMtime: NativeReadJSON.timestamp(root["file_mtime"]),
            sha256: NativeReadJSON.string(root["sha256"]),
            origin: NativeReadJSON.string(root["origin"]),
            lastRecordedBy: NativeReadJSON.string(root["last_recorded_by"]),
            contributors: people(root["contributors"]),
            references: people(root["references"]),
            basis: basisText(root["basis"]),
            note: NativeReadJSON.string(root["note"]))
    }

    private static func people(_ value: Any?) -> [OutputProvenancePerson] {
        guard let values = NativeReadJSON.array(value) else { return [] }
        return values.compactMap { raw in
            if let profile = NativeReadJSON.string(raw) {
                return OutputProvenancePerson(
                    profile: profile,
                    taskID: nil,
                    runID: nil,
                    recordedAt: nil,
                    outcome: nil)
            }
            guard let record = NativeReadJSON.object(raw) else { return nil }
            return OutputProvenancePerson(
                profile: NativeReadJSON.string(record["profile"]),
                taskID: NativeReadJSON.string(record["task_id"]),
                runID: NativeReadJSON.text(record["run_id"]),
                recordedAt: NativeReadJSON.timestamp(record["recorded_at"]),
                outcome: NativeReadJSON.string(record["outcome"]))
        }
    }

    private static func basisText(_ value: Any?) -> String? {
        if let string = NativeReadJSON.string(value) {
            return OutputProvenanceText.humanize(string)
        }
        guard let record = NativeReadJSON.object(value) else { return nil }
        let details = record.keys.sorted().compactMap { key -> String? in
            guard !key.localizedCaseInsensitiveContains("path"),
                  let text = NativeReadJSON.text(record[key]) else { return nil }
            return "\(OutputProvenanceText.humanize(key)): \(OutputProvenanceText.humanize(text))"
        }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }
}

enum OutputProvenanceDecodeError: Error {
    case invalidResponse
}

enum OutputPreviewAvailability: Equatable {
    case unavailable
    case notLoaded
    case missing
    case partial
    case loaded

    var message: String {
        switch self {
        case .unavailable: "This document isn’t available from the current connection."
        case .notLoaded: "The preview hasn’t been loaded yet."
        case .missing: "The latest report says this document is no longer available."
        case .partial: "Only part of the document is available."
        case .loaded: "Preview loaded."
        }
    }
}

enum OutputProvenanceLoadState: Equatable {
    case notRequested
    case loading
    case loaded
    case notAvailable
    case unauthorized
    case failed
}

struct OutputProvenanceSummary: Equatable {
    var badges: [String]
    var confidenceExplanation: String?
    var unknownConfidence: String?
    var origin: String?
    var lastRecordedBy: String?
    var contributors: [OutputProvenancePerson]
    var references: [OutputProvenancePerson]
    var basis: String?
    var note: String?
    var sizeLabel: String?
    var fileMtimeLabel: String?
    var checksumPrefix: String?
    var availability: OutputPreviewAvailability

    static func derive(
        output: HermesOutput,
        task: HermesRequest?,
        provenance: HermesOutputProvenance?,
        content: HermesOutputContent?,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> OutputProvenanceSummary {
        var badges: [String] = []
        let producer = output.producingAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !producer.isEmpty && producer.caseInsensitiveCompare("unknown") != .orderedSame {
            badges.append("From \(NativeHumanCopy.assigneeDisplayName(producer))")
        }
        if let task {
            badges.append("For \(task.title)")
        } else {
            badges.append("This task isn’t on the current board")
        }
        if nonEmpty(output.runId) != nil {
            badges.append("Work session recorded")
        }
        if HumanTimeFormatter.date(from: output.createdAt) != nil {
            let createdLabel: String = HumanTimeFormatter.label(
                output.createdAt,
                relativeTo: now,
                timeZone: timeZone)
            badges.append("Created \(createdLabel)")
        }
        badges.append(output.kind.humanLabel)
        if let size = output.size ?? provenance?.size {
            badges.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        badges.append(output.status == .draft ? "Draft" : "Ready")

        let availability: OutputPreviewAvailability
        if content?.missing == true {
            availability = .missing
        } else if !output.available || provenance?.available == false {
            availability = .unavailable
        } else if content?.previewTruncated == true || content?.truncated == true {
            availability = .partial
        } else if content != nil {
            availability = .loaded
        } else {
            availability = .notLoaded
        }

        let checksum = nonEmpty(provenance?.sha256)
        return OutputProvenanceSummary(
            badges: badges,
            confidenceExplanation: provenance?.confidence?.explanation,
            unknownConfidence: provenance?.unknownConfidence.map(OutputProvenanceText.humanize),
            origin: provenance?.origin.map(OutputProvenanceText.humanize),
            lastRecordedBy: provenance?.lastRecordedBy.map {
                "\(NativeHumanCopy.assigneeDisplayName($0)) (listed in the connection record; not necessarily the file’s writer)"
            },
            contributors: provenance?.contributors ?? [],
            references: provenance?.references ?? [],
            basis: provenance?.basis,
            note: provenance?.note,
            sizeLabel: (output.size ?? provenance?.size).map {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            },
            fileMtimeLabel: provenance?.fileMtime.flatMap { rawValue in
                guard HumanTimeFormatter.date(from: rawValue) != nil else { return nil }
                return HumanTimeFormatter.label(rawValue, relativeTo: now, timeZone: timeZone)
            },
            checksumPrefix: checksum.map { String($0.prefix(12)) },
            availability: availability)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

enum OutputProvenanceText {
    static func humanize(_ rawValue: String) -> String {
        let words = rawValue
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return words.localizedCapitalized
    }
}

struct OfficeDocumentStack: Equatable {
    var outputs: [HermesOutput]
    var remainingCount: Int
}

struct OfficeDocumentPlacement: Equatable {
    static let defaultLimitPerDesk = 3

    var byOccupantID: [String: OfficeDocumentStack]
    var inTray: [HermesOutput]

    static func derive(
        outputs: [HermesOutput],
        cards: [AgentRosterCard],
        outputsLoaded: Bool,
        outputsAllowed: Bool,
        isDemo: Bool,
        limitPerDesk: Int = OfficeDocumentPlacement.defaultLimitPerDesk
    ) -> OfficeDocumentPlacement {
        guard outputsLoaded, outputsAllowed, !isDemo else {
            return OfficeDocumentPlacement(byOccupantID: [:], inTray: [])
        }

        var cardsByProducer: [String: AgentRosterCard] = [:]
        for card in cards {
            let name = card.callsign ?? card.displayName
            let key = AgentRoster.canonicalAssignee(name).lowercased()
            if cardsByProducer[key] == nil {
                cardsByProducer[key] = card
            }
        }

        var seenOutputKeys = Set<String>()
        let uniqueOutputs = outputs.filter {
            seenOutputKeys.insert("\($0.taskId.utf8.count):\($0.taskId)\($0.id)").inserted
        }
        let datedOutputs: [(output: HermesOutput, date: Date?)] = uniqueOutputs.map { output in
            (output: output, date: HumanTimeFormatter.date(from: output.createdAt))
        }
        let sortedOutputs = datedOutputs.sorted { left, right in
            if let leftDate = left.date, let rightDate = right.date, leftDate != rightDate {
                return leftDate > rightDate
            }
            if left.date != nil && right.date == nil { return true }
            if left.date == nil && right.date != nil { return false }
            return left.output.id.localizedCaseInsensitiveCompare(right.output.id) == .orderedAscending
        }.map(\.output)
        var grouped: [String: [HermesOutput]] = [:]
        var inTray: [HermesOutput] = []
        for output in sortedOutputs {
            let producer = AgentRoster.canonicalAssignee(output.producingAgent).lowercased()
            if let card = cardsByProducer[producer] {
                grouped[card.id, default: []].append(output)
            } else {
                inTray.append(output)
            }
        }

        let limit = max(0, limitPerDesk)
        var stacks: [String: OfficeDocumentStack] = [:]
        for (occupantID, values) in grouped {
            stacks[occupantID] = OfficeDocumentStack(
                outputs: Array(values.prefix(limit)),
                remainingCount: max(0, values.count - limit))
        }
        return OfficeDocumentPlacement(byOccupantID: stacks, inTray: inTray)
    }

}

private extension HermesOutputKind {
    var humanLabel: String {
        switch self {
        case .file: "File"
        case .text: "Text"
        case .log: "Log"
        case .attachment: "Attachment"
        }
    }
}
