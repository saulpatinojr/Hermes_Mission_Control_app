import SwiftUI

struct InsightsView: View {
    @EnvironmentObject private var state: AppState

    private var statusCounts: [HermesRequestStatus: Int] {
        NativeInsights.statusCounts(state.requests)
    }

    private var attention: InsightNeedsAttention {
        NativeInsights.needsAttention(requests: state.requests, events: state.boardEvents)
    }

    private var workload: [InsightWorkload] {
        NativeInsights.workload(state.requests)
    }

    private var activity: [InsightActivity] {
        NativeInsights.worthyActivity(state.boardEvents)
    }

    private var tenants: [InsightTenantCount] {
        NativeInsights.tenantCounts(state.requests)
    }

    private var boardFeed: NativeFeedState {
        let status: NativeFeedStatus
        switch state.connection {
        case .live: status = .live
        case .cached: status = .cached
        case .offline: status = .offline
        case .simulated: status = .demo
        }
        return NativeFeedState(
            status: status,
            fetchedAt: state.fetchedAt,
            error: state.connection == .cached || state.connection == .offline ? state.statusDetail : nil)
    }

    private var unfinishedCount: Int {
        NativeInsights.activeStatuses.reduce(0) { $0 + statusCounts[$1, default: 0] }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                currentBoard
                progress
                needsAttention
                agentsAtWork
                workspaces
                recentActivity
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(ControlRoomColor.floor.ignoresSafeArea())
        .navigationTitle("Overview")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await loadData() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(state.isRefreshing || state.isLoadingAgents || state.isLoadingNotifications)
                .accessibilityLabel("Refresh overview")
            }
        }
        .task { await loadData() }
        .onChange(of: state.source) { _, _ in
            Task { await loadData() }
        }
        .refreshable { await loadData() }
    }

    // MARK: Sections

    private var currentBoard: some View {
        section("Current board", footnote: "This includes only information currently loaded from the selected connection.") {
            panelRow { feedRow(.board, "Work board", boardFeed) }
            PanelDivider()
            panelRow { feedRow(.agent, "Agents", state.agentsFeed) }
            PanelDivider()
            panelRow { feedRow(.activity, "Recent activity", state.notificationsFeed) }
        }
    }

    private func feedRow(_ glyph: ControlRoomGlyph, _ name: String, _ feed: NativeFeedState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ControlRoomGlyphView(glyph: glyph, cell: 2)
                .padding(6)
                .background(ControlRoomColor.tile)
            FeedStatusRow(name: name, feed: feed)
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlRoomHeading(title: "Tasks by progress", note: "\(unfinishedCount) unfinished")
            TaskProgressScreen(counts: statusCounts)
            footnoteText("Done and put-away tasks are separate from unfinished work above.")
        }
    }

    private var needsAttention: some View {
        let waiting = attention.blocked + attention.review
        let failures = attention.terminalFailures
        return section(
            "Needs your attention",
            note: waiting.isEmpty ? nil : (waiting.count == 1 ? "1 task" : "\(waiting.count) tasks"),
            footnote: "\(attention.loadedEventCount) recent activity items loaded for this view."
        ) {
            if waiting.isEmpty && failures.isEmpty {
                panelRow {
                    quiet(state.notificationsFeed.status == .capabilityOff
                          ? "No tasks are stuck or waiting for review. Recent activity isn’t available, so unexpected failures weren’t checked."
                          : "No tasks are stuck, waiting for review, or have recent unexpected failures in the loaded information.")
                }
            }
            ForEach(waiting) { request in
                if request.id != waiting.first?.id { PanelDivider() }
                taskLink(request)
            }
            if !failures.isEmpty {
                if !waiting.isEmpty { PanelDivider() }
                panelRow {
                    Text("Recent work failures, current tasks only")
                        .font(.footnote.bold())
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                ForEach(failures) { event in
                    PanelDivider()
                    failureLink(event)
                }
            }
        }
    }

    private var agentsAtWork: some View {
        section("Agents and their work") {
            if workload.isEmpty {
                panelRow { quiet("No unfinished tasks are loaded.") }
            } else {
                ForEach(workload) { row in
                    if row.id != workload.first?.id { PanelDivider() }
                    AgentWorkRow(row: row)
                }
            }
        }
    }

    private var workspaces: some View {
        section("Workspaces") {
            if tenants.isEmpty {
                panelRow { quiet("No workspace names were loaded.") }
            } else {
                ForEach(tenants) { item in
                    if item.id != tenants.first?.id { PanelDivider() }
                    panelRow {
                        HStack {
                            Text(item.tenant)
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            Text("\(item.count)")
                                .font(.subheadline.bold().monospacedDigit())
                        }
                        .foregroundStyle(ControlRoomColor.ink)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private var recentActivity: some View {
        section(
            "Recent activity",
            footnote: "Showing the latest \(state.boardEvents.count) activity items available, not the full history."
        ) {
            if state.notificationsFeed.status == .capabilityOff {
                panelRow { quiet("Recent activity isn’t available for this connection.") }
            } else if activity.isEmpty {
                panelRow {
                    quiet("No finished work, tasks marked stuck or awaiting review, or unexpected failures appear in these activity records.")
                }
            } else {
                ForEach(activity) { item in
                    if item.id != activity.first?.id { PanelDivider() }
                    NavigationLink {
                        RequestDetailView(
                            requestID: item.event.taskId,
                            initialRequest: state.requests.first { $0.id == item.event.taskId })
                    } label: {
                        panelRow { ActivitySummaryRow(item: item, showsMessage: true) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Pieces

    private func section<Content: View>(
        _ title: String,
        note: String? = nil,
        footnote: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ControlRoomHeading(title: title, note: note)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .controlRoomPanel()
            if let footnote {
                footnoteText(footnote)
            }
        }
    }

    private func panelRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(ControlRoomColor.secondaryInk)
    }

    private func footnoteText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(ControlRoomColor.secondaryInk)
    }

    private func taskLink(_ request: HermesRequest) -> some View {
        let needsApproval = attention.approvalRequired.contains { $0.id == request.id }
        return NavigationLink {
            RequestDetailView(requestID: request.id, initialRequest: request)
        } label: {
            panelRow {
                HStack(spacing: 12) {
                    RobotView(
                        look: AgentRoster.look(forAssignee: request.assignee),
                        mood: request.status.robotMood,
                        cell: 2,
                        headOnly: true)
                    VStack(alignment: .leading, spacing: 2) {
                        WorkTag(
                            needsApproval ? "Needs your approval" : request.status.label,
                            tone: request.status.tone)
                        Text(request.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ControlRoomColor.ink)
                        Text("\(NativeHumanCopy.assigneeDisplayName(request.assignee)), added \(HumanTimeFormatter.label(request.createdAt))")
                            .font(.caption)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    PanelChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func failureLink(_ event: HermesBoardEvent) -> some View {
        NavigationLink {
            RequestDetailView(
                requestID: event.taskId,
                initialRequest: state.requests.first { $0.id == event.taskId })
        } label: {
            panelRow {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        WorkTag(NativeHumanCopy.eventLabel(event.type), tone: .stuck)
                        Text(event.taskTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ControlRoomColor.ink)
                        Text(event.message)
                            .font(.caption)
                            .foregroundStyle(ControlRoomColor.secondaryInk)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    PanelChevron()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadData() async {
        await state.refresh()
        await state.loadAgents()
        await state.loadBoardEvents()
    }
}

struct PanelDivider: View {
    var body: some View {
        Rectangle()
            .fill(ControlRoomColor.panelLine)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// One agent, how its work is going and how many tasks that covers.
struct AgentWorkRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let row: InsightWorkload

    private var role: String {
        AgentRoster.profile(callsign: row.assignee).map { LivingOfficeCopy.roleLabel($0.source) }
            ?? "Agent details not available"
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            RobotView(
                look: AgentRoster.look(forAssignee: row.assignee),
                mood: row.group.robotMood,
                cell: 5.0 / 3.0,
                headOnly: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(NativeHumanCopy.assigneeDisplayName(row.assignee))
                    .font(.subheadline.bold())
                    .foregroundStyle(ControlRoomColor.ink)
                Text(role)
                    .font(.caption)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 4)
            }
            WorkTag(row.group.label, tone: row.group.tone)
            Text("\(row.count)")
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(ControlRoomColor.ink)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Unfinished tasks by status, on the same screen as the Office wall. While
/// every row fits, one square is one task; past that, the squares become bars.
struct TaskProgressScreen: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let counts: [HermesRequestStatus: Int]

    static let mostSquares = 7

    private var largest: Int {
        NativeInsights.activeStatuses.map { counts[$0, default: 0] }.max() ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 11) {
                ForEach(NativeInsights.activeStatuses, id: \.self) { status in
                    let count = counts[status, default: 0]
                    GridRow {
                        Text(status.label)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ControlRoomColor.screenText)
                        if !dynamicTypeSize.isAccessibilitySize {
                            amount(count, color: status.tone.screenColor)
                        }
                        PixelNumber(
                            count,
                            color: count > 0 ? status.tone.screenColor : ControlRoomColor.screenQuiet,
                            cell: 2.5)
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Rectangle()
                .fill(ControlRoomColor.screenFrame)
                .frame(height: 1)
                .accessibilityHidden(true)
            HStack {
                Text("Done \(counts[.done, default: 0])")
                Spacer(minLength: 8)
                Text("Put away \(counts[.archived, default: 0])")
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ControlRoomColor.screenText)
        }
        .padding(18)
        .controlRoomScreen()
    }

    @ViewBuilder
    private func amount(_ count: Int, color: Color) -> some View {
        if largest <= Self.mostSquares {
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { _ in
                    Rectangle().fill(color).frame(width: 15, height: 15)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 15)
        } else {
            GeometryReader { proxy in
                Rectangle()
                    .fill(color)
                    .frame(width: proxy.size.width * CGFloat(count) / CGFloat(largest))
            }
            .frame(height: 15)
        }
    }
}
