import SwiftUI
import UIKit

/// Is it running, since when, and what was interrupted before.
struct ConnectionPage: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        let model = state.connectionPageModel()
        let interruptions = state.connectionWatch.interruptions
        ControlRoomPage {
            HStack(spacing: 14) {
                RobotView(
                    look: AgentRoster.look(forAssignee: "cap"),
                    mood: model.isGood || state.source == .demo ? .awake : .stuck,
                    cell: 2.6)
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.title)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                    Text(model.words)
                        .font(.subheadline)
                        .foregroundStyle(ControlRoomColor.screenText)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(18)
            .controlRoomScreen()
            .accessibilityElement(children: .combine)

            if state.source != .demo {
                if !model.isGood {
                    tryNow
                }
                PageSection("What we can see") {
                    PanelRows(model.rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(ControlRoomColor.ink)
                                Text(row.words)
                                    .font(.footnote)
                                    .foregroundStyle(ControlRoomColor.secondaryInk)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            WorkTag(row.tag, tone: tone(row.tone))
                                .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .accessibilityElement(children: .combine)
                    }
                }
                PageSection("Interruptions \(DeviceWord.inSentence) saw") {
                    if interruptions.isEmpty {
                        PanelText("None yet. They are written down here while the app is open.", isQuiet: true)
                    } else {
                        PanelRows(interruptions) { interruption in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(interruption.backBy == nil
                                     ? interruption.trouble.nowTitle(on: DeviceWord.this)
                                     : interruption.trouble.pastTitle(on: DeviceWord.this))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(ControlRoomColor.ink)
                                Text(interruption.words())
                                    .font(.footnote)
                                    .foregroundStyle(ControlRoomColor.secondaryInk)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
        .navigationTitle("Connection")
        .toolbar {
            if state.source != .demo {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await state.refresh() }
                    } label: {
                        Label("Check now", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(state.isRefreshing)
                }
            }
        }
        .refreshable { await state.refresh() }
        .task { await state.refreshPushPermissionState() }
    }

    private var tryNow: some View {
        Button(state.isRefreshing ? "Trying…" : "Try now") {
            Task { await state.refresh() }
        }
        .buttonStyle(PanelButtonStyle(isMain: true))
        .disabled(state.isRefreshing)
    }

    private func tone(_ tone: ConnectionPageModel.Row.Tone) -> WorkTone {
        switch tone {
        case .good: .working
        case .trouble: .stuck
        case .quiet: .quiet
        }
    }
}

/// The connection page on its own, opened from the tag at the top.
struct ConnectionSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ConnectionPage()
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
    }
}

/// Shown above a page while the board can't be reached.
struct DisconnectedStrip: View {
    @EnvironmentObject private var state: AppState
    @State private var isShowingConnection = false
    let trouble: ConnectionTrouble

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trouble.nowTitle(on: DeviceWord.this))
                .font(.headline)
                .foregroundStyle(ControlRoomColor.ink)
            Text(words)
                .font(.footnote)
                .foregroundStyle(ControlRoomColor.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            PanelButtonRow {
                Button(state.isRefreshing ? "Trying…" : "Try now") {
                    Task { await state.refresh() }
                }
                .buttonStyle(PanelButtonStyle(isMain: true))
                .disabled(state.isRefreshing)
                Button("See what we know") { isShowingConnection = true }
                    .buttonStyle(PanelButtonStyle())
            }
            .padding(.top, 7)
            if state.eventStreamState == .reconnecting {
                Text("Trying again by itself.")
                    .font(.footnote)
                    .foregroundStyle(ControlRoomColor.secondaryInk)
                    .padding(.top, 4)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ControlRoomColor.noticeFill, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(ControlRoomColor.noticeLine, lineWidth: 1)
        }
        .sheet(isPresented: $isShowingConnection) {
            ConnectionSheet().environmentObject(state)
        }
    }

    private var words: String {
        let board = HumanTimeFormatter.date(from: state.fetchedAt).map {
            "This is the board from \(HumanTimeFormatter.moment($0))."
        }
        return [board, trouble.hint].compactMap { $0 }.joined(separator: " ")
    }
}

/// "This phone" on an iPhone, "This iPad" on an iPad.
@MainActor
enum DeviceWord {
    static var this: String {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: "This phone"
        case .pad: "This iPad"
        default: "This device"
        }
    }

    static var inSentence: String { "t" + this.dropFirst() }
}
