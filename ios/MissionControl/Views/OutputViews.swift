import SwiftUI

struct OutputPlainSummaryCard: View {
    let summary: OutputDocumentSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick summary")
                .font(.subheadline.bold())
            summaryRow("What this is", summary.whatThisIs)
            summaryRow("What the agent did", summary.whatAgentDid)
            summaryRow("What it means", summary.whatItMeans)
            summaryRow("Needs you?", summary.needsYou)
            if let note = summary.documentNeedsYouNote {
                summaryRow("The document says", note)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.bold())
            Text(value)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A named feed in a list: its name and status share the first line, and the
/// message under them starts at the name's edge, whatever its length. Rows
/// stacked in one section therefore line up.
struct FeedStatusRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let name: String
    let feed: NativeFeedState

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if dynamicTypeSize.isAccessibilitySize {
                nameText
                statusText
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    nameText
                    Spacer(minLength: 0)
                    statusText
                }
            }
            Text(NativeHumanCopy.feedExplanation(feed.status))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let fetchedAt = feed.fetchedAt {
                Text("Checked \(HumanTimeFormatter.label(fetchedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var nameText: some View {
        Text(name)
            .font(.headline)
    }

    private var statusText: some View {
        WorkTag(
            NativeHumanCopy.sentenceCase(NativeHumanCopy.feedStatusLabel(feed.status)),
            color: feed.status.controlRoomColor)
    }
}
