import SwiftUI

struct OutputsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    FeedStatusView(feed: state.outputsFeed)
                    if let error = state.outputsFeed.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if state.outputsFeed.status == .capabilityOff {
                    Section {
                        Text("Output listing is not enabled for this environment.")
                            .foregroundStyle(.secondary)
                    }
                } else if state.boardOutputs.isEmpty {
                    Section {
                        if state.isLoadingOutputs {
                            ProgressView("Loading outputs…")
                        } else {
                            Text(state.outputsFeed.status == .offline
                                 ? "Outputs are unavailable while the bridge is offline."
                                 : "No outputs have been recorded.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                ForEach(state.boardOutputs) { output in
                    OutputCard(output: output)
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
                                Text("Load more outputs")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .disabled(state.isLoadingOutputs)
                    }
                }
            }
            .navigationTitle("Outputs")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.loadBoardOutputs() }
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
            .onChange(of: state.capabilities.outputs.list) { _, enabled in
                if enabled { Task { await state.loadBoardOutputs() } }
            }
            .refreshable { await state.loadBoardOutputs() }
        }
    }
}

struct OutputCard: View {
    @EnvironmentObject private var state: AppState
    let output: HermesOutput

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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(output.title)
                    .font(.headline)
                Spacer()
                Text(output.available ? output.status.label : "Missing")
                    .font(.caption.bold())
                    .foregroundStyle(output.available ? Color.secondary : Color.red)
            }
            Text("\(output.kind.label) · \(output.contentType)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("From \(output.producingAgent) · \(output.createdAt)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let size = output.size {
                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let parentRequest {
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
                    Label("Open request \(output.taskId)", systemImage: "arrow.turn.down.right")
                        .font(.caption)
                }
            }

            if !output.available {
                Text("This output is recorded, but its file is no longer available on the bridge.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if let content {
                OutputContentView(content: content)
            } else if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if canRequestPreview {
                Button {
                    Task { await state.loadOutputContent(taskID: output.taskId, outputID: output.id) }
                } label: {
                    Label("Preview", systemImage: "eye")
                        .font(.subheadline)
                }
                .disabled(state.connection != .live && state.source != .demo)
            } else if state.source != .demo {
                Text("Preview is not enabled or the bridge is not LIVE.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
    }
}

private struct OutputContentView: View {
    let content: HermesOutputContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if content.missing {
                Label("This output is no longer available on the bridge.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if content.metadataOnly {
                Text("The bridge returned metadata only; no preview content is available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let text = content.preview ?? content.content {
                Text(text.isEmpty ? "The output is empty." : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("The bridge returned no preview text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if content.previewTruncated {
                Text("Preview is truncated.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if content.truncated {
                Text("The full output is truncated.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }
}

struct FeedStatusView: View {
    let feed: NativeFeedState

    var body: some View {
        HStack(spacing: 8) {
            Text(statusLabel)
                .font(.caption.bold())
                .foregroundStyle(statusColor)
            if let fetchedAt = feed.fetchedAt {
                Text("Checked \(fetchedAt)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusLabel: String {
        switch feed.status {
        case .live: "LIVE"
        case .cached: "CACHED"
        case .offline: "OFFLINE"
        case .demo: "DEMO"
        case .capabilityOff: "NOT ENABLED"
        }
    }

    private var statusColor: Color {
        switch feed.status {
        case .live: .green
        case .cached: .orange
        case .offline: .red
        case .demo: .secondary
        case .capabilityOff: .secondary
        }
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
        case .draft: "DRAFT"
        case .ready: "READY"
        }
    }
}
