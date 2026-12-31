import SwiftUI

/// Everything the agents have saved, newest first, by day.
struct OutputsView: View {
    @EnvironmentObject private var state: AppState
    @State private var query = ""
    @State private var author = Self.everyone

    private static let everyone = ""

    var body: some View {
        let rows = state.documentRows()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = rows.filter {
            (author == Self.everyone || $0.author == author) && (trimmed.isEmpty || $0.matches(trimmed))
        }
        ControlRoomPage {
            VStack(alignment: .leading, spacing: 12) {
                PageSearchField(prompt: "Search documents", text: $query)
                if !rows.isEmpty {
                    FilterChips(choices: authors(rows), selection: $author)
                }
            }
            if shown.isEmpty {
                PanelText(emptyWords(hasRows: !rows.isEmpty), isQuiet: true)
            }
            ForEach(DocumentDay.group(shown)) { day in
                PageSection(day.title, note: "\(day.rows.count)") {
                    PanelRows(day.rows) { DocumentRowLink(row: $0) }
                }
            }
            if let error = state.outputsFeed.error {
                NativeErrorDisclosure(summary: "Couldn’t load the newest documents.", details: error)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .controlRoomPanel()
            }
            if state.outputsNextBefore != nil {
                Button(state.isLoadingOutputs ? "Loading…" : "Show older documents") {
                    Task { await state.loadMoreBoardOutputs() }
                }
                .buttonStyle(PanelButtonStyle())
                .disabled(state.isLoadingOutputs)
            }
        }
        .navigationTitle("Documents")
        .task(id: state.source) { await state.loadBoardOutputs() }
        .onChange(of: state.capabilities.outputs.list) { _, _ in
            Task { await state.loadBoardOutputs() }
        }
        .onChange(of: state.source) { _, _ in author = Self.everyone }
        .refreshable { await state.loadBoardOutputs(force: true) }
    }

    /// Everyone, then the agents with the most documents.
    private func authors(_ rows: [DocumentRow]) -> [FilterChoice<String>] {
        let counts = Dictionary(grouping: rows, by: \.author).mapValues(\.count)
        let names = counts.keys.sorted {
            counts[$0] == counts[$1] ? $0 < $1 : (counts[$0] ?? 0) > (counts[$1] ?? 0)
        }
        return [FilterChoice(value: Self.everyone, label: "Everyone")]
            + names.map { FilterChoice(value: $0, label: NativeHumanCopy.assigneeDisplayName($0)) }
    }

    private func emptyWords(hasRows: Bool) -> String {
        if hasRows { return "No document matches that." }
        if state.isLoadingOutputs { return "Looking for documents…" }
        switch state.outputsFeed.status {
        case .capabilityOff:
            return "This connection doesn’t show documents yet. Turn on controls for it in Settings."
        case .offline:
            return "Couldn’t reach your computer, and no documents have been saved on this device yet."
        case .live, .cached, .demo:
            return "No agent has saved a document yet. The first one appears here by itself."
        }
    }
}

struct DocumentRowLink: View {
    let row: DocumentRow
    var showsTask = true

    var body: some View {
        NavigationLink {
            ReadingPage(output: row.output)
        } label: {
            HStack(spacing: 11) {
                RobotView(
                    look: AgentRoster.look(forAssignee: row.output.producingAgent),
                    cell: 2,
                    headOnly: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ControlRoomColor.ink)
                    if showsTask, let taskTitle = row.taskTitle {
                        Text("For: \(taskTitle)")
                            .font(.footnote)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                    }
                    Text(row.words())
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                PanelChevron()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One document on a clean page: title, who wrote it, for which task, and the
/// text itself.
struct ReadingPage: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("mission-control.reading-size.v1") private var sizeStep = 1
    @ScaledMetric(relativeTo: .body) private var baseSize: CGFloat = 17
    @State private var isShowingOrigin = false
    @State private var answerRequest: TaskAnswerRequest?
    @State private var blocks: [DocumentBlock] = []
    @State private var isCut = false

    let output: HermesOutput

    private static let sizes: [CGFloat] = [0.88, 1, 1.2, 1.45]
    /// More than this is a log, not something to read on a phone.
    private static let mostCharacters = 200_000

    private var task: HermesRequest? {
        state.taskDetailStates[output.taskId]?.request
            ?? state.requests.first { $0.id == output.taskId }
    }

    private var content: HermesOutputContent? {
        state.outputContent(taskID: output.taskId, outputID: output.id)
    }

    private var text: String? {
        guard let content, !content.missing, !content.metadataOnly else { return nil }
        return content.content ?? content.preview
    }

    private var size: CGFloat {
        baseSize * Self.sizes[min(max(sizeStep, 0), Self.sizes.count - 1)]
    }

    var body: some View {
        let row = DocumentRow(
            output: output,
            task: task,
            terms: state.outputTextSummary(taskID: output.taskId, outputID: output.id))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header(row)
                    .padding(.bottom, 12)
                if text == nil {
                    Text(unreadableWords(row))
                        .font(.body)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                } else if blocks.isEmpty {
                    Text("This document is empty.")
                        .font(.body)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .padding(.top, 8)
                }
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                    // The title is already at the top of the page.
                    if index > 0 || !isTitle(block, of: row) {
                        DocumentBlockView(block: block, size: size)
                    }
                }
                if isCut {
                    Text("This is the first part. The whole document is on your computer.")
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .padding(.top, 20)
                }
                answers
                    .padding(.top, 26)
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 36)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ControlRoomColor.paper)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if text != nil {
                    Menu {
                        Picker("Text size", selection: $sizeStep) {
                            Text("Small").tag(0)
                            Text("Normal").tag(1)
                            Text("Large").tag(2)
                            Text("Very large").tag(3)
                        }
                    } label: {
                        Label("Text size", systemImage: "textformat.size")
                            .labelStyle(.iconOnly)
                    }
                }
                if let text {
                    ShareLink(item: text, subject: Text(row.title)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                    }
                }
                Button {
                    isShowingOrigin = true
                } label: {
                    Label("Where this came from", systemImage: "info.circle")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .task { await load() }
        .onChange(of: text) { _, _ in layOut() }
        .sheet(isPresented: $isShowingOrigin) {
            OutputProvenanceInspector(output: output)
                .environmentObject(state)
        }
        .sheet(item: $answerRequest) { request in
            TaskAnswerSheet(request: request)
                .environmentObject(state)
        }
    }

    private func header(_ row: DocumentRow) -> some View {
        let profile = AgentRoster.profile(callsign: row.author)
        let name = NativeHumanCopy.assigneeDisplayName(output.producingAgent)
        return VStack(alignment: .leading, spacing: 14) {
            Text(row.title)
                .font(.title.weight(.heavy))
                .foregroundStyle(ControlRoomColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                RobotView(
                    look: AgentRoster.look(forAssignee: output.producingAgent),
                    cell: 1.8,
                    headOnly: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.map { "\(name), \($0.job)" } ?? name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ControlRoomColor.ink)
                    Text(HumanTimeFormatter.label(output.createdAt))
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
            }
            .accessibilityElement(children: .combine)
            NavigationLink {
                RequestDetailView(requestID: output.taskId, initialRequest: task)
            } label: {
                HStack {
                    Text("For: \(task?.title ?? "a task that is no longer on the board")")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .accessibilityHidden(true)
                }
                .foregroundStyle(ControlRoomColor.accent)
                .padding(12)
                .background(ControlRoomColor.tile)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let notice = state.writeNotice {
                PageNotice(text: notice)
            }
        }
    }

    @ViewBuilder
    private var answers: some View {
        if let task, let waiting = state.waitingTask(for: task), waiting.kind == .review {
            PanelButtonRow {
                Button("Approve the task") {
                    state.clearWriteFeedback()
                    answerRequest = TaskAnswerRequest(kind: .approve, task: task)
                }
                .buttonStyle(PanelButtonStyle(isMain: true))
                Button("Send back") {
                    state.clearWriteFeedback()
                    answerRequest = TaskAnswerRequest(kind: .sendBack, task: task)
                }
                .buttonStyle(PanelButtonStyle())
            }
        }
    }

    private func unreadableWords(_ row: DocumentRow) -> String {
        if !output.available || content?.missing == true {
            return "This document is on the list, but the file is no longer on your computer."
        }
        if state.outputContentError(taskID: output.taskId, outputID: output.id) != nil {
            return "Couldn’t load this document. Go back and open it again to try once more."
        }
        if content != nil {
            return row.kind.canBeRead
                ? "Your computer sent no text for this document. You can open it there."
                : "\(row.kind.label)s open on your computer only."
        }
        if !row.kind.canBeRead && !canLoad { return "\(row.kind.label)s open on your computer only." }
        if !canLoad { return "Reading waits until the board is back." }
        return "Opening…"
    }

    private var canLoad: Bool {
        state.source == .demo || (state.connection == .live && state.capabilities.outputs.preview)
    }

    /// The first heading is the title, so it isn't shown twice.
    private func isTitle(_ block: DocumentBlock, of row: DocumentRow) -> Bool {
        guard case .heading(_, let text) = block else { return false }
        return text.caseInsensitiveCompare(row.title) == .orderedSame
    }

    private func load() async {
        layOut()
        await state.loadOutputContent(taskID: output.taskId, outputID: output.id)
        layOut()
        await state.loadBoardEvents()
    }

    private func layOut() {
        guard let text else {
            blocks = []
            return
        }
        isCut = text.count > Self.mostCharacters || content?.truncated == true
            || (content?.content == nil && content?.previewTruncated == true)
        let shown = String(text.prefix(Self.mostCharacters))
        // Only prose is laid out; code and data stay as they are.
        let isProse = ["text/markdown", "text/plain", "text/x-markdown"]
            .contains { output.contentType.lowercased().hasPrefix($0) } || output.kind == .text
        blocks = isProse ? DocumentBlock.parse(shown) : (shown.isEmpty ? [] : [.fixed(shown)])
    }
}

/// A document opened from the Office.
struct DocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let output: HermesOutput

    var body: some View {
        NavigationStack {
            ReadingPage(output: output)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}

private struct DocumentBlockView: View {
    let block: DocumentBlock
    let size: CGFloat

    var body: some View {
        switch block {
        case .heading(let level, let text):
            styled(text)
                .font(.system(size: size * (level <= 1 ? 1.4 : level == 2 ? 1.22 : 1.08), weight: .bold))
                .padding(.top, 22)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            styled(text)
                .font(.system(size: size))
                .lineSpacing(size * 0.35)
                .padding(.top, 10)
        case .item(let mark, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark)
                    .font(.system(size: size))
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                styled(text)
                    .font(.system(size: size))
                    .lineSpacing(size * 0.35)
            }
            .padding(.leading, CGFloat(depth) * size)
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
        case .quote(let text):
            styled(text)
                .font(.system(size: size).italic())
                .lineSpacing(size * 0.35)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(ControlRoomColor.panelLine).frame(width: 4)
                }
                .padding(.top, 12)
        case .fixed(let text):
            ScrollView(.horizontal) {
                Text(text)
                    .font(.system(size: size * 0.82, design: .monospaced))
                    .foregroundStyle(ControlRoomColor.ink)
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(ControlRoomColor.tile)
            .padding(.top, 12)
        case .line:
            Rectangle()
                .fill(ControlRoomColor.panelLine)
                .frame(height: 1)
                .padding(.top, 20)
                .accessibilityHidden(true)
        }
    }

    /// Bold, italics and links inside a line. Pictures and web pages inside
    /// the text are never loaded.
    private func styled(_ text: String) -> some View {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let attributed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return Text(attributed)
            .foregroundStyle(ControlRoomColor.ink)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
