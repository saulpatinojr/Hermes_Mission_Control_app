import SwiftUI

/// What happened, one day at a time.
struct HistoryPage: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// How many days back the chosen day is; 0 is today.
    @State private var daysBack = 0
    @State private var isLoadingDay = false
    /// Kept as it was when it started, so a new change doesn't restart it.
    @State private var playing: PlayingReplay?

    private struct PlayingReplay: Identifiable {
        let id = UUID()
        var replay: Replay
    }

    private static let shownDays = 5
    /// A busy board has many small changes; stop asking after this many pages.
    private static let mostPages = 12

    var body: some View {
        let days = HistoryDay.lastDays(Self.shownDays)
        let day = days[min(daysBack, days.count - 1)]
        let model = HistoryPageModel.derive(
            day: day,
            requests: state.requests,
            events: state.boardEvents,
            hasOlderEvents: state.notificationsNextBefore != nil,
            pressure: state.pressureSnapshot)
        ControlRoomPage {
            if let replay = state.replay() {
                ReplayCard(replay: replay) { playing = PlayingReplay(replay: replay) }
            }
            dayPicker(days)
            PageSection(day.title) {
                ScreenCounts(counts: [
                    .init(label: "Finished", value: model.count(.finished), tone: .working),
                    .init(label: "Failed", value: model.count(.failed), tone: .stuck),
                    .init(label: "Got stuck", value: model.count(.stuck), tone: .stuck),
                    .init(label: "For you", value: model.count(.review), tone: .review),
                ])
                .padding(.bottom, 9)
                entries(model)
            }
            if daysBack == 0 { stillToCome }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SearchPage()
                } label: {
                    Label("Search everything", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }
            }
        }
        .refreshable {
            await state.loadBoardEvents(force: true)
            await state.loadPressure(force: true)
            await loadChosenDay()
            state.markNotificationsRead()
        }
        .task(id: state.source) {
            await state.loadBoardEvents()
            await state.loadPressure()
            state.markNotificationsRead()
            await loadChosenDay()
        }
        .fullScreenCover(item: $playing) { playing in
            ReplayView(replay: playing.replay)
                .environmentObject(state)
        }
        .onChange(of: daysBack) { _, _ in
            Task { await loadChosenDay() }
        }
        .onChange(of: state.capabilities.execution.events) { _, _ in
            Task {
                await state.loadBoardEvents()
                state.markNotificationsRead()
                await loadChosenDay()
            }
        }
    }

    private func dayPicker(_ days: [HistoryDay]) -> some View {
        HStack(spacing: 7) {
            ForEach(Array(days.enumerated()), id: \.element.id) { back, day in
                let isOn = back == daysBack
                Button {
                    daysBack = back
                } label: {
                    VStack(spacing: 1) {
                        Text(day.name)
                            .font(.caption.bold())
                            .foregroundStyle(isOn ? ControlRoomColor.panel : ControlRoomColor.secondaryInk)
                        if let number = day.number {
                            Text(number)
                                .font(.callout.bold())
                                .foregroundStyle(isOn ? ControlRoomColor.panel : ControlRoomColor.ink)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(isOn ? ControlRoomColor.ink : ControlRoomColor.panel)
                    .overlay {
                        Rectangle().strokeBorder(ControlRoomColor.outline, lineWidth: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(day.title)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func entries(_ model: HistoryPageModel) -> some View {
        if model.entries.isEmpty {
            PanelText(emptyWords(model), isQuiet: true)
        } else {
            PanelRows(model.entries) { entry in
                NavigationLink {
                    RequestDetailView(
                        requestID: entry.taskID,
                        initialRequest: state.requests.first { $0.id == entry.taskID })
                } label: {
                    HistoryRow(entry: entry)
                }
                .buttonStyle(.plain)
            }
        }
        if !model.isWholeDay, !model.entries.isEmpty || !isLoadingDay {
            Button(isLoadingDay ? "Loading…" : "Load the rest of this day") {
                Task { await loadChosenDay() }
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(isLoadingDay)
        }
    }

    private func emptyWords(_ model: HistoryPageModel) -> String {
        if isLoadingDay || state.isLoadingNotifications { return "Looking up this day…" }
        switch state.notificationsFeed.status {
        case .capabilityOff:
            return "This connection doesn’t share its history. You can check it under Settings."
        case .offline:
            return "Couldn’t reach your computer, and no history has been saved on this device yet."
        case .live, .cached, .demo:
            return daysBack == 0
                ? "Nothing has finished, failed or got stuck today."
                : "Nothing finished, failed or got stuck on this day."
        }
    }

    private var stillToCome: some View {
        let next = state.boardPageModel().nextUp
        return PageSection("Still to come", note: next.isEmpty ? nil : "\(next.count)") {
            if next.isEmpty {
                PanelText("No other task is waiting to start.", isQuiet: true)
            } else {
                PanelRows(Array(next.prefix(5))) { line in
                    NavigationLink {
                        RequestDetailView(task: line.task)
                    } label: {
                        TaskRow(task: line.task, tag: line.tag, words: line.words)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// Older changes come in pages; ask until the whole day is here.
    private func loadChosenDay() async {
        guard !isLoadingDay else { return }
        isLoadingDay = true
        defer { isLoadingDay = false }
        for _ in 0..<Self.mostPages {
            let before = state.notificationsNextBefore
            let oldest = state.boardEvents.compactMap { HumanTimeFormatter.date(from: $0.createdAt) }.min()
            // The replay needs everything since the last look, also yesterday.
            let day = HistoryDay.lastDays(Self.shownDays)[daysBack].start
            let start = daysBack == 0 ? min(day, state.replaySince ?? day) : day
            guard before != nil, !Task.isCancelled, oldest.map({ $0 >= start }) ?? true else { return }
            await state.loadMoreNotifications()
            // The same place again means the page didn't load.
            if state.notificationsNextBefore == before { return }
        }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(spacing: 11) {
            RobotView(
                look: AgentRoster.look(forAssignee: entry.assignee ?? "unassigned"),
                mood: entry.kind.mood,
                cell: 2,
                headOnly: true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    WorkTag(entry.kind.label, tone: entry.kind.tone)
                    Spacer(minLength: 0)
                    Text(HumanTimeFormatter.clock(entry.date))
                        .font(.caption)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                }
                Text(entry.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ControlRoomColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let words = entry.words {
                    Text(words)
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.secondaryInk)
                        .lineLimit(3)
                }
            }
            .multilineTextAlignment(.leading)
            PanelChevron()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

extension HistoryEntry.Kind {
    var tone: WorkTone {
        switch self {
        case .finished: .working
        case .failed, .stuck: .stuck
        case .review: .review
        }
    }

    var mood: RobotMood {
        switch self {
        case .finished: .resting
        case .failed, .stuck: .stuck
        case .review: .looking
        }
    }
}
