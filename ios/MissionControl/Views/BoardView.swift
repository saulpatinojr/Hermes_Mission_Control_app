import SwiftUI

/// The board: the active environment's task list, grouped by status
/// in canonical column order, with the environment name, connection
/// honesty state (LIVE / CACHED / OFFLINE / DEMO), and identity
/// handshake state in the header. Read-only in increment 1.
struct BoardView: View {
    @EnvironmentObject private var state: AppState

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
                                .background(Capsule().fill(badgeColor))
                                .foregroundStyle(Color.white)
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
            .navigationTitle("Mission Control")
            .refreshable {
                await state.refresh()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isRefreshing)
                }
            }
        }
    }

    private var badgeColor: Color {
        switch state.connection {
        case .live: return .green
        case .cached: return .orange
        case .offline: return .red
        case .simulated: return .gray
        }
    }
}
