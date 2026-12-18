import SwiftUI

struct NativeWorkloadCard: View {
    @EnvironmentObject private var state: AppState
    let workload: NativeWorkloadSnapshot
    let pressure: NativePressureSnapshot?
    let pressureState: NativePressureLoadState
    let onSelectCounter: (WorkloadCounter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("How busy things are")
                    .font(.title3.bold())
                Spacer()
                Text(workload.level.label)
                    .font(.caption.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(levelTint.opacity(0.14), in: Capsule())
            }

            ForEach(workload.counters) { item in
                if let count = item.count {
                    Button {
                        onSelectCounter(item.counter)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.counter.label)
                                .font(.subheadline)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Text("\(count)")
                                .font(.subheadline.bold())
                                .monospacedDigit()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the matching task list.")
                }
            }

            if pressureState != .unsupported {
                pressureSection
            }

            Text("Based on board counts only. This does not measure computer activity.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    @ViewBuilder
    private var pressureSection: some View {
        switch pressureState {
        case .idle, .unsupported:
            EmptyView()
        case .loading:
            ProgressView("Loading recent activity…")
                .font(.caption)
        case .unauthorized:
            Text("This connection didn’t allow these activity details. Check its settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed:
            Text("Couldn't load the extra activity details.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .loaded:
            if let pressure {
                DisclosureGroup("More activity details") {
                    VStack(alignment: .leading, spacing: 9) {
                        if let asOf = pressure.asOf,
                           HumanTimeFormatter.date(from: asOf) != nil {
                            Text("Activity last reported \(HumanTimeFormatter.label(asOf))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let absentReason = pressure.basis?.absentReason {
                            Text(OutputProvenanceText.humanize(absentReason))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        pressureTaskDetails(pressure)
                        pressureAgentDetails(pressure)
                        Text("Based on recorded board activity only. This does not measure computer activity.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
                .font(.subheadline.bold())
            }
        }
    }

    @ViewBuilder
    private func pressureTaskDetails(_ pressure: NativePressureSnapshot) -> some View {
        if let tasks = pressure.tasks {
            ForEach(Array(tasks.enumerated()), id: \.offset) { entry in
                let item = entry.element
                if let taskID = item.taskID,
                   let request = state.requests.first(where: { $0.id == taskID }) {
                    pressureTaskRow(item, request: request)
                }
            }
        }
    }

    @ViewBuilder
    private func pressureAgentDetails(_ pressure: NativePressureSnapshot) -> some View {
        if let agents = pressure.agents {
            ForEach(Array(agents.enumerated()), id: \.offset) { entry in
                let agent = entry.element
                let lines = pressureAgentLines(agent)
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        if let profile = agent.profile {
                            Text("Agent · \(NativeHumanCopy.assigneeDisplayName(profile))")
                                .font(.caption.bold())
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { entry in
                            let line = entry.element
                            Text(line)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
    }

    private func pressureTaskRow(
        _ item: NativePressureTask,
        request: HermesRequest
    ) -> some View {
        let lines = pressureTaskLines(item)
        return VStack(alignment: .leading, spacing: 3) {
            Text(request.title)
                .font(.caption.bold())
            Text("Current board status: \(request.status.label)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if item.reconstructionMatches == false {
                Text("The board status is the one shown here.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(lines.enumerated()), id: \.offset) { entry in
                let line = entry.element
                Text(line)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func pressureTaskLines(_ item: NativePressureTask) -> [String] {
        var lines: [String] = []
        if let value = item.respawns { lines.append("Additional work starts: \(value)") }
        if let value = item.consecutiveFailures { lines.append("Failures in a row: \(value)") }
        if let value = item.blockRecurrences { lines.append("Times marked stuck again: \(value)") }
        if let value = item.runs { lines.append("Work sessions recorded: \(value)") }
        if let value = item.currentStateSeconds {
            lines.append("In the current state for \(NativeDurationFormatter.label(value))")
        } else if let date = item.currentStateSince,
                  HumanTimeFormatter.date(from: date) != nil {
            lines.append("Marked this way since \(HumanTimeFormatter.label(date))")
        }
        if let intervals = item.timeInStateSeconds {
            for key in intervals.keys.sorted() {
                guard let value = intervals[key] else { continue }
                let stateName = key == "unknown"
                    ? "an unreported status"
                    : (HermesRequestStatus(rawValue: key)?.label.lowercased()
                       ?? OutputProvenanceText.humanize(key).lowercased())
                switch value {
                case .seconds(let seconds):
                    lines.append("Time marked \(stateName): \(NativeDurationFormatter.label(seconds))")
                case .unknown:
                    lines.append("Time marked \(stateName): not reported")
                }
            }
        }
        if let activeRun = item.activeRun {
            if let age = activeRun.heartbeatAgeSeconds {
                lines.append("Last agent check-in \(NativeDurationFormatter.label(age)) ago")
            } else if let timestamp = activeRun.lastHeartbeatAt,
                      HumanTimeFormatter.date(from: timestamp) != nil {
                lines.append("Last agent check-in \(HumanTimeFormatter.label(timestamp))")
            } else {
                lines.append("Time since agent check-in: not reported")
            }
        }
        lines.append(contentsOf: labeledCounts(item.eventCounts, title: "Activity records"))
        lines.append(contentsOf: labeledCounts(item.runOutcomes, title: "Work results"))
        return lines
    }

    private func pressureAgentLines(_ agent: NativePressureAgent) -> [String] {
        var lines: [String] = []
        if let value = agent.runs { lines.append("Work sessions: \(value)") }
        if let value = agent.activeRuns { lines.append("Work sessions underway: \(value)") }
        if let value = agent.assignedOpenTasks { lines.append("Assigned tasks not done: \(value)") }
        lines.append(contentsOf: labeledCounts(agent.eventCounts, title: "Activity records"))
        lines.append(contentsOf: labeledCounts(agent.runOutcomes, title: "Work results"))
        return lines
    }

    private func labeledCounts(_ counts: [String: Int]?, title: String) -> [String] {
        guard let counts else { return [] }
        return counts.keys.sorted().compactMap { key in
            guard let value = counts[key] else { return nil }
            return "\(title) · \(OutputProvenanceText.humanize(key)): \(value)"
        }
    }

    private var levelTint: Color {
        switch workload.level {
        case .quiet, .steady: .green
        case .pilingUp: .orange
        case .needsYou: .red
        }
    }
}

struct WorkloadTaskListSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let counter: WorkloadCounter

    private var eventsLoaded: Bool {
        state.source != .demo
            && (state.notificationsFeed.status == .live || state.notificationsFeed.status == .cached)
    }

    private var tasks: [HermesRequest] {
        let snapshot = NativeWorkloadSnapshot.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded)
        return snapshot.counter(counter)?.tasks ?? []
    }

    var body: some View {
        NavigationStack {
            List {
                if tasks.isEmpty {
                    Text("No tasks are in this group.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tasks) { task in
                        NavigationLink {
                            RequestDetailView(task: task)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title)
                                    .font(.headline)
                                Text("\(task.status.label) · \(NativeHumanCopy.assigneeDisplayName(task.assignee))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(counter.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct OfficeDocumentMarkerList: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let outputs: [HermesOutput]
    let remainingCount: Int
    let onSelect: (HermesOutput) -> Void
    var documentTitlesByOutputKey: [String: String] = [:]
    var reserveDeskSlots = false

    @ViewBuilder
    var body: some View {
        if reserveDeskSlots {
            VStack(alignment: .leading, spacing: 5) {
                if !outputs.isEmpty || remainingCount > 0 {
                    Text(title)
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .lineLimit(1, reservesSpace: true)
                } else {
                    Text("Documents")
                        .font(.caption.bold())
                        .lineLimit(1, reservesSpace: true)
                        .hidden()
                        .accessibilityHidden(true)
                }

                ForEach(0..<OfficeDocumentPlacement.defaultLimitPerDesk, id: \.self) { index in
                    if outputs.indices.contains(index) {
                        documentRow(outputs[index])
                    } else {
                        Text("Document")
                            .font(.caption)
                            .lineLimit(1, reservesSpace: true)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }

                if remainingCount > 0 {
                    Text("+\(remainingCount) more")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1, reservesSpace: true)
                } else {
                    Text("+N more")
                        .font(.caption2)
                        .lineLimit(1, reservesSpace: true)
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if !outputs.isEmpty || remainingCount > 0 {
            VStack(alignment: .leading, spacing: 5) {
                if !title.isEmpty {
                    Text(title)
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(outputs.enumerated()), id: \.offset) { entry in
                    documentRow(entry.element)
                }
                if remainingCount > 0 {
                    Text("+\(remainingCount) more")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func documentRow(_ output: HermesOutput) -> some View {
        Button {
            onSelect(output)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .accessibilityHidden(true)
                Text(documentTitle(output))
                    .nativeReservedLineLimit(1, dynamicTypeSize: dynamicTypeSize)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(.caption)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Document: \(documentTitle(output))")
    }

    private func documentTitle(_ output: HermesOutput) -> String {
        documentTitlesByOutputKey[
            OutputHumanTitle.key(taskID: output.taskId, outputID: output.id)]
            ?? OutputHumanTitle.derive(output: output, task: nil, terms: nil)
    }
}
