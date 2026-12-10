import SwiftUI

/// The board: the active environment's task list, grouped by status
/// in canonical column order, with the environment name, connection
/// honesty state (LIVE / CACHED / OFFLINE / DEMO), and identity
/// handshake state in the header. Read-only in increment 1.
struct BoardView: View {
    @EnvironmentObject private var state: AppState
    @State private var writeForm: NativeWriteForm?
    @State private var filters = BoardTaskFilters()

    private var grouped: [(status: HermesRequestStatus, tasks: [HermesRequest])] {
        HermesRequestStatus.columnOrder.compactMap { status in
            let tasks = filteredRequests.filter { $0.status == status }
            return tasks.isEmpty ? nil : (status: status, tasks: tasks)
        }
    }

    private var filteredRequests: [HermesRequest] {
        NativeBoardSearch.filter(state.requests, using: filters)
    }

    private var shareSummary: String {
        NativeBoardShareSummary.make(
            environmentName: state.source == .demo ? "Demo data" : state.activeEnvironmentName,
            connection: state.connection,
            requests: state.requests,
            events: state.boardEvents,
            eventsAvailable: eventsAreAvailable)
    }

    private var eventsAreAvailable: Bool {
        switch state.notificationsFeed.status {
        case .live, .cached, .demo: true
        case .offline, .capabilityOff: false
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.activeEnvironmentName)
                                .font(.headline)
                            Spacer()
                            Text(state.connection.label)
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(badgeColor.opacity(0.16)))
                                .foregroundStyle(Color.primary)
                                .overlay {
                                    Capsule().strokeBorder(badgeColor.opacity(0.45), lineWidth: 0.75)
                                }
                        }
                        if state.source != .demo {
                            Text(state.identityState.label)
                                .font(.caption)
                                .foregroundStyle(state.identityState == .mismatch ? Color.red : Color.secondary)
                            if let identity = state.bridgeIdentity {
                                Text("Bridge: \(identity.name)\(identity.role.map { " (\($0))" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(NativeHumanCopy.connectionSummary(
                            state.connection,
                            environmentName: state.activeEnvironmentName))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if state.connection == .cached || state.connection == .offline,
                           !state.statusDetail.isEmpty {
                            DisclosureGroup("Connection details") {
                                Text(state.statusDetail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        if state.source == .demo || !state.canWrite(.create) {
                            Text(state.writeReadinessMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        NavigationLink {
                            InsightsView()
                        } label: {
                            Label("Insights", systemImage: "chart.bar")
                        }
                    }
                }

                if state.connection == .live || state.connection == .cached || state.source == .demo {
                    Section("What needs you · What changed") {
                        BoardBriefView(eventsAvailable: eventsAreAvailable)
                    }
                }

                Section("Find tasks") {
                    HStack(spacing: 10) {
                        filterMenu(title: filters.team.label, systemImage: "person.2") {
                            Button("All teams") { filters.team = .all }
                            Button("X-Men") { filters.team = .xMen }
                            Button("Avengers") { filters.team = .avengers }
                            Button("Other") { filters.team = .other }
                        }
                        filterMenu(
                            title: filters.status?.label ?? "All statuses",
                            systemImage: "line.3.horizontal.decrease") {
                                Button("All statuses") { filters.status = nil }
                                ForEach(HermesRequestStatus.columnOrder, id: \.self) { status in
                                    Button(status.label) { filters.status = status }
                                }
                            }
                    }
                    HStack(spacing: 10) {
                        filterMenu(
                            title: filters.assignee.map(agentLabel) ?? "All agents",
                            systemImage: "person.crop.circle") {
                                Button("All agents") { filters.assignee = nil }
                                ForEach(NativeBoardSearch.agentOptions(state.requests)) { option in
                                    Button(option.label) { filters.assignee = option.id }
                                }
                            }
                        if filters.hasFilters {
                            Button("Clear filters") { filters = BoardTaskFilters() }
                                .font(.caption)
                        }
                    }
                }

                if filteredRequests.isEmpty {
                    Section {
                        Text(filters.hasFilters
                             ? "Nothing matches that yet."
                             : (state.connection == .offline
                                ? "We couldn't reach the bridge, and there isn't a saved board to show."
                                : "This board is empty."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(grouped, id: \.status) { group in
                    Section("\(group.status.label) · \(group.tasks.count)") {
                        ForEach(group.tasks) { task in
                            NavigationLink(destination: RequestDetailView(task: task)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(task.title)
                                        .font(.body)
                                    HStack(spacing: 8) {
                                        Text(NativeHumanCopy.assigneeDisplayName(task.assignee))
                                        if task.tenant != "default" {
                                            Text(task.tenant)
                                        }
                                        Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    if !task.body.isEmpty {
                                        Text(task.body)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Mission Control")
            .searchable(text: $filters.query, prompt: "Search tasks, people or agent packs")
            .refreshable {
                await state.refresh()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: shareSummary) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share board status")

                    Button {
                        guard state.canWrite(.create), let environment = state.activeEnvironment else { return }
                        state.clearWriteFeedback()
                        writeForm = NativeWriteForm(
                            kind: .newRequest,
                            task: nil,
                            environmentID: environment.id,
                            environmentName: environment.name)
                    } label: {
                        Label("New Request", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(!state.canWrite(.create))

                    Button {
                        Task { await state.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isRefreshing)
                }
            }
            .sheet(item: $writeForm) { form in
                TaskWriteFormView(form: form)
                    .environmentObject(state)
            }
        }
    }

    private var badgeColor: Color {
        state.connection.semanticTint
    }

    private func agentLabel(_ id: String) -> String {
        NativeBoardSearch.agentOptions(state.requests).first { $0.id == id }?.label ?? id.capitalized
    }

    private func filterMenu<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Menu(content: content) {
            Label(title, systemImage: systemImage)
                .font(.caption)
        }
        .buttonStyle(.bordered)
    }
}

private struct BoardBriefView: View {
    @EnvironmentObject private var state: AppState
    let eventsAvailable: Bool

    private var brief: NativeBoardBrief {
        NativeBoardBrief.derive(
            requests: state.requests,
            events: state.boardEvents,
            eventsAvailable: eventsAvailable)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if brief.isAllQuiet {
                Text("All quiet. Nothing needs you right now.")
                    .font(.subheadline)
            } else {
                if brief.needsAttentionCount > 0 {
                    Text(NativeHumanCopy.taskAttentionCopy(brief.needsAttentionCount))
                        .font(.subheadline.bold())
                }
                ForEach(brief.runningTasks) { task in
                    Text("\(NativeHumanCopy.assigneeDisplayName(task.assignee)) is working on “\(task.title)”.")
                        .font(.subheadline)
                }
                if !eventsAvailable && brief.needsAttentionCount == 0 && brief.runningTasks.isEmpty {
                    Text("No blocked, review, or running tasks are on this board. Recent changes aren't available.")
                        .font(.subheadline)
                }
            }

            if brief.eventsAvailable {
                if brief.recentActivity.isEmpty {
                    if !brief.isAllQuiet {
                        Text("No noteworthy changes appear in the loaded activity.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("What changed · latest \(brief.loadedEventCount) events loaded")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    ForEach(brief.recentActivity) { item in
                        Text("\(item.displayLabel) “\(item.event.taskTitle)” \(HumanTimeFormatter.label(item.event.createdAt)).")
                            .font(.caption)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }

}
