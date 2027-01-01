import SwiftUI

/// The app shell keeps the active source visible above every destination.
struct RootView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedDestination: RootDestination? = .board
    @State private var presentedPushDestination: NativePushTapDestination?

    var body: some View {
        VStack(spacing: 0) {
            RootStatusHeader()
            if RootShellMode.select(for: horizontalSizeClass) == .regular {
                regularShell
            } else {
                compactShell
            }
        }
        .onChange(of: state.pendingPushDestination?.id) { _, newID in
            guard newID != nil else { return }
            presentPendingPushDestination()
        }
        .task { presentPendingPushDestination() }
        .task(id: scenePhase) { state.noteLook(isLooking: scenePhase == .active, hasLeft: scenePhase == .background) }
        .sheet(item: $presentedPushDestination) { destination in
            pushDestinationView(destination)
        }
    }

    @ViewBuilder
    private func pushDestinationView(_ destination: NativePushTapDestination) -> some View {
        let route = NativePushTapRoute.resolve(
            taskID: destination.taskID,
            agentID: destination.agentID,
            isDemo: state.source == .demo)
        switch route {
        case .task(let taskID):
            NavigationStack {
                RequestDetailView(
                    requestID: taskID,
                    initialRequest: state.requests.first(where: { $0.id == taskID }))
            }
            .environmentObject(state)
        case .agent(let agentID):
            PushAgentTapThroughView(agentID: agentID)
                .environmentObject(state)
        case .demo:
            NavigationStack {
                ContentUnavailableView(
                    "No task link",
                    systemImage: "bell",
                    description: Text(
                        "Demo never opens real notifications. Select an agent connection first."))
            }
        case .noLink:
            NavigationStack {
                ContentUnavailableView(
                    "No task link",
                    systemImage: "bell",
                    description: Text("This update doesn’t include a task link. Check the work board."))
            }
        }
    }

    private func presentPendingPushDestination() {
        guard let destination = state.pendingPushDestination else { return }
        presentedPushDestination = destination
        state.clearPendingPushDestination()
    }

    private var compactShell: some View {
        TabView(selection: $selectedDestination) {
            rootSurface(.board)
                .tabItem { Label("Work board", systemImage: RootDestination.board.symbol) }
                .tag(Optional(RootDestination.board))
            rootSurface(.office)
                .tabItem { Label("Office", systemImage: RootDestination.office.symbol) }
                .tag(Optional(RootDestination.office))
            rootSurface(.outputs)
                .tabItem { Label("Documents", systemImage: RootDestination.outputs.symbol) }
                .tag(Optional(RootDestination.outputs))
            rootSurface(.notifications)
                .tabItem { Label("History", systemImage: RootDestination.notifications.symbol) }
                .badge(state.notificationsUnreadCount)
                .tag(Optional(RootDestination.notifications))
            rootSurface(.settings)
                .tabItem { Label("Settings", systemImage: RootDestination.settings.symbol) }
                .tag(Optional(RootDestination.settings))
        }
    }

    private var regularShell: some View {
        NavigationSplitView {
            List(selection: $selectedDestination) {
                ForEach(RootDestination.allCases) { destination in
                    Label(destination.title, systemImage: destination.symbol)
                        .tag(Optional(destination))
                }
            }
            .navigationTitle("Mission Control")
        } detail: {
            rootSurface(selectedDestination ?? .board)
        }
    }

    @ViewBuilder
    private func rootSurface(_ destination: RootDestination) -> some View {
        switch destination {
        case .board: BoardView()
        case .office: LivingOfficeView()
        case .outputs: NavigationStack { OutputsView() }
        case .notifications: NavigationStack { HistoryPage() }
        case .settings: SettingsView()
        }
    }
}

struct RootStatusHeader: View {
    @EnvironmentObject private var state: AppState
    @State private var isShowingConnection = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let status = NativeStatusPresentation.derive(
            connection: state.connection,
            eventStream: state.eventStreamState)
        Group {
            if state.source == .demo {
                Text("Demo data — not your real board.")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(demoTint.opacity(0.17))
                    .foregroundStyle(demoTint)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(demoTint.opacity(0.35)).frame(height: 1)
                    }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(state.activeEnvironmentName)
                            .font(.headline)
                        Spacer()
                        Button {
                            isShowingConnection = true
                        } label: {
                            WorkTag(
                                NativeHumanCopy.sentenceCase(
                                    state.identityState == .mismatch
                                        ? "CONNECTION MISMATCH"
                                        : status.badgeTitle),
                                color: state.identityState == .mismatch
                                    ? ControlRoomColor.failed
                                    : status.badgeTone.controlRoomColor)
                                .padding(.vertical, 6)
                                .padding(.leading, 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows what is running and what was interrupted.")
                    }
                    // Nothing to say while the connection is the saved one.
                    if state.identityState != .verified {
                        HStack(spacing: 5) {
                            if state.identityState == .mismatch {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(ControlRoomColor.failed)
                            }
                            Text(state.identityState.label)
                                .foregroundStyle(state.identityState == .mismatch
                                                 ? ControlRoomColor.failed
                                                 : Color.secondary)
                        }
                        .font(.caption)
                    }
                    if let message = status.bannerMessage, let bannerTone = status.bannerTone {
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(bannerTone.controlRoomColor)
                                .frame(width: 6, height: 6)
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                            Text(message)
                                .font(.caption2)
                                .foregroundStyle(bannerTone.controlRoomColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 7)
            }
        }
        .sheet(isPresented: $isShowingConnection) {
            ConnectionSheet().environmentObject(state)
        }
    }

    private var demoTint: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.66, blue: 0.23)
            : Color(red: 0.58, green: 0.25, blue: 0.02)
    }
}

enum RootShellMode: Equatable {
    case compact
    case regular

    static func select(for horizontalSizeClass: UserInterfaceSizeClass?) -> RootShellMode {
        horizontalSizeClass == .regular ? .regular : .compact
    }
}

private enum RootDestination: String, CaseIterable, Identifiable, Hashable {
    case board
    case office
    case outputs
    case notifications
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .board: "Work board"
        case .office: "Office"
        case .outputs: "Documents"
        case .notifications: "History"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .board: "rectangle.grid.1x2"
        case .office: "building.2"
        case .outputs: "doc.text"
        case .notifications: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

private struct PushAgentTapThroughView: View {
    @EnvironmentObject private var state: AppState
    let agentID: String

    var body: some View {
        let model = state.officeScreenModel()
        if let occupant = model.occupant(id: agentID) {
            AgentSheet(card: occupant.card)
        } else {
            NavigationStack {
                ContentUnavailableView(
                    "Agent not found",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text(
                        "This agent isn’t on the selected connection. Choose the connection that sent this update."))
            }
        }
    }
}

enum NativePushTapRoute: Equatable {
    case task(String)
    case agent(String)
    case demo
    case noLink

    static func resolve(taskID: String?, agentID: String?, isDemo: Bool) -> Self {
        guard !isDemo else { return .demo }
        if let taskID, !taskID.isEmpty {
            return .task(taskID)
        }
        if let agentID, !agentID.isEmpty {
            return .agent(agentID)
        }
        return .noLink
    }
}
