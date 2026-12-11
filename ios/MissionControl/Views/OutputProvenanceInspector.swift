import SwiftUI

struct OutputProvenanceInspector: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let output: HermesOutput

    private var task: HermesRequest? {
        state.requests.first { $0.id == output.taskId }
    }

    private var provenance: HermesOutputProvenance? {
        state.outputProvenance(taskID: output.taskId, outputID: output.id)
    }

    private var content: HermesOutputContent? {
        state.outputContent(taskID: output.taskId, outputID: output.id)
    }

    private var loadState: OutputProvenanceLoadState {
        state.outputProvenanceState(taskID: output.taskId, outputID: output.id)
    }

    private var canLoadPreview: Bool {
        state.source != .demo
            && state.connection == .live
            && state.capabilities.outputs.preview
            && output.available
            && content?.missing != true
    }

    private func outputTextState(for currentContent: HermesOutputContent?) -> OutputDocumentTextState {
        guard let currentContent else { return .notLoaded }
        let hasText = currentContent.preview != nil || currentContent.content != nil
        if currentContent.missing || currentContent.metadataOnly || !hasText {
            return .unavailable
        }
        return .available
    }

    var body: some View {
        let currentTask = task
        let currentProvenance = provenance
        let currentContent = content
        let documentTextState = outputTextState(for: currentContent)
        let provenanceSummary = OutputProvenanceSummary.derive(
            output: output,
            task: currentTask,
            provenance: currentProvenance,
            content: currentContent)
        let documentSummary = OutputDocumentSummary.derive(
            output: output,
            task: currentTask,
            terms: state.outputTextSummary(taskID: output.taskId, outputID: output.id),
            textState: documentTextState)
        NavigationStack {
            List {
                if state.source == .demo {
                    Section {
                        Label("Demo data — not your real board.", systemImage: "sparkles")
                    }
                }

                Section {
                    OutputPlainSummaryCard(summary: documentSummary)
                }

                Section("Where this came from") {
                    ForEach(Array(provenanceSummary.badges.enumerated()), id: \.offset) { entry in
                        Label(entry.element, systemImage: "checkmark.circle")
                            .font(.subheadline)
                    }
                    if let fetchedAt = state.outputsFeed.fetchedAt,
                       HumanTimeFormatter.date(from: fetchedAt) != nil {
                        LabeledContent(
                            "Documents last checked",
                            value: HumanTimeFormatter.label(fetchedAt))
                    }
                    if let currentTask {
                        NavigationLink {
                            RequestDetailView(task: currentTask)
                        } label: {
                            Label("Open \(currentTask.title)", systemImage: "arrow.turn.down.right")
                        }
                    }
                }

                if state.source != .demo {
                    provenanceSection(summary: provenanceSummary, provenance: currentProvenance)
                } else {
                    Section("Details") {
                        Text("These details aren’t available in Demo.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Full document") {
                    Text(provenanceSummary.availability.message)
                        .font(.subheadline)
                    if canLoadPreview {
                        Button {
                            Task {
                                await state.loadOutputContent(taskID: output.taskId, outputID: output.id)
                            }
                        } label: {
                            Label("Load preview", systemImage: "eye")
                        }
                    }
                    if let currentContent {
                        previewContent(currentContent)
                    }
                    if state.outputContentError(taskID: output.taskId, outputID: output.id) != nil {
                        Text("Couldn't load the preview.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Text("Documents can change after they are saved. This shows the latest details the agent connection reported.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .navigationTitle(documentSummary.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            guard state.source != .demo else { return }
            await state.loadOutputProvenance(taskID: output.taskId, outputID: output.id)
        }
    }

    @ViewBuilder
    private func provenanceSection(
        summary: OutputProvenanceSummary,
        provenance: HermesOutputProvenance?
    ) -> some View {
        Section {
            DisclosureGroup("Details") {
                switch loadState {
                case .notRequested, .loading:
                    if loadState == .loading {
                        ProgressView("Checking saved details…")
                    } else {
                        Text("Saved details haven’t been loaded.")
                            .foregroundStyle(.secondary)
                    }
                case .loaded:
                    if let provenance {
                        provenanceDetails(provenance, summary: summary)
                    }
                case .notAvailable:
                    Text("Extra details aren’t available. This is what the board last reported.")
                        .foregroundStyle(.secondary)
                case .unauthorized:
                    Text("The connection didn’t allow extra details for this document.")
                        .foregroundStyle(.secondary)
                case .failed:
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Couldn't load the extra details.")
                            .foregroundStyle(.secondary)
                        Button("Try again") {
                            Task {
                                await state.loadOutputProvenance(taskID: output.taskId, outputID: output.id)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func provenanceDetails(
        _ provenance: HermesOutputProvenance,
        summary: OutputProvenanceSummary
    ) -> some View {
        if let explanation = summary.confidenceExplanation {
            Label(explanation, systemImage: "info.circle")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } else if summary.unknownConfidence != nil {
            Text("The connection returned a detail we don’t recognize.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let origin = summary.origin {
            LabeledContent("Where it came from", value: origin)
        }
        if let lastRecordedBy = summary.lastRecordedBy {
            Text("Last reported by \(lastRecordedBy)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let size = summary.sizeLabel {
            LabeledContent("Reported size", value: size)
        }
        if let fileMtime = summary.fileMtimeLabel {
            LabeledContent("File time", value: fileMtime)
        }
        if let checksum = summary.checksumPrefix {
            LabeledContent("Short file fingerprint", value: checksum)
                .font(.system(.caption, design: .monospaced))
        }
        if let basis = summary.basis {
            Text("How this was checked: \(basis)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let note = summary.note {
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        personSection("People listed", people: provenance.contributors)
        personSection("Related records", people: provenance.references)
    }

    @ViewBuilder
    private func personSection(_ title: String, people: [OutputProvenancePerson]) -> some View {
        if !people.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.caption.bold())
                ForEach(Array(people.enumerated()), id: \.offset) { entry in
                    Text(personDescription(entry.element))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func personDescription(_ person: OutputProvenancePerson) -> String {
        var parts: [String] = []
        if let profile = person.profile {
            parts.append(NativeHumanCopy.assigneeDisplayName(profile))
        }
        if let taskID = person.taskID {
            if let task = state.requests.first(where: { $0.id == taskID }) {
                parts.append("for \(task.title)")
            } else {
                parts.append("Task isn't on the current board")
            }
        }
        if person.runID != nil { parts.append("work session recorded") }
        if let recordedAt = person.recordedAt,
           HumanTimeFormatter.date(from: recordedAt) != nil {
            parts.append("recorded \(HumanTimeFormatter.label(recordedAt))")
        }
        if let outcome = person.outcome {
            parts.append("result: \(OutputProvenanceText.humanize(outcome))")
        }
        return parts.isEmpty ? "Additional connection record." : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func previewContent(_ content: HermesOutputContent) -> some View {
        if content.missing {
            Text("The latest report says this document is no longer available.")
                .foregroundStyle(.secondary)
        } else if content.metadataOnly {
            Text("Only document details are available; there’s no preview text.")
                .foregroundStyle(.secondary)
        } else if let text = content.preview ?? content.content {
            Text(text.isEmpty ? "The document is empty." : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if content.previewTruncated || content.truncated {
                Text("Showing part of the document.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("No preview text was included.")
                .foregroundStyle(.secondary)
        }
    }
}
