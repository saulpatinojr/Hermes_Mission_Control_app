import SwiftUI

struct DraftingFloorTriageSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    private var eventsLoaded: Bool {
        state.source != .demo
            && (state.notificationsFeed.status == .live || state.notificationsFeed.status == .cached)
    }

    private var items: [DraftingFloorTriageItem] {
        var details: [String: HermesTaskDetail] = [:]
        for (taskID, detailState) in state.taskDetailStates {
            if let detail = detailState.detail { details[taskID] = detail }
        }
        return DraftingFloorTriage.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded,
            taskDetails: details).items
    }

    var body: some View {
        NavigationStack {
            List {
                if state.source == .demo {
                    Section {
                        Label("Demo data — not your real board.", systemImage: "sparkles")
                            .font(.caption.bold())
                            .foregroundStyle(.primary)
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView(
                        "Nothing needs your attention",
                        systemImage: "checkmark.circle",
                        description: Text("There’s nothing in the information loaded so far that needs your attention."))
                } else {
                    ForEach(items) { item in
                        Section(item.kind.label) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.task.title)
                                    .font(.headline)
                                Text("\(NativeHumanCopy.assigneeDisplayName(item.task.assignee)) · \(item.task.status.label)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                if let timestamp = item.timestampLabel {
                                    Text(timestamp)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.reason ?? "No explanation was included in the information we have.")
                                    .font(.callout)
                                DraftingFloorTriageActions(item: item)
                                    .environmentObject(state)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("Waiting on you")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct DraftingFloorTriageActions: View {
    @EnvironmentObject private var state: AppState
    let item: DraftingFloorTriageItem
    @State private var writeForm: NativeWriteForm?

    private var hasUnavailableWrite: Bool {
        item.actions.contains { action in
            guard let nativeAction = nativeAction(for: action) else { return false }
            return !state.canWrite(nativeAction)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(item.actions, id: \.self) { action in
                actionView(action)
            }
            if hasUnavailableWrite {
                Text(state.writeReadinessMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $writeForm) { form in
            TaskWriteFormView(form: form)
                .environmentObject(state)
        }
    }

    @ViewBuilder
    private func actionView(_ action: DraftingFloorTriageAction) -> some View {
        switch action {
        case .open:
            NavigationLink {
                RequestDetailView(task: item.task)
                    .environmentObject(state)
            } label: {
                Label("Open task", systemImage: "arrow.up.right.square")
            }
        case .approveAndResume, .comment, .reassign:
            if let kind = formKind(for: action),
               let nativeAction = nativeAction(for: action),
               state.canWrite(nativeAction) {
                Button {
                    guard state.canWrite(nativeAction),
                          let environment = state.activeEnvironment else { return }
                    state.clearWriteFeedback()
                    writeForm = NativeWriteForm(
                        kind: kind,
                        task: item.task,
                        environmentID: environment.id,
                        environmentName: environment.name)
                } label: {
                    Label(action.label, systemImage: "pencil")
                }
                .disabled(!state.canWrite(nativeAction) || state.isWriting || state.isRefreshing)
            }
        }
    }

    private func nativeAction(for action: DraftingFloorTriageAction) -> NativeWriteAction? {
        switch action {
        case .approveAndResume: .approveAndResume
        case .comment: .comment
        case .reassign: .reassign
        case .open: nil
        }
    }

    private func formKind(for action: DraftingFloorTriageAction) -> NativeWriteFormKind? {
        switch action {
        case .approveAndResume: .approveAndResume
        case .comment: .comment
        case .reassign: .reassign
        case .open: nil
        }
    }
}

struct DraftingFloorInTraySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var state: AppState
    let tasks: [HermesRequest]

    var body: some View {
        NavigationStack {
            List {
                if state.source == .demo {
                    Section {
                        Label("Demo data — not your real board.", systemImage: "sparkles")
                            .font(.caption.bold())
                            .foregroundStyle(.primary)
                    }
                }
                ForEach(tasks) { task in
                    NavigationLink {
                        RequestDetailView(task: task)
                            .environmentObject(state)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(task.title)
                        Text("\(task.status.label) · Added \(HumanTimeFormatter.label(task.createdAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Work without an agent")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct DraftingFloorFocusCard: View {
    @EnvironmentObject private var state: AppState
    let task: HermesRequest?
    let links: DraftingFloorLinks
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Focused task")
                    .font(.headline)
                Spacer()
                Button("Clear focus", action: onClear)
                    .font(.caption)
            }

            if let task {
                if links.isLoaded {
                    if links.parents.isEmpty && links.children.isEmpty {
                        linkedTask(task, label: "This task")
                        Text("No related tasks were included in the task details.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(links.parents) { link in
                            linkRow(link, label: "Parent")
                            StaticLinkConnector()
                        }
                        linkedTask(task, label: "This task")
                        ForEach(links.children) { link in
                            StaticLinkConnector()
                            linkRow(link, label: "Child")
                        }
                    }
                } else {
                    Text("Related tasks appear after the task details load.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        linkedTask(task, label: "Open this task")
                }
            } else {
                Text("This agent has no current task to connect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func linkedTask(_ linkedTask: HermesRequest, label: String) -> some View {
        NavigationLink {
            RequestDetailView(task: linkedTask)
                .environmentObject(state)
        } label: {
            HStack {
                Text(label)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(linkedTask.title)
                    .lineLimit(2)
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func linkRow(_ link: DraftingFloorLink, label: String) -> some View {
        if let linked = link.task {
            linkedTask(linked, label: label)
        } else if let unresolvedLabel = link.unresolvedLabel {
            Label(
                unresolvedLabel,
                systemImage: label == "Parent" ? "arrow.turn.up.left" : "arrow.turn.down.right")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct StaticLinkConnector: View {
    var body: some View {
        HStack(spacing: 5) {
            Rectangle()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 1, height: 12)
            Image(systemName: "arrow.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 22)
        .accessibilityHidden(true)
    }
}
