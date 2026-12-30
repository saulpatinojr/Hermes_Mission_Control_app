import SwiftUI

/// The newest activity and documents, under the break room.
struct LivingOfficeLatestPanels: View {
    @EnvironmentObject private var state: AppState
    let pulse: LivingOfficePulse
    let documentTitlesByOutputKey: [String: String]
    let onSelectDocument: (HermesOutput) -> Void

    var body: some View {
        documents
        activity
    }

    @ViewBuilder
    private var documents: some View {
        if pulse.outputsLoaded {
            panel("Latest documents") {
                if pulse.recentOutputs.isEmpty {
                    quiet("No documents are available.")
                } else {
                    ForEach(pulse.recentOutputs) { output in
                        Button {
                            onSelectDocument(output)
                        } label: {
                            HStack(spacing: 10) {
                                ControlRoomGlyphView(glyph: .document)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(documentTitlesByOutputKey[
                                        OutputHumanTitle.key(taskID: output.taskId, outputID: output.id)]
                                        ?? OutputHumanTitle.derive(output: output, task: nil, terms: nil))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(ControlRoomColor.ink)
                                    Text(HumanTimeFormatter.label(output.createdAt))
                                        .font(.caption)
                                        .foregroundStyle(ControlRoomColor.secondaryInk)
                                }
                                .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                PanelChevron()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if state.source != .demo && state.outputsFeed.status != .capabilityOff {
            NavigationLink {
                OutputsView()
            } label: {
                panel("Latest documents") {
                    quiet("Open Documents to load the latest.")
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var activity: some View {
        if pulse.eventsLoaded {
            panel("Recent activity") {
                if pulse.recentActivity.isEmpty {
                    quiet("No updates to highlight are available.")
                } else {
                    ForEach(pulse.recentActivity) { item in
                        NavigationLink {
                            RequestDetailView(
                                requestID: item.event.taskId,
                                initialRequest: state.requests.first { $0.id == item.event.taskId })
                        } label: {
                            ActivitySummaryRow(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if state.source != .demo && state.notificationsFeed.status != .capabilityOff {
            NavigationLink {
                NotificationsView()
            } label: {
                panel("Recent activity") {
                    quiet("Open Updates to load recent activity.")
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func quiet(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(ControlRoomColor.secondaryInk)
            .multilineTextAlignment(.leading)
    }

    private func panel<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title)
                .font(.headline)
                .foregroundStyle(ControlRoomColor.ink)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomPanel()
    }
}

/// What happened, to which task, and when.
struct ActivitySummaryRow: View {
    let item: InsightActivity
    var showsMessage = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    WorkTag(item.displayLabel, tone: item.kind.tone)
                    Spacer(minLength: 0)
                    Text(HumanTimeFormatter.label(item.event.createdAt))
                        .font(.caption)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                Text(item.event.taskTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                if showsMessage {
                    Text(item.event.message)
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .lineLimit(3)
                }
            }
            .multilineTextAlignment(.leading)
            PanelChevron()
        }
        .contentShape(Rectangle())
    }
}
