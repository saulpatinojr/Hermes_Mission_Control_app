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

    private var summary: OutputProvenanceSummary {
        OutputProvenanceSummary.derive(
            output: output,
            task: task,
            provenance: provenance,
            content: content)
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

    var body: some View {
        NavigationStack {
            List {
                if state.source == .demo {
                    Section {
                        Label("Demo data — not your real board.", systemImage: "sparkles")
                    }
                }

                Section("What the board last reported") {
                    ForEach(Array(summary.badges.enumerated()), id: \.offset) { entry in
                        Label(entry.element, systemImage: "checkmark.circle")
                            .font(.subheadline)
                    }
                    if let fetchedAt = state.outputsFeed.fetchedAt,
                       HumanTimeFormatter.date(from: fetchedAt) != nil {
                        LabeledContent(
                            "Output list checked",
                            value: HumanTimeFormatter.label(fetchedAt))
                    }
                    if let task {
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            Label("Open \(task.title)", systemImage: "arrow.turn.down.right")
                        }
                    }
                }

                if state.source != .demo {
                    provenanceSection
                } else {
                    Section("Detailed origin") {
                        Text("Detailed origin isn't available for Demo data.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Preview") {
                    Text(summary.availability.message)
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
                    if let content {
                        previewContent(content)
                    }
                    if state.outputContentError(taskID: output.taskId, outputID: output.id) != nil {
                        Text("We couldn't load the preview.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Text("Files can change on the machine without the board knowing — this is what the bridge last reported.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .navigationTitle("Where this came from")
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
    private var provenanceSection: some View {
        Section("Detailed origin") {
            switch loadState {
            case .notRequested, .loading:
                if loadState == .loading {
                    ProgressView("Checking the bridge's record…")
                } else {
                    Text("Detailed origin hasn't been loaded.")
                        .foregroundStyle(.secondary)
                }
            case .loaded:
                if let provenance {
                    provenanceDetails(provenance)
                }
            case .notAvailable:
                Text("Detailed origin isn't available from the bridge. These are the output details the board last reported.")
                    .foregroundStyle(.secondary)
            case .unauthorized:
                Text("The bridge didn't allow detailed origin for this output.")
                    .foregroundStyle(.secondary)
            case .failed:
                VStack(alignment: .leading, spacing: 7) {
                    Text("We couldn't load detailed origin.")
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

    @ViewBuilder
    private func provenanceDetails(_ provenance: HermesOutputProvenance) -> some View {
        if let explanation = summary.confidenceExplanation {
            Label(explanation, systemImage: "info.circle")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } else if summary.unknownConfidence != nil {
            Text("The bridge returned a confidence detail we don't recognize.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let origin = summary.origin {
            LabeledContent("Reported origin", value: origin)
        }
        if let lastRecordedBy = summary.lastRecordedBy {
            Text("Last recorded by \(lastRecordedBy)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let size = summary.sizeLabel {
            LabeledContent("Recorded size", value: size)
        }
        if let fileMtime = summary.fileMtimeLabel {
            LabeledContent("File time reported", value: fileMtime)
        }
        if let checksum = summary.checksumPrefix {
            LabeledContent("Recorded fingerprint", value: checksum)
                .font(.system(.caption, design: .monospaced))
        }
        if let basis = summary.basis {
            Text("Basis: \(basis)")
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
        personSection("Listed contributors", people: provenance.contributors)
        personSection("Recorded references", people: provenance.references)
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
        if person.runID != nil { parts.append("run recorded") }
        if let recordedAt = person.recordedAt,
           HumanTimeFormatter.date(from: recordedAt) != nil {
            parts.append("recorded \(HumanTimeFormatter.label(recordedAt))")
        }
        if let outcome = person.outcome {
            parts.append("outcome: \(OutputProvenanceText.humanize(outcome))")
        }
        return parts.isEmpty ? "Additional bridge reference." : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func previewContent(_ content: HermesOutputContent) -> some View {
        if content.missing {
            Text("The bridge says this file is gone.")
                .foregroundStyle(.secondary)
        } else if content.metadataOnly {
            Text("The bridge returned metadata only; it did not include preview text.")
                .foregroundStyle(.secondary)
        } else if let text = content.preview ?? content.content {
            Text(text.isEmpty ? "The preview is empty." : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if content.previewTruncated || content.truncated {
                Text("Showing part of it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("The bridge didn't return preview text.")
                .foregroundStyle(.secondary)
        }
    }
}
