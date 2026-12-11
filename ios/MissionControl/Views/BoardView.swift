import SwiftUI

/// The board: the active environment's task list, grouped by status
/// in canonical column order, with the environment name, connection
/// honesty state (LIVE / CACHED / OFFLINE / DEMO), and identity
/// handshake state in the header. Read-only in increment 1.
struct BoardView: View {
    @EnvironmentObject private var state: AppState
    @State private var writeForm: NativeWriteForm?
    @State private var filters = BoardTaskFilters()

    private func shareSummary(_ model: NativeBoardScreenModel) -> String {
        NativeBoardShareSummary.make(
            environmentName: state.source == .demo ? "Demo data" : state.activeEnvironmentName,
            connection: state.connection,
            eventStreamState: state.eventStreamState,
            requests: state.requests,
            events: state.boardEvents,
            eventsAvailable: model.brief.eventsAvailable,
            brief: model.brief)
    }

    var body: some View {
        let model = state.boardScreenModel(filters: filters)
        let status = NativeStatusPresentation.derive(
            connection: state.connection,
            eventStream: state.eventStreamState)
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(state.activeEnvironmentName)
                                .font(.headline)
                            Spacer()
                            Text(status.badgeTitle)
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(status.badgeTone.color.opacity(0.16)))
                                .foregroundStyle(Color.primary)
                                .overlay {
                                    Capsule().strokeBorder(status.badgeTone.color.opacity(0.45), lineWidth: 0.75)
                                }
                        }
                        if state.source != .demo {
                            Text(state.identityState.label)
                                .font(.caption)
                                .foregroundStyle(state.identityState == .mismatch ? Color.red : Color.secondary)
                            DisclosureGroup("Details") {
                                if let identity = state.bridgeIdentity {
                                    Text("Agent connection: \(identity.name)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let role = identity.role {
                                        Text("Role: \(role)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if state.connection == .cached || state.connection == .offline,
                                   !state.statusDetail.isEmpty {
                                    Text(state.statusDetail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        Text(NativeHumanCopy.connectionSummary(
                            state.connection,
                            environmentName: state.activeEnvironmentName,
                            eventStreamState: state.eventStreamState))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if state.source == .demo || !state.canWrite(.create) {
                            Text(state.writeReadinessMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        NavigationLink {
                            InsightsView()
                        } label: {
                            Label("Overview", systemImage: "chart.bar")
                        }
                    }
                }

                if state.connection == .live || state.connection == .cached || state.source == .demo {
                    Section("Needs your attention · Recent activity") {
                        BoardBriefView(brief: model.brief)
                    }
                }

                Section("Find work") {
                    HStack(spacing: 10) {
                        filterMenu(title: filters.team.label, systemImage: "person.2") {
                            Button("All groups") { filters.team = .all }
                            Button("X-Men") { filters.team = .xMen }
                            Button("Avengers") { filters.team = .avengers }
                            Button("Other") { filters.team = .other }
                        }
                        filterMenu(
                            title: filters.status?.label ?? "Any status",
                            systemImage: "line.3.horizontal.decrease") {
                                Button("Any status") { filters.status = nil }
                                ForEach(HermesRequestStatus.columnOrder, id: \.self) { status in
                                    Button(status.label) { filters.status = status }
                                }
                            }
                    }
                    HStack(spacing: 10) {
                        filterMenu(
                            title: filters.assignee.map { agentLabel($0, options: model.agentOptions) } ?? "All agents",
                            systemImage: "person.crop.circle") {
                                Button("All agents") { filters.assignee = nil }
                                ForEach(model.agentOptions) { option in
                                    Button(option.label) { filters.assignee = option.id }
                                }
                            }
                        if filters.hasFilters {
                            Button("Clear filters") { filters = BoardTaskFilters() }
                                .font(.caption)
                        }
                    }
                }

                if model.filteredRequests.isEmpty {
                    Section {
                        Text(filters.hasFilters
                             ? "Nothing matches that yet."
                             : (state.connection == .offline
                                 ? "Couldn't reach your agents. No saved work board is available."
                                 : "This work board is empty."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                ForEach(model.groups) { group in
                    Section("\(group.status.label) · \(group.tasks.count)") {
                        ForEach(group.tasks) { task in
                            NavigationLink(destination: RequestDetailView(task: task)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(task.title)
                                        .font(.body)
                                    HStack(spacing: 8) {
                                        Text(NativeHumanCopy.assigneeDisplayName(task.assignee))
                                        if task.tenant != "default" {
                                            Text("Workspace: \(task.tenant)")
                                        }
                                        Text("Added \(HumanTimeFormatter.label(task.createdAt))")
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
            .navigationTitle("Work board")
            .searchable(text: $filters.query, prompt: "Search tasks, people, or agents")
            .refreshable {
                await state.refresh()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: shareSummary(model)) {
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
                        Label("Create task", systemImage: "plus")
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

    private func agentLabel(_ id: String, options: [BoardAgentFilterOption]) -> String {
        options.first { $0.id == id }?.label ?? id.capitalized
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
    let brief: NativeBoardBrief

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
                if !brief.eventsAvailable && brief.needsAttentionCount == 0 && brief.runningTasks.isEmpty {
                    Text("No tasks are stuck, waiting for review, or working right now. Recent activity isn’t available.")
                        .font(.subheadline)
                }
            }

            if brief.eventsAvailable {
                if brief.recentActivity.isEmpty {
                    if !brief.isAllQuiet {
                        Text("No recent changes are available.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Recent activity · \(brief.loadedEventCount) updates available")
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
