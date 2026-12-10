import SwiftUI

struct LivingOfficeView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var destination: LivingOfficeDestination?

    private var cards: [AgentRosterCard] {
        AgentRoster.makeCards(
            agents: state.agents,
            requests: state.requests,
            isDemo: state.source == .demo)
    }

    private var office: LivingOfficeSnapshot {
        LivingOfficeSnapshot.derive(cards: cards, requests: state.requests)
    }

    private var pulse: LivingOfficePulse {
        LivingOfficePulse.derive(
            requests: state.requests,
            events: state.boardEvents,
            outputs: state.boardOutputs,
            eventsLoaded: hasLoaded(state.notificationsFeed.status),
            outputsLoaded: hasLoaded(state.outputsFeed.status))
    }

    private var hasBoardSnapshot: Bool {
        state.source == .demo || state.fetchedAt != nil || !state.requests.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if state.source == .demo {
                        demoNotice
                    }

                    if hasBoardSnapshot {
                        LivingOfficePulseCard(pulse: pulse)
                        if !office.teamSummaries.isEmpty {
                            LazyVGrid(columns: teamAreaColumns, alignment: .leading, spacing: 14) {
                                ForEach(office.teamSummaries) { summary in
                                    LivingOfficeTeamArea(
                                        summary: summary,
                                        occupants: office.occupants.filter { $0.card.team == summary.team },
                                        reducedMotion: reduceMotion,
                                        onSelect: showAgent)
                                }
                            }
                        }

                        if !office.alsoHere.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(state.source == .demo ? "Demo agents" : "Also here")
                                    .font(.title3.bold())
                                Text(state.source == .demo
                                     ? "These sample characters come from Demo data, not the live roster."
                                     : "Bridge agents without a roster team stay here with their reported names and roles.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                deskGrid(office.alsoHere)
                            }
                            .padding(14)
                            .background(areaBackground, in: RoundedRectangle(cornerRadius: 18))
                        }

                    } else if state.isRefreshing {
                        ProgressView("Loading the board…")
                            .frame(maxWidth: .infinity, minHeight: 180)
                    } else {
                        ContentUnavailableView {
                            Label("No board loaded yet", systemImage: "wifi.slash")
                        } description: {
                            Text(NativeHumanCopy.connectionSummary(
                                state.connection,
                                environmentName: state.activeEnvironmentName))
                        } actions: {
                            Button("Try again") {
                                Task { await refreshOffice() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(roomBackdrop)
            .navigationTitle("Office")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            destination = .roster
                        } label: {
                            Label("Agent roster", systemImage: "person.2")
                        }
                        Button {
                            destination = .insights
                        } label: {
                            Label("Insights", systemImage: "chart.bar")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More views")

                    Button {
                        Task { await refreshOffice() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(state.isRefreshing || state.isLoadingAgents)
                    .accessibilityLabel("Refresh office")
                }
            }
            .task { await loadOfficeFeeds() }
            .onChange(of: state.source) { _, _ in
                Task { await loadOfficeFeeds() }
            }
            .onChange(of: state.capabilities.execution.events) { _, _ in
                Task { await state.loadBoardEvents() }
            }
            .onChange(of: state.capabilities.outputs.list) { _, _ in
                Task { await state.loadBoardOutputs() }
            }
            .refreshable { await refreshOffice() }
            .sheet(item: $destination) { destination in
                switch destination {
                case .roster:
                    AgentsView().environmentObject(state)
                case .insights:
                    NavigationStack {
                        InsightsView().environmentObject(state)
                    }
                case .agent(let occupant):
                    LivingOfficeAgentDetailSheet(occupant: occupant)
                        .environmentObject(state)
                }
            }
        }
    }

    private var teamAreaColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 310), spacing: 14)]
    }

    private var roomBackdrop: some View {
        ZStack(alignment: .bottom) {
            colorScheme == .dark
                ? Color(red: 0.09, green: 0.11, blue: 0.15)
                : Color(red: 0.91, green: 0.94, blue: 0.97)
            Rectangle()
                .fill(colorScheme == .dark
                      ? Color(red: 0.14, green: 0.17, blue: 0.22)
                      : Color(red: 0.83, green: 0.87, blue: 0.91))
                .frame(height: 72)
        }
        .ignoresSafeArea()
    }

    private var areaBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72)
    }

    private var demoNotice: some View {
        Label("Demo data — not your real board.", systemImage: "sparkles")
            .font(.caption.bold())
            .foregroundStyle(colorScheme == .dark
                             ? Color.orange
                             : Color(red: 0.52, green: 0.23, blue: 0.02))
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (colorScheme == .dark ? Color.orange : Color.orange.opacity(0.18))
                    .opacity(colorScheme == .dark ? 0.16 : 1),
                in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func deskGrid(_ occupants: [LivingOfficeOccupant]) -> some View {
        LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 12) {
            ForEach(occupants) { occupant in
                LivingOfficeDesk(occupant: occupant, reduceMotion: reduceMotion) {
                    showAgent(occupant)
                }
            }
        }
    }

    private var deskColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 140), spacing: 12)]
    }

    private func showAgent(_ occupant: LivingOfficeOccupant) {
        destination = .agent(occupant)
    }

    private func hasLoaded(_ status: NativeFeedStatus) -> Bool {
        status == .live || status == .cached || status == .demo
    }

    private func loadOfficeFeeds() async {
        await state.loadAgents()
        await state.loadBoardEvents()
        await state.loadBoardOutputs()
    }

    private func refreshOffice() async {
        await state.refresh()
        await loadOfficeFeeds()
    }
}
private enum LivingOfficeDestination: Identifiable {
    case roster
    case insights
    case agent(LivingOfficeOccupant)

    var id: String {
        switch self {
        case .roster: "roster"
        case .insights: "insights"
        case .agent(let occupant): "agent:\(occupant.id)"
        }
    }
}

private struct LivingOfficeTeamArea: View {
    let summary: LivingOfficeTeamSummary
    let occupants: [LivingOfficeOccupant]
    let reducedMotion: Bool
    let onSelect: (LivingOfficeOccupant) -> Void

    private var deskColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 140), spacing: 12)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.team)
                    .font(.title3.bold())
                Text("\(summary.memberCount) roster members")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(summary.statusSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 12) {
                ForEach(occupants) { occupant in
                    LivingOfficeDesk(occupant: occupant, reduceMotion: reducedMotion) {
                        onSelect(occupant)
                    }
                }
            }
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.10),
                    Color.accentColor.opacity(0.035),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }
}

private struct LivingOfficeDesk: View {
    let occupant: LivingOfficeOccupant
    let reduceMotion: Bool
    let action: () -> Void
    @State private var bobbing = false

    private var shouldAnimate: Bool {
        LivingOfficeMotionPolicy.shouldAnimate(state: occupant.state, reduceMotion: reduceMotion)
    }

    private var displayName: String {
        occupant.card.callsign.map(NativeHumanCopy.agentDisplayName) ?? occupant.card.displayName
    }

    private var role: String {
        LivingOfficeCopy.roleLabel(occupant.card.sourceOrRole)
    }

    private var accessibleDescription: String {
        let prefix = "\(displayName), \(role), \(occupant.state.accessibilityLabel)"
        guard let task = occupant.representativeTask else { return prefix }
        return "\(prefix) on \(task.title)"
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                deskScene
                    .frame(height: 126)

                Text(displayName)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .center)

                Text(role)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .top)

                Label(occupant.state.label, systemImage: stateSymbol)
                    .font(.caption2.bold())
                    .foregroundStyle(stateTint)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)

                if let task = occupant.representativeTask {
                    Text(task.title)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                    Text("Created \(HumanTimeFormatter.label(task.createdAt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                } else {
                    Text("No task is assigned.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }

                if !occupant.counts.nonzeroSummary.isEmpty {
                    Text(occupant.counts.nonzeroSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 252, alignment: .top)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleDescription)
        .onAppear { bobbing = shouldAnimate }
        .onChange(of: shouldAnimate) { _, allowed in bobbing = allowed }
        .animation(
            shouldAnimate
                ? .easeInOut(duration: 1.35).repeatForever(autoreverses: true)
                : nil,
            value: bobbing)
    }

    private var deskScene: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.primary.opacity(0.025))

            VStack(spacing: 2) {
                HStack {
                    Spacer()
                    monitor
                    Spacer()
                }
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.43, green: 0.34, blue: 0.27))
                    .frame(height: 11)
                HStack(spacing: 58) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 5, height: 17)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.secondary.opacity(0.6))
                        .frame(width: 5, height: 17)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)

            PixelCharacterView(look: occupant.card.look, size: CGSize(width: 70, height: 88))
                .offset(y: bobbing && shouldAnimate ? -2 : 0)
                .opacity(occupant.state == .idle || occupant.state == .doneForNow ? 0.88 : 1)
        }
    }

    private var monitor: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(occupant.state == .running
                  ? Color(red: 0.22, green: 0.67, blue: 0.80)
                  : Color.secondary.opacity(0.16))
            .frame(width: 43, height: 28)
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color.primary.opacity(0.30), lineWidth: 2)
            }
            .overlay {
                if occupant.state == .running {
                    Image(systemName: "terminal")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.7))
                    .frame(width: 8, height: 5)
                    .offset(y: 5)
            }
            .accessibilityHidden(true)
    }

    private var stateSymbol: String {
        switch occupant.state {
        case .running: "bolt.fill"
        case .blocked: "flag.fill"
        case .review: "eye"
        case .queued: "tray"
        case .doneForNow: "checkmark.circle"
        case .idle: "circle"
        }
    }

    private var stateTint: Color {
        switch occupant.state {
        case .running: .green
        case .blocked: .orange
        case .review: .purple
        case .queued: .blue
        case .doneForNow, .idle: .secondary
        }
    }
}
