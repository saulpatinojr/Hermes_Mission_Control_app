import Foundation
import SwiftUI

struct LivingOfficePulseCard: View {
    @EnvironmentObject private var state: AppState
    let pulse: LivingOfficePulse
    let documentTitlesByOutputKey: [String: String]
    let onShowTriage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Right now")
                    .font(.title3.bold())
                Spacer()
                if let fetchedAt = state.fetchedAt {
                    Text("Checked \(HumanTimeFormatter.label(fetchedAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Text(NativeHumanCopy.connectionSummary(
                state.connection,
                environmentName: state.activeEnvironmentName,
                eventStreamState: state.eventStreamState))
                .font(.caption)
                .foregroundStyle(.secondary)

            if !pulse.runningTasks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Working now · \(pulse.runningTasks.count) \(pulse.runningTasks.count == 1 ? "task" : "tasks")")
                        .font(.subheadline.bold())
                    ForEach(pulse.runningTasks.prefix(3)) { task in
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            Text(task.assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                 || AgentRoster.canonicalAssignee(task.assignee) == "unassigned"
                                 ? "No one is assigned to “\(task.title)”."
                                 : "\(NativeHumanCopy.assigneeDisplayName(task.assignee)) is working on “\(task.title)”.")
                                .font(.caption)
                        }
                    }
                    if pulse.runningTasks.count > 3 {
                            Text("And \(pulse.runningTasks.count - 3) more tasks are working.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !pulse.waitingTasks.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Button(action: onShowTriage) {
                        Label(
                            "Needs your attention · \(pulse.waitingTasks.count) \(pulse.waitingTasks.count == 1 ? "task" : "tasks")",
                            systemImage: "hand.raised.fill")
                            .font(.subheadline.bold())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the list of tasks waiting on you.")
                    ForEach(pulse.waitingTasks.prefix(3)) { task in
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            Text(waitingCopy(for: task))
                                .font(.caption)
                        }
                    }
                    if pulse.waitingTasks.count > 3 {
                    Text("And \(pulse.waitingTasks.count - 3) more tasks need attention.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if pulse.unassignedActiveCount > 0 {
                Label(
                    "\(pulse.unassignedActiveCount) \(pulse.unassignedActiveCount == 1 ? "task has" : "tasks have") nobody assigned yet.",
                    systemImage: "person.crop.circle.badge.questionmark")
                    .font(.caption)
            }

            if pulse.isCurrentWorkQuiet {
                Label("The office is quiet right now.", systemImage: "moon.zzz")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            activitySection
            outputSection
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            state.source == .demo
                ? Color.orange.opacity(0.10)
                : Color.accentColor.opacity(0.09),
            in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var activitySection: some View {
        if pulse.eventsLoaded {
            VStack(alignment: .leading, spacing: 5) {
                Text("Recent activity")
                    .font(.subheadline.bold())
                if pulse.recentActivity.isEmpty {
                    Text("No updates to highlight are available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pulse.recentActivity) { item in
                        NavigationLink {
                            RequestDetailView(
                                requestID: item.event.taskId,
                                initialRequest: state.requests.first { $0.id == item.event.taskId })
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(item.displayLabel)
                                    .font(.caption.bold())
                                Text("“\(item.event.taskTitle)”")
                                    .font(.caption)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Text(HumanTimeFormatter.label(item.event.createdAt))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        } else if state.source != .demo && state.notificationsFeed.status != .capabilityOff {
            NavigationLink {
                NotificationsView()
            } label: {
                Label("Open Updates to load recent activity", systemImage: "bell")
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var outputSection: some View {
        if pulse.outputsLoaded {
            VStack(alignment: .leading, spacing: 5) {
                Text("Recent documents")
                    .font(.subheadline.bold())
                if pulse.recentOutputs.isEmpty {
                    Text("No documents are available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pulse.recentOutputs) { output in
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text")
                                .foregroundStyle(.secondary)
                            Text(documentTitlesByOutputKey[
                                OutputHumanTitle.key(taskID: output.taskId, outputID: output.id)]
                                ?? OutputHumanTitle.derive(output: output, task: nil, terms: nil))
                                .font(.caption)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(HumanTimeFormatter.label(output.createdAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else if state.source != .demo && state.outputsFeed.status != .capabilityOff {
            NavigationLink {
                OutputsView()
            } label: {
                Label("Open Documents to load the latest", systemImage: "doc.text")
                    .font(.caption)
            }
        }
    }

    private func waitingCopy(for task: HermesRequest) -> String {
        if pulse.approvalRequiredTaskIDs.contains(task.id) {
            return "“\(task.title)” needs your approval."
        }
        if task.status == .review {
            return "“\(task.title)” is waiting for review."
        }
        return "“\(task.title)” is stuck."
    }
}
