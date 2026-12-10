import SwiftUI

/// The board: the active environment's task list, grouped by status
/// in canonical column order, with the environment name, connection
/// honesty state (LIVE / CACHED / OFFLINE / DEMO), and identity
/// handshake state in the header. Read-only in increment 1.
struct BoardView: View {
    @EnvironmentObject private var state: AppState
    @State private var writeForm: NativeWriteForm?

    private var grouped: [(status: HermesRequestStatus, tasks: [HermesRequest])] {
        HermesRequestStatus.columnOrder.compactMap { status in
            let tasks = state.requests.filter { $0.status == status }
            return tasks.isEmpty ? nil : (status: status, tasks: tasks)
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
                        Text(state.statusDetail)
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
                            Label("Insights", systemImage: "chart.bar")
                        }
                    }
                }

                if state.requests.isEmpty && state.source != .demo {
                    Section {
                        Text("No tasks to show. Check the bridge connection in Settings, then pull to refresh.")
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
                                        Text(task.assignee)
                                        if task.tenant != "default" {
                                            Text(task.tenant)
                                        }
                                        if !task.createdAt.isEmpty {
                                            Text(task.createdAt)
                                        }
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
            .refreshable {
                await state.refresh()
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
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
}
