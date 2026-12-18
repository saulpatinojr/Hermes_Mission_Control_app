import SwiftUI

struct PlanSimulationView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var simulation: PlanSimulation

    init(requests: [HermesRequest], events: [HermesBoardEvent], eventsLoaded: Bool) {
        _simulation = State(initialValue: PlanSimulation(
            requests: requests,
            events: events,
            eventsLoaded: eventsLoaded))
    }

    private var workload: NativeWorkloadSnapshot {
        simulation.workload()
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("What-if only — nothing on the real board has changed.")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .padding(.horizontal)
                    .background(Color.orange.opacity(0.14))

                Form {
                    levelSection
                    countsSection
                    hypotheticalChangesSection
                    Section {
                        Text("These counts use the same board rules as the Office. They include only the tasks and activity loaded when you opened this what-if.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Try a what-if")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Discard what-if", role: .destructive) {
                        simulation.discard()
                        dismiss()
                    }
                }
            }
            .onChange(of: state.source) { _, _ in
                simulation.discard()
                dismiss()
            }
        }
    }

    private var levelSection: some View {
        Section("How busy things are") {
            Text(workload.level.label)
                .font(.headline)
        }
    }

    private var countsSection: some View {
        Section("Counts using this what-if") {
            ForEach(workload.counters) { counter in
                if let count = counter.count {
                    HStack {
                        Text(counter.counter.label)
                        Spacer()
                        Text("\(count)")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var hypotheticalChangesSection: some View {
        Section("What you can try") {
            if simulation.requests.isEmpty {
                Text("There are no loaded tasks to change here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(simulation.requests) { request in
                    taskEditor(request)
                }
            }
        }
    }

    private func taskEditor(_ request: HermesRequest) -> some View {
        DisclosureGroup(request.title) {
            Picker(
                "Task status in this what-if",
                selection: statusBinding(for: request.id)
            ) {
                ForEach(HermesRequestStatus.allCases, id: \.self) { status in
                    Text(status.label).tag(status)
                }
            }
            .pickerStyle(.menu)

            TextField(
                "Assigned to in this what-if",
                text: assigneeBinding(for: request.id))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func statusBinding(for taskID: String) -> Binding<HermesRequestStatus> {
        Binding(
            get: { simulation.requests.first(where: { $0.id == taskID })?.status ?? .todo },
            set: { simulation.setStatus(taskID: taskID, to: $0) })
    }

    private func assigneeBinding(for taskID: String) -> Binding<String> {
        Binding(
            get: { simulation.requests.first(where: { $0.id == taskID })?.assignee ?? "" },
            set: { simulation.reassign(taskID: taskID, to: $0) })
    }
}
