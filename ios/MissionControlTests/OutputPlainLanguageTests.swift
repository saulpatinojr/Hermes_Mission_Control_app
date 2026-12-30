import XCTest
@testable import MissionControl

final class OutputPlainLanguageTests: XCTestCase {
    func testDocumentTitleUsesContentHeadingThenTaskAndAgentThenCleanedName() {
        let output = makeOutput(title: "reports/weekly_notes.md")
        let terms = OutputPlainTerms.parse("# Weekly check-in\n\nA short note.")

        XCTAssertEqual(
            OutputHumanTitle.derive(output: output, task: makeTask(), terms: terms),
            "Weekly check-in")
        XCTAssertEqual(
            OutputHumanTitle.derive(output: output, task: makeTask(), terms: nil),
            "Prepare weekly update · Thor")
        XCTAssertEqual(
            OutputHumanTitle.derive(output: output, task: nil, terms: nil),
            "Weekly Notes")
    }

    func testFirstMeaningfulParagraphIsAvailableWhenThereIsNoHeading() {
        let terms = OutputPlainTerms.parse(
            "The agent compared the two plans and listed their differences.")

        XCTAssertNil(terms?.titleHeading)
        XCTAssertEqual(
            terms?.firstParagraph,
            "The agent compared the two plans and listed their differences.")
        XCTAssertFalse(terms?.hasPlainSummary ?? true)

        let summary = OutputDocumentSummary.derive(
            output: makeOutput(),
            task: makeTask(),
            terms: terms,
            textState: .available)
        XCTAssertEqual(
            summary.whatThisIs,
            "The document begins: The agent compared the two plans and listed their differences.")
    }

    func testPlainSummaryReadsAllFourFieldsAndKeepsDocumentNeedSeparate() {
        let terms = OutputPlainTerms.parse("""
        # Weekly check-in

        ## In plain terms
        ### What this is
        A comparison of the two options.
        ### What I did
        The agent listed the main differences.
        ### What it means
        The second option needs less setup.
        ### Needs you?
        Choose which option to use.

        ## Full document
        Original content stays here.
        """)

        XCTAssertEqual(terms?.titleHeading, "Weekly check-in")
        XCTAssertTrue(terms?.hasPlainSummary == true)

        let summary = OutputDocumentSummary.derive(
            output: makeOutput(title: "weekly_checkin.md"),
            task: makeTask(),
            terms: terms,
            textState: .available)
        XCTAssertEqual(summary.title, "Weekly check-in")
        XCTAssertEqual(summary.whatThisIs, "A comparison of the two options.")
        XCTAssertEqual(summary.whatAgentDid, "The agent listed the main differences.")
        XCTAssertEqual(summary.whatItMeans, "The second option needs less setup.")
        XCTAssertEqual(
            summary.needsYou,
            "Being worked on; the current board doesn’t mark it as stuck or waiting for review.")
        XCTAssertEqual(summary.documentNeedsYouNote, "Choose which option to use.")
    }

    func testPartialSummaryDoesNotInventMissingFields() {
        let terms = OutputPlainTerms.parse("""
        # Plan
        **In plain terms**
        **What this is:** A comparison of two choices.
        **What I did:** Listed their differences.
        """)

        XCTAssertEqual(terms?.whatThisIs, "A comparison of two choices.")
        XCTAssertEqual(terms?.whatIDid, "Listed their differences.")
        XCTAssertNil(terms?.whatItMeans)
        XCTAssertNil(terms?.needsYou)

        let summary = OutputDocumentSummary.derive(
            output: makeOutput(),
            task: makeTask(),
            terms: terms,
            textState: .available)
        XCTAssertEqual(summary.whatAgentDid, "Listed their differences.")
        XCTAssertEqual(summary.whatItMeans, "The plain summary doesn’t say what it means.")
        XCTAssertNil(summary.documentNeedsYouNote)
    }

    func testMissingSummaryAndUnavailableContentAreReportedHonestly() {
        let task = makeTask(status: .ready)
        let output = makeOutput()

        let notLoaded = OutputDocumentSummary.derive(
            output: output,
            task: task,
            terms: nil,
            textState: .notLoaded)
        XCTAssertTrue(notLoaded.whatAgentDid.contains("hasn’t been loaded"))
        XCTAssertTrue(notLoaded.whatItMeans.contains("hasn’t been loaded"))
        XCTAssertTrue(notLoaded.needsYou.contains("Ready to start"))

        let loadedWithoutSummary = OutputDocumentSummary.derive(
            output: output,
            task: task,
            terms: nil,
            textState: .available)
        XCTAssertTrue(loadedWithoutSummary.whatAgentDid.contains("didn’t leave a plain summary"))
        XCTAssertTrue(loadedWithoutSummary.whatItMeans.contains("didn’t leave a plain explanation"))
        XCTAssertTrue(loadedWithoutSummary.whatThisIs.contains("A text document"))

        let withoutTask = OutputDocumentSummary.derive(
            output: output,
            task: nil,
            terms: nil,
            textState: .available)
        XCTAssertEqual(withoutTask.needsYou, "Unknown — this task isn’t on the current board.")
    }

    func testUnavailableDocumentTextIsNotPresentedAsAnEmptySummary() {
        let summary = OutputDocumentSummary.derive(
            output: makeOutput(),
            task: makeTask(),
            terms: nil,
            textState: .unavailable)

        XCTAssertTrue(summary.whatAgentDid.contains("text isn’t available"))
        XCTAssertTrue(summary.whatItMeans.contains("text isn’t available"))
    }

    func testNeedsYouComesFromCurrentTaskStatus() {
        XCTAssertEqual(
            summary(status: .blocked).needsYou,
            "The current board marks this task as stuck.")
        XCTAssertEqual(
            summary(status: .review).needsYou,
            "The current board says this task is waiting for review.")
        XCTAssertEqual(
            summary(status: .triage).needsYou,
            "The current board says this task needs sorting.")
        XCTAssertEqual(
            summary(status: .todo).needsYou,
            "Not started; the current board doesn’t mark it as stuck or waiting for review.")
        XCTAssertEqual(
            summary(status: .ready).needsYou,
            "Ready to start; the current board doesn’t mark it as stuck or waiting for review.")
        XCTAssertEqual(
            summary(status: .running).needsYou,
            "Being worked on; the current board doesn’t mark it as stuck or waiting for review.")
        XCTAssertEqual(
            summary(status: .done).needsYou,
            "The current board marks this task as done.")
        XCTAssertEqual(
            summary(status: .archived).needsYou,
            "The current board marks this task as put away.")
    }

    func testFirstLevelStatusAndEventLabelsAvoidTechnicalTerms() {
        let labels = HermesRequestStatus.allCases.map(\.label)
            + WorkloadCounter.allCases.map(\.label)
            + NativeWriteAction.allCases.map(\.label)
            + [
                NativeHumanCopy.eventLabel("completed"),
                NativeHumanCopy.eventLabel("blocked"),
                NativeHumanCopy.eventLabel("heartbeat"),
                NativeHumanCopy.eventLabel("protocol_violation"),
                NativeHumanCopy.eventLabel("unknown_kind"),
                NativeHumanCopy.notificationLabel(eventType: "blocked", notificationClass: .approvalRequired),
                NativeHumanCopy.eventStreamTitle(.connecting) ?? "",
                NativeHumanCopy.eventStreamDetail(.connecting) ?? "",
                NativeHumanCopy.eventStreamTitle(.reconnecting) ?? "",
                NativeHumanCopy.eventStreamDetail(.reconnecting) ?? "",
                NativeHumanCopy.eventStreamDetail(.checkingRegularly) ?? "",
                NativeHumanCopy.feedStatusLabel(.live),
                NativeHumanCopy.feedStatusLabel(.cached),
                NativeHumanCopy.feedStatusLabel(.offline),
                IdentityState.verified.label,
                IdentityState.mismatch.label,
                IdentityState.unverified.label,
                ConnectionState.live.label,
                ConnectionState.cached.label,
                ConnectionState.offline.label,
                NativeStatusPresentation.derive(
                    connection: .live,
                    eventStream: .reconnecting).badgeTitle,
            ]
        let bannedTerms = [
            "bridge", "tenant", "snapshot", "spine", "sse", "stream", "cursor",
            "sequence", "dispatch", "archive", "blocked", "queued",
            "triage", "provenance", "heartbeat", "run",
        ]

        for label in labels {
            let words = Set(label.lowercased().split { !$0.isLetter && !$0.isNumber }.map { String($0) })
            for term in bannedTerms {
                XCTAssertFalse(
                    words.contains(term),
                    "First-level label contains technical term ‘\(term)’: \(label)")
            }
        }
    }

    private func summary(status: HermesRequestStatus) -> OutputDocumentSummary {
        OutputDocumentSummary.derive(
            output: makeOutput(),
            task: makeTask(status: status),
            terms: nil,
            textState: .available)
    }

    private func makeOutput(title: String = "weekly_update.md") -> HermesOutput {
        HermesOutput(
            id: "output-1",
            taskId: "task-1",
            runId: nil,
            title: title,
            producingAgent: "storm",
            status: .ready,
            kind: .text,
            contentType: "text/markdown",
            size: nil,
            createdAt: "",
            available: true)
    }

    private func makeTask(status: HermesRequestStatus = .running) -> HermesRequest {
        HermesRequest(
            id: "task-1",
            title: "Prepare weekly update",
            body: "",
            status: status,
            assignee: "storm",
            tenant: "workspace",
            createdAt: "")
    }
}
