import SwiftUI

struct RecordedActivityView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var sliderPosition = 1.0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("This is what was recorded, in order. Task details are as the agent connection last saw them, not necessarily as they were at that moment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if state.source == .demo {
                    Section {
                        Text("Demo data doesn't include recorded activity.")
                            .foregroundStyle(.secondary)
                    }
                } else if let message = state.recordedActivityMessage {
                    Section {
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if state.recordedActivityLoadState == .loading,
                   state.recordedActivityWindow == nil {
                    Section {
                        ProgressView("Loading recorded activity…")
                    }
                }

                if state.source != .demo, let window = state.recordedActivityWindow {
                    activitySections(window)
                } else if state.source != .demo, state.recordedActivityLoadState == .unsupported {
                    Section {
                        Text("This connection doesn’t provide recent activity.")
                            .foregroundStyle(.secondary)
                    }
                } else if state.source != .demo, state.recordedActivityLoadState == .unauthorized {
                    Section {
                        Text("Check this agent connection before trying again.")
                            .foregroundStyle(.secondary)
                    }
                } else if state.source != .demo
                            && (state.recordedActivityLoadState == .failed
                                || state.recordedActivityLoadState == .unavailable) {
                    Section {
                        Button("Try again") {
                            Task { await state.loadRecordedActivityWindow() }
                        }
                    }
                }
            }
            .navigationTitle("Look back at activity")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await state.loadRecordedActivityWindow()
                            sliderPosition = 1
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(
                        state.recordedActivityLoadState == .loading
                            || state.recordedActivitySupport == .unsupported
                            || state.source == .demo)
                    .accessibilityLabel("Refresh recent activity")
                }
            }
            .task {
                guard state.source != .demo else { return }
                await state.loadRecordedActivityWindow()
                sliderPosition = 1
            }
            .onDisappear {
                state.cancelRecordedActivityWindowLoad()
            }
        }
    }

    @ViewBuilder
    private func activitySections(_ window: RecordedActivityWindow) -> some View {
        if window.records.isEmpty {
            Section {
                Text("No recent activity is available to look back on.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Look back at available activity") {
                Slider(value: $sliderPosition, in: 0...1)
                    .accessibilityLabel("Activity position")
                    .accessibilityValue(accessibilityValue(for: window))
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        ForEach(window.worthyMoments) { moment in
                            Capsule()
                                .fill(Color.accentColor)
                                .frame(width: 3, height: 7)
                                .position(
                                    x: geometry.size.width * window.fraction(for: moment.record.seq),
                                    y: 3.5)
                        }
                    }
                }
                .frame(height: 7)
                .accessibilityHidden(true)

                if let moment = window.moment(at: sliderPosition) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(moment.label)
                            .font(.headline)
                        Text(moment.taskTitle)
                            .font(.subheadline)
                        Text(moment.timeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    Text("No activity details were recorded by this point.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Task details last seen by this point") {
                let tasks = window.lastRecordedTasks(at: sliderPosition)
                if tasks.isEmpty {
                    Text("No task details were included by this point.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tasks) { task in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(task.title ?? "Task details weren't included.")
                                .font(.subheadline.bold())
                            HStack(spacing: 8) {
                                if let status = task.statusLabel {
                                    Text(status)
                                }
                                if let assignee = task.assigneeLabel {
                                    Text(assignee)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !window.moments.isEmpty {
                Section("Notable updates") {
                    ForEach(window.moments) { moment in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(moment.label)
                                    .font(.subheadline.bold())
                                Spacer()
                                Text(moment.timeLabel)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(moment.taskTitle)
                                .font(.caption)
                        }
                    }
                }
            }
        }
    }

    private func accessibilityValue(for window: RecordedActivityWindow) -> String {
        guard let moment = window.moment(at: sliderPosition) else {
            return "No recorded moments"
        }
        return "\(moment.label), \(moment.taskTitle), \(moment.timeLabel)"
    }
}
