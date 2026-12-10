import SwiftUI

struct LivingOfficeAgentDetailSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let occupant: LivingOfficeOccupant

    private var displayName: String {
        occupant.card.callsign.map(NativeHumanCopy.agentDisplayName) ?? occupant.card.displayName
    }

    private var recentWork: AgentRecentWork {
        AgentRecentWork.derive(
            profileName: occupant.card.callsign ?? occupant.card.displayName,
            requests: state.requests)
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
                                Text("No roster team is recorded.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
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
                    LabeledContent("Running", value: "\(occupant.counts.running)")
                    LabeledContent("Blocked", value: "\(occupant.counts.blocked)")
                    LabeledContent("Review", value: "\(occupant.counts.review)")
                    LabeledContent("Queued", value: "\(occupant.counts.queued)")
                    LabeledContent("Done in board", value: "\(occupant.counts.done)")
                }

                Section("Open tasks") {
                    if recentWork.openTasks.isEmpty {
                        Text("No open tasks are assigned to this profile.")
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

                Section("Done tasks · board snapshot") {
                    Text("These tasks are marked done in the loaded board. The times shown are when they were created.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if recentWork.recentlyDone.isEmpty {
                        Text("No done tasks are in this board snapshot.")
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
                    Section("Reported run totals") {
                        if let count = occupant.card.runCount {
                            LabeledContent("Runs", value: "\(count)")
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
            Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
