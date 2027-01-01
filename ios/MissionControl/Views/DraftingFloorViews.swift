import SwiftUI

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
        .controlRoomPanel()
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
