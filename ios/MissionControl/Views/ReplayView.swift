import SwiftUI

/// The dark card at the top of History.
struct ReplayCard: View {
    let replay: Replay
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: "play.fill")
                    .font(.title3)
                    .foregroundStyle(ControlRoomColor.outline)
                    .frame(width: 52, height: 52)
                    .background(WorkTone.working.screenColor, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("While you were away")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(replay.summary())
                        .font(.footnote)
                        .foregroundStyle(ControlRoomColor.screenText)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(17)
            .controlRoomScreen()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Office playing the changes one after the other, up to now.
struct ReplayView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    let replay: Replay
    /// 0 is the board before the first change.
    @State private var position = 0
    @State private var isPlaying = true

    private var step: Replay.Step? {
        position == 0 ? nil : replay.steps[position - 1]
    }

    private var isAtEnd: Bool { position >= replay.steps.count }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                screen
                    .padding(14)
                floor
            }
            .background(ControlRoomColor.floor)
            .safeAreaInset(edge: .bottom) { controls }
            .navigationTitle("While you were away")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .task {
            // With VoiceOver the person goes through the changes one by one.
            if isVoiceOverOn { isPlaying = false }
        }
        .task(id: isPlaying) { await play() }
    }

    private var screen: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(clock)
                .font(.title.weight(.heavy))
                .foregroundStyle(.white)
                .monospacedDigit()
            Text(step?.words ?? "The board when you last looked")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ControlRoomColor.screenText)
                .lineLimit(3, reservesSpace: true)
            ProgressView(value: Double(position), total: Double(max(1, replay.steps.count)))
                .tint(WorkTone.working.screenColor)
                .accessibilityHidden(true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlRoomScreen()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(clock). \(step?.words ?? "The board when you last looked")")
        .accessibilityValue("\(position) of \(replay.steps.count)")
        .accessibilityAdjustableAction { direction in
            isPlaying = false
            switch direction {
            case .increment: position = min(replay.steps.count, position + 1)
            case .decrement: position = max(0, position - 1)
            @unknown default: break
            }
        }
    }

    private var clock: String {
        ConnectionWatch.time(step?.date ?? replay.since)
    }

    private var floor: some View {
        let model = office(at: position)
        let occupantID = step?.agent.flatMap { agent in
            // Agents the roster doesn't know carry a mark in front.
            (model.occupant(id: agent) ?? model.occupant(id: "bridge:\(agent)"))?.id
        }
        return ScrollViewReader { proxy in
            ScrollView {
                OfficeFloorView(
                    model: model,
                    isListMode: false,
                    focusedOccupantID: occupantID,
                    focusRecord: { _ in nil },
                    onSelect: { _ in },
                    onNeedsAttention: {},
                    onSelectDocument: { _ in },
                    onShowInTray: {})
                    // It is a recording; the real Office is one tap away.
                    .allowsHitTesting(false)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 24)
            }
            .accessibilityHidden(true)
            .onChange(of: position) { _, _ in
                guard let occupantID else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
                    proxy.scrollTo(occupantID, anchor: .center)
                }
            }
        }
    }

    private var controls: some View {
        PanelButtonRow {
            Button(isAtEnd ? "Play again" : isPlaying ? "Pause" : "Play") {
                if isAtEnd {
                    position = 0
                    isPlaying = false
                    // A new start, also when it was still marked as playing.
                    Task { isPlaying = true }
                } else {
                    isPlaying.toggle()
                }
            }
            .buttonStyle(PanelButtonStyle())
            Button(isAtEnd ? "Done" : "Go to now") {
                if isAtEnd {
                    dismiss()
                } else {
                    isPlaying = false
                    position = replay.steps.count
                }
            }
            .buttonStyle(PanelButtonStyle(isMain: true))
        }
        .padding(14)
        .background(ControlRoomColor.page)
    }

    private func play() async {
        guard isPlaying else { return }
        while position < replay.steps.count {
            try? await Task.sleep(nanoseconds: UInt64(Replay.secondsPerStep * 1_000_000_000))
            guard !Task.isCancelled, isPlaying else { return }
            position += 1
        }
    }

    /// The Office as it was. Documents and history stay out of the picture,
    /// because they are only known as they are now.
    private func office(at position: Int) -> NativeOfficeScreenModel {
        let requests = position == 0 ? replay.start : replay.steps[position - 1].requests
        return NativeOfficeScreenModel.derive(
            roster: AgentRosterScreenModel.derive(agents: state.agents, requests: requests, isDemo: false),
            requests: requests,
            events: [],
            outputs: [],
            eventsLoaded: false,
            outputsLoaded: false,
            outputsAllowed: false,
            isDemo: false)
    }
}
