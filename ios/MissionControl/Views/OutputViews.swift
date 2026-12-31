import SwiftUI

struct OutputsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FeedStatusView(feed: state.outputsFeed)
                    if let error = state.outputsFeed.error {
                        NativeErrorDisclosure(summary: "Couldn't load documents.", details: error)
                    }
                }

                if state.outputsFeed.status == .capabilityOff {
                    Section {
                        Text("Turn on controls to see documents for this connection.")
                            .foregroundStyle(.secondary)
                    }
                } else if state.boardOutputs.isEmpty {
                    Section {
                        if state.isLoadingOutputs {
                            ProgressView("Loading documents…")
                        } else {
                            Text(state.outputsFeed.status == .offline
                                 ? "Couldn't reach your agents to load documents."
                                 : "No documents have been saved for these tasks.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if state.source == .demo || state.capabilities.outputs.list {
                    ForEach(state.boardOutputs) { output in
                        OutputCard(output: output)
                    }
                }

                if state.outputsNextBefore != nil {
                    Section {
                        Button {
                            Task { await state.loadMoreBoardOutputs() }
                        } label: {
                            if state.isLoadingOutputs {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("Load more documents")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(state.isLoadingOutputs)
                    }
                }
            }
            .navigationTitle("Documents")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.loadBoardOutputs(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isLoadingOutputs)
                }
            }
            .task { await state.loadBoardOutputs() }
            .onChange(of: state.source) { _, _ in
                Task { await state.loadBoardOutputs() }
            }
            .onChange(of: state.capabilities.outputs.list) { _, _ in
                Task { await state.loadBoardOutputs() }
            }
            .refreshable { await state.loadBoardOutputs(force: true) }
        }
    }
}

struct OutputCard: View {
    @EnvironmentObject private var state: AppState
    @State private var isShowingProvenance = false
    let output: HermesOutput
    /// Off on the page of the task itself.
    var showsTask = true

    private var parentRequest: HermesRequest? {
        state.requests.first { $0.id == output.taskId }
    }

    private var content: HermesOutputContent? {
        state.outputContent(taskID: output.taskId, outputID: output.id)
    }

    private var error: String? {
        state.outputContentError(taskID: output.taskId, outputID: output.id)
    }

    private var canRequestPreview: Bool {
        if state.source == .demo { return true }
        return state.capabilities.outputs.preview && state.connection == .live
    }

    var body: some View {
        let documentTitle = OutputHumanTitle.derive(
            output: output,
            task: parentRequest,
            terms: state.outputTextSummary(taskID: output.taskId, outputID: output.id))
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(documentTitle)
                    .font(.headline)
                Spacer()
                Text(output.available ? output.status.label : "Not available")
                    .font(.caption.bold())
                    .foregroundStyle(output.available ? Color.secondary : Color.red)
            }
            Text("From \(NativeHumanCopy.assigneeDisplayName(output.producingAgent)) · \(HumanTimeFormatter.label(output.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !showsTask {
                EmptyView()
            } else if let parentRequest {
                NavigationLink {
                    RequestDetailView(task: parentRequest)
                } label: {
                    Label(parentRequest.title, systemImage: "arrow.turn.down.right")
                        .font(.caption)
                }
            } else {
                NavigationLink {
                    RequestDetailView(requestID: output.taskId, initialRequest: nil)
                } label: {
                    Label("Open task", systemImage: "arrow.turn.down.right")
                        .font(.caption)
                }
            }

            DisclosureGroup("Details") {
                LabeledContent("Document type", value: output.kind.label)
                LabeledContent("Format", value: output.contentType)
                if let size = output.size {
                    LabeledContent(
                        "Recorded size",
                        value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                }
            }

            if state.source != .demo && state.capabilities.outputs.list {
                Button {
                    isShowingProvenance = true
                } label: {
                    Label("Where this came from", systemImage: "info.circle")
                        .font(.caption)
                }
            }

            if !output.available {
                Text("This document is listed, but its contents are no longer available.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let content {
                DisclosureGroup("Full document") {
                    OutputContentView(content: content)
                }
            } else if let error {
                NativeErrorDisclosure(summary: "Couldn't load the preview.", details: error)
            } else if canRequestPreview {
                Button {
                    Task { await state.loadOutputContent(taskID: output.taskId, outputID: output.id) }
                } label: {
                    Label("Show preview", systemImage: "eye")
                        .font(.subheadline)
                }
                .disabled(state.connection != .live && state.source != .demo)
            } else if state.source != .demo {
                Text("Previews aren't available for this connection right now.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .sheet(isPresented: $isShowingProvenance) {
            OutputProvenanceInspector(output: output)
                .environmentObject(state)
        }
    }
}

struct OutputPlainSummaryCard: View {
    let summary: OutputDocumentSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick summary")
                .font(.subheadline.bold())
            summaryRow("What this is", summary.whatThisIs)
            summaryRow("What the agent did", summary.whatAgentDid)
            summaryRow("What it means", summary.whatItMeans)
            summaryRow("Needs you?", summary.needsYou)
            if let note = summary.documentNeedsYouNote {
                summaryRow("The document says", note)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.bold())
            Text(value)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OutputContentView: View {
    let content: HermesOutputContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if content.missing {
                Label("This document is no longer available.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if content.metadataOnly {
                Text("Only document details are available; there’s no preview text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let text = content.preview ?? content.content {
                Text(text.isEmpty ? "The document is empty." : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("The connection returned no preview text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if content.previewTruncated {
                Text("Showing part of the preview.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if content.truncated {
                Text("Showing part of the document.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct FeedStatusView: View {
    let feed: NativeFeedState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(statusLabel)
                    .font(.caption.bold())
                    .foregroundStyle(statusColor)
                if let fetchedAt = feed.fetchedAt {
                    Text("Checked \(HumanTimeFormatter.label(fetchedAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(NativeHumanCopy.feedExplanation(feed.status))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var statusLabel: String {
        NativeHumanCopy.feedStatusLabel(feed.status)
    }

    private var statusColor: Color {
        feed.status.semanticTint
    }
}

/// A named feed in a list: its name and status share the first line, and the
/// message under them starts at the name's edge, whatever its length. Rows
/// stacked in one section therefore line up.
struct FeedStatusRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let name: String
    let feed: NativeFeedState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if dynamicTypeSize.isAccessibilitySize {
                nameText
                statusText
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    nameText
                    Spacer(minLength: 0)
                    statusText
                }
            }
            Text(NativeHumanCopy.feedExplanation(feed.status))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let fetchedAt = feed.fetchedAt {
                Text("Checked \(HumanTimeFormatter.label(fetchedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var nameText: some View {
        Text(name)
            .font(.headline)
    }

    private var statusText: some View {
        WorkTag(
            NativeHumanCopy.sentenceCase(NativeHumanCopy.feedStatusLabel(feed.status)),
            color: feed.status.controlRoomColor)
    }
}

private extension HermesOutputKind {
    var label: String {
        switch self {
        case .file: "File"
        case .text: "Text"
        case .log: "Log"
        case .attachment: "Attachment"
        }
    }
}

private extension HermesOutputStatus {
    var label: String {
        switch self {
        case .draft: "Draft"
        case .ready: "Ready"
        }
    }
}
