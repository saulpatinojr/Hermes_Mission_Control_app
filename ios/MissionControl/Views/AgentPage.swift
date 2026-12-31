import SwiftUI

/// The one page of an agent: who it is, what to give it, how it has done and
/// what it is doing.
struct AgentPage: View {
    @EnvironmentObject private var state: AppState
    let card: AgentRosterCard
    @State private var isHandingOver = false

    private static let shownFinished = 5

    private var name: String {
        card.callsign.map(NativeHumanCopy.agentDisplayName) ?? card.displayName
    }

    private var boardName: String {
        AgentRoster.canonicalAssignee(card.callsign ?? card.displayName)
    }

    var body: some View {
        let work = state.boardPageModel().tasks(of: boardName)
        let story = AgentStory.story(callsign: card.callsign)
        ControlRoomPage {
            portrait(story, work: work)
            if let story {
                PageSection("Good at") {
                    PageFlow(spacing: 8) {
                        ForEach(story.goodAt, id: \.self) { skill in
                            Text(skill)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ControlRoomColor.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(ControlRoomColor.panel)
                                .overlay {
                                    Rectangle().strokeBorder(ControlRoomColor.outline, lineWidth: 2)
                                }
                        }
                    }
                }
            }
            PageSection("Record") {
                AgentRecordScreen(record: AgentRecord.derive(
                    card: card,
                    tasks: state.requests.filter {
                        AgentRoster.canonicalAssignee($0.assignee)
                            .caseInsensitiveCompare(boardName) == .orderedSame
                    },
                    pressure: state.pressureSnapshot))
            }
            PageSection("Right now") {
                rightNow(work)
            }
            PageSection("Recent work") {
                if work.finished.isEmpty {
                    PanelText("No finished task is on the board for \(name) yet.", isQuiet: true)
                } else {
                    PanelRows(Array(work.finished.prefix(Self.shownFinished))) { taskLink($0) }
                }
            }
            if let note = card.activityNote, state.source != .demo {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                    .padding(.horizontal, 6)
            }
            Button("Hand \(name) a task") { isHandingOver = true }
                .buttonStyle(PanelButtonStyle(isMain: true))
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await state.loadAgents()
            await state.loadBoardPage()
        }
        .refreshable {
            await state.loadAgents(force: true)
            await state.loadBoardPage(force: true)
        }
        .sheet(isPresented: $isHandingOver) {
            HandOverSheet(agent: card.callsign ?? card.displayName)
                .environmentObject(state)
        }
    }

    private func portrait(
        _ story: AgentStory?,
        work: (waiting: [WaitingTask], open: [BoardLine], finished: [BoardLine])
    ) -> some View {
        let running = work.open.first { $0.task.status == .running }
        let tag: (text: String, tone: WorkTone, mood: RobotMood)
        if let waiting = work.waiting.first {
            tag = (waiting.tag(), waiting.kind.tone, waiting.kind == .stuck ? RobotMood.stuck : RobotMood.looking)
        } else if running != nil {
            tag = ("Working", .working, .awake)
        } else if !work.open.isEmpty {
            tag = ("Has work waiting", .ready, .looking)
        } else {
            tag = ("Free", .quiet, .resting)
        }
        let team = card.team.map { ", \($0)" } ?? ""
        return VStack(alignment: .leading, spacing: 0) {
            RobotView(look: card.look, mood: tag.mood, cell: 5)
                .frame(maxWidth: .infinity)
                .padding(.top, 16)
                .background(ControlRoomColor.wall)
            Rectangle()
                .fill(ControlRoomColor.outline)
                .frame(height: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.title.weight(.heavy))
                    .foregroundStyle(ControlRoomColor.ink)
                    .accessibilityAddTraits(.isHeader)
                WorkTag(tag.text, tone: tag.tone)
                Text(LivingOfficeCopy.roleLabel(card.sourceOrRole) + team)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                Text(story?.purpose ?? "This agent is on your board, but not on the roster this app knows.")
                    .font(.body)
                    .foregroundStyle(ControlRoomColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .padding(14)
        }
        .controlRoomPanel()
    }

    @ViewBuilder
    private func rightNow(_ work: (waiting: [WaitingTask], open: [BoardLine], finished: [BoardLine])) -> some View {
        if work.waiting.isEmpty && work.open.isEmpty {
            PanelText("\(name) has no open task and is free for the next one.", isQuiet: true)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(work.waiting) { waiting in
                    if waiting.id != work.waiting.first?.id { PanelDivider() }
                    NavigationLink {
                        RequestDetailView(task: waiting.task)
                    } label: {
                        TaskRow(
                            task: waiting.task,
                            tag: waiting.tag(),
                            tone: waiting.kind.tone,
                            words: waiting.line)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(work.open) { line in
                    if !work.waiting.isEmpty || line.id != work.open.first?.id { PanelDivider() }
                    taskLink(line)
                }
            }
            .controlRoomPanel()
        }
    }

    private func taskLink(_ line: BoardLine) -> some View {
        NavigationLink {
            RequestDetailView(task: line.task)
        } label: {
            TaskRow(task: line.task, tag: line.tag, words: line.words)
        }
        .buttonStyle(.plain)
    }
}

/// The agent page on its own, as the Office and a notification open it.
struct AgentSheet: View {
    @Environment(\.dismiss) private var dismiss
    let card: AgentRosterCard

    var body: some View {
        NavigationStack {
            AgentPage(card: card)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct AgentRecordScreen: View {
    let record: AgentRecord

    var body: some View {
        ScreenCounts(counts: [
            .init(label: "Finished", value: record.finished, tone: .working),
            .init(label: "Failed", value: record.failed, tone: .stuck),
            .init(label: "Minutes a task", value: record.minutesPerTask, tone: .ready),
        ])
    }
}

/// Numbers side by side on the dark screen. A dash means "not reported".
struct ScreenCounts: View {
    struct Count: Identifiable {
        var label: String
        var value: Int?
        var tone: WorkTone
        var id: String { label }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let counts: [Count]

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: 4))
        layout {
            ForEach(counts) { count in
                VStack(spacing: 7) {
                    if let value = count.value {
                        PixelNumber(
                            value,
                            color: value > 0 ? count.tone.screenColor : ControlRoomColor.screenQuiet,
                            cell: 4)
                    } else {
                        Rectangle()
                            .fill(ControlRoomColor.screenQuiet)
                            .frame(width: 14, height: 4)
                            .padding(.vertical, 12)
                    }
                    Text(count.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ControlRoomColor.screenText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(count.label), \(count.value.map { String($0) } ?? "not reported")")
            }
        }
        .padding(18)
        .controlRoomScreen()
    }
}

/// Puts its children side by side and starts a new line when one doesn't fit.
struct PageFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(
            width: rows.map(\.width).max() ?? 0,
            height: rows.last.map { $0.top + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(
                    at: CGPoint(x: x, y: bounds.minY + row.top),
                    proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var top: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            let wanted = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty, wanted > width {
                rows.append(row)
                row = Row(top: row.top + row.height + spacing)
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
