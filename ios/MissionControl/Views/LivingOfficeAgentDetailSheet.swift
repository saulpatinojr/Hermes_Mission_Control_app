import SwiftUI

struct LivingOfficeAgentDetailSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let occupant: LivingOfficeOccupant
    let recentWork: AgentRecentWork

    private var displayName: String {
        occupant.card.callsign.map(NativeHumanCopy.agentDisplayName) ?? occupant.card.displayName
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        PixelCharacterView(
                            look: occupant.card.look,
                            size: CGSize(width: 78, height: 96))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(displayName)
                                .font(.title3.bold())
                            Text(LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole))
                                .font(.subheadline)
                            if let team = occupant.card.team {
                                Text(team)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if state.source != .demo {
                                Text("No team is listed.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    DisclosureGroup("Details") {
                        LabeledContent("Role as provided", value: occupant.card.sourceOrRole)
                    }
                }

                Section("Right now") {
                    Label(occupant.state.label, systemImage: "circle.fill")
                    if let task = occupant.representativeTask {
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            Label(task.title, systemImage: "arrow.turn.down.right")
                        }
                    } else {
                        Text("No current task is assigned.")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Task counts") {
                    LabeledContent("Working", value: "\(occupant.counts.running)")
                    LabeledContent("Stuck", value: "\(occupant.counts.blocked)")
                    LabeledContent("Waiting for review", value: "\(occupant.counts.review)")
                    LabeledContent("Ready or waiting", value: "\(occupant.counts.queued)")
                    LabeledContent("Done", value: "\(occupant.counts.done)")
                }

                Section("Unfinished tasks") {
                    if recentWork.openTasks.isEmpty {
                        Text("No unfinished tasks are assigned to this agent.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(recentWork.openTasks) { task in
                            NavigationLink {
                                RequestDetailView(task: task)
                            } label: {
                                taskRow(task)
                            }
                        }
                    }
                }

                Section("Done tasks on this board") {
                    Text("These tasks are marked done on the current board. The times shown are when they were added, not when they were finished.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if recentWork.recentlyDone.isEmpty {
                        Text("No done tasks are listed on this board.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(recentWork.recentlyDone) { task in
                            NavigationLink {
                                RequestDetailView(task: task)
                            } label: {
                                taskRow(task)
                            }
                        }
                    }
                }

                if occupant.card.runCount != nil
                    || occupant.card.doneCount != nil
                    || occupant.card.failedCount != nil {
                    Section("Reported work totals") {
                        if let count = occupant.card.runCount {
                            LabeledContent("Work sessions", value: "\(count)")
                        }
                        if let count = occupant.card.doneCount {
                            LabeledContent("Done", value: "\(count)")
                        }
                        if let count = occupant.card.failedCount {
                            LabeledContent("Failed", value: "\(count)")
                        }
                    }
                }

                if occupant.card.isDemo {
                    Section {
                        Text("This sample agent comes from Demo data.")
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(displayName)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func taskRow(_ task: HermesRequest) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(task.title)
            Text("Added \(HumanTimeFormatter.label(task.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
