import SwiftUI

/// The Office when nothing runs and nothing waits for the person: what got
/// finished today stands on the shelf, and what can start next is ready.
struct QuietOffice: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let finished: [BoardLine]
    let next: [BoardLine]
    let resting: [LivingOfficeOccupant]
    let onSelect: (LivingOfficeOccupant) -> Void
    let onHandOver: () -> Void

    /// As many things as fit on the shelf.
    private static let shelfPlaces = 5

    /// One thing for each agent that finished something, newest first.
    static func shelf(_ finished: [BoardLine]) -> [String] {
        var seen = Set<String>()
        return finished
            .filter { !$0.task.isUnassigned }
            .map { AgentRoster.canonicalAssignee($0.task.assignee) }
            .filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            PageSection("On the shelf today", note: "\(finished.count) finished") {
                if let last = finished.first {
                    VStack(spacing: 0) {
                        let shelf = Array(Self.shelf(finished).prefix(Self.shelfPlaces))
                        if !shelf.isEmpty {
                            HStack(alignment: .bottom, spacing: 0) {
                                ForEach(shelf, id: \.self) { agent in
                                    PixelArtView(art: AgentRoster.look(forAssignee: agent).art.deskItem, cell: 3)
                                        .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .accessibilityHidden(true)
                            Rectangle()
                                .fill(ControlRoomColor.deskTop)
                                .frame(height: 9)
                                .overlay(alignment: .top) {
                                    Rectangle().fill(ControlRoomColor.outline).frame(height: 3)
                                }
                                .accessibilityHidden(true)
                        }
                        link(last)
                    }
                    .controlRoomPanel()
                } else {
                    PanelText("Nothing has been finished yet today.", isQuiet: true)
                }
            }
            PageSection("Ready to start", note: next.count == 1 ? "1 task" : "\(next.count) tasks") {
                if next.isEmpty {
                    PanelText("Nothing is lined up.", isQuiet: true)
                } else {
                    PanelRows(next) { link($0) }
                }
            }
            Button("Hand over a task", action: onHandOver)
                .buttonStyle(PanelButtonStyle(isMain: true))
            if !resting.isEmpty {
                PageSection("Break room", note: "\(resting.count) resting") {
                    BreakRoomGrid(occupants: resting, isDimmed: { _ in false }, onSelect: onSelect)
                }
            }
        }
    }

    private func link(_ line: BoardLine) -> some View {
        NavigationLink {
            RequestDetailView(task: line.task)
        } label: {
            TaskRow(task: line.task, tag: line.tag, words: line.words)
        }
        .buttonStyle(.plain)
    }
}
