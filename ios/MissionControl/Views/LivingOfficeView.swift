import SwiftUI

struct LivingOfficeView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var destination: LivingOfficeDestination?
    @State private var isForgetConfirmationPresented = false
    @State private var isListMode = false
    @State private var standbyExpanded = false
    @State private var focusedOccupantID: String?
    @State private var floorScale: CGFloat = 1
    @State private var floorScaleBase: CGFloat = 1
    @State private var floorOffset = CGSize.zero
    @State private var floorOffsetBase = CGSize.zero

    private var cards: [AgentRosterCard] {
        AgentRoster.makeCards(
            agents: state.agents,
            requests: state.requests,
            isDemo: state.source == .demo)
    }

    private var office: LivingOfficeSnapshot {
        LivingOfficeSnapshot.derive(cards: cards, requests: state.requests)
    }

    private var floor: DraftingFloorSnapshot {
        DraftingFloorSnapshot.derive(office: office, requests: state.requests)
    }

    private var eventsLoaded: Bool {
        state.source != .demo && hasLoaded(state.notificationsFeed.status)
    }

    private var outputsLoaded: Bool {
        state.source != .demo && hasLoaded(state.outputsFeed.status)
    }

    private var pulse: LivingOfficePulse {
        LivingOfficePulse.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            outputs: outputsLoaded ? state.boardOutputs : [],
            eventsLoaded: eventsLoaded,
            outputsLoaded: outputsLoaded)
    }

    private var workload: NativeWorkloadSnapshot {
        NativeWorkloadSnapshot.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded)
    }

    private var documentPlacement: OfficeDocumentPlacement {
        OfficeDocumentPlacement.derive(
            outputs: state.boardOutputs,
            cards: cards,
            outputsLoaded: outputsLoaded,
            outputsAllowed: state.capabilities.outputs.list,
            isDemo: state.source == .demo)
    }

    private var exception: DraftingFloorException {
        DraftingFloorException.derive(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded)
    }

    private var untouchedLongest: NativeUntouchedActivityItem? {
        NativeUntouchedActivity.longest(
            requests: state.requests,
            events: eventsLoaded ? state.boardEvents : [],
            eventsLoaded: eventsLoaded)
    }

    private var hasBoardSnapshot: Bool {
        state.source == .demo || state.fetchedAt != nil || !state.requests.isEmpty
    }

    private var focusedOccupant: LivingOfficeOccupant? {
        office.occupants.first { $0.id == focusedOccupantID }
    }

    var body: some View {
        NavigationStack {
            officeContent
            .navigationTitle("Office")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            destination = .planSimulation
                        } label: {
                            Label("Try a plan", systemImage: "slider.horizontal.3")
                        }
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
                        if state.frequentlyOpenedEnabled || state.soundsEnabled {
                            Divider()
                            Button(role: .destructive) {
                                isForgetConfirmationPresented = true
                            } label: {
                                Label("Turn off and forget", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More views")

                    Button {
                        isListMode.toggle()
                    } label: {
                        Image(systemName: isListMode ? "building.2" : "list.bullet")
                    }
                    .accessibilityLabel(isListMode ? "Show room view" : "Show list view")

                    if state.canOpenRecordedActivity {
                        Button {
                            destination = .recordedActivity
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel("Recorded activity")
                    }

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
                focusedOccupantID = nil
                resetFloorViewport()
                Task { await loadOfficeFeeds() }
            }
            .onChange(of: state.capabilities.execution.events) { _, _ in
                if state.source != .demo {
                    Task { await state.loadBoardEvents() }
                }
            }
            .onChange(of: state.capabilities.outputs.list) { _, _ in
                if state.source != .demo {
                    Task { await state.loadBoardOutputs() }
                }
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
                case .triage:
                    DraftingFloorTriageSheet()
                        .environmentObject(state)
                case .inTray:
                    DraftingFloorInTraySheet(tasks: floor.unassignedTasks)
                        .environmentObject(state)
                case .workload(let counter):
                    WorkloadTaskListSheet(counter: counter)
                        .environmentObject(state)
                case .provenance(let output):
                    OutputProvenanceInspector(output: output)
                        .environmentObject(state)
                case .recordedActivity:
                    RecordedActivityView()
                        .environmentObject(state)
                case .planSimulation:
                    PlanSimulationView(
                        requests: state.requests,
                        events: eventsLoaded ? state.boardEvents : [],
                        eventsLoaded: eventsLoaded)
                        .environmentObject(state)
                }
            }
            .confirmationDialog(
                NativeLocalFeatureCopy.forgetConfirmationTitle,
                isPresented: $isForgetConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Turn off and forget", role: .destructive) {
                    state.turnOffAndForgetLocalFeatures()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(NativeLocalFeatureCopy.forgetConfirmationMessage)
            }
        }
    }

    @ViewBuilder
    private var officeContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if state.source == .demo {
                    demoNotice
                }
                if hasBoardSnapshot {
                    LivingOfficePulseCard(pulse: pulse) {
                        destination = .triage
                    }
                    if let sentence = exception.sentence {
                        Button {
                            destination = .triage
                        } label: {
                            Label(
                                sentence,
                                systemImage: exception.level == .trouble
                                    ? "exclamationmark.triangle.fill"
                                    : "hand.raised.fill")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(
                                    exception.level == .trouble
                                        ? Color.red.opacity(0.12)
                                        : Color.orange.opacity(0.13),
                                    in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the list of tasks waiting on you.")
                    }
                    NativeWorkloadCard(
                        workload: workload,
                        pressure: state.pressureSnapshot,
                        pressureState: state.pressureLoadState,
                        onSelectCounter: { destination = .workload($0) })
                        .environmentObject(state)
                    if let untouchedLongest {
                        Text("Untouched longest among tasks with loaded event times: “\(untouchedLongest.request.title)” · last event \(HumanTimeFormatter.label(untouchedLongest.lastEventAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if isListMode {
                        officeSections
                    } else {
                        floorCanvas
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

    private var floorCanvas: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("The office floor")
                    .font(.title3.bold())
                Spacer()
                Button("Reset view") { resetFloorViewport() }
                    .font(.caption)
            }
            officeSections
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            colorScheme == .dark
                ? Color(red: 0.13, green: 0.16, blue: 0.21)
                : Color(red: 0.88, green: 0.91, blue: 0.94),
            in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .scaleEffect(floorScale)
        .offset(floorOffset)
        .gesture(panGesture)
        .simultaneousGesture(zoomGesture)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                resetFloorViewport()
            })
        .accessibilityHint("Drag to move the floor, pinch to zoom, or double-tap to reset.")
    }

    private var officeSections: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let focusedOccupant {
                DraftingFloorFocusCard(
                    task: focusedOccupant.representativeTask,
                    links: DraftingFloorLinks.derive(
                        detail: focusedOccupant.representativeTask
                            .flatMap { state.taskDetailStates[$0.id]?.detail },
                        requests: state.requests),
                    onClear: { focusedOccupantID = nil })
                    .environmentObject(state)
            }

            if let orchestrator = floor.orchestrator {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Orchestrator room")
                        .font(.headline)
                    Text("A separate room for the orchestrator.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    deskCollection([orchestrator])
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                }
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.accentColor.opacity(0.45))
                        .frame(width: 2)
                        .padding(.vertical, 12)
                }
            }

            if !floor.activeTeams.isEmpty || !floor.alsoHereActive.isEmpty {
                Text("Active Floor")
                    .font(.title3.bold())
                if !floor.activeTeams.isEmpty {
                    LazyVGrid(columns: teamAreaColumns, alignment: .leading, spacing: 14) {
                        ForEach(floor.activeTeams) { area in
                            LivingOfficeTeamArea(
                                summary: area.summary,
                                occupants: area.occupants,
                                reducedMotion: reduceMotion,
                                isDemo: state.source == .demo,
                                isListMode: isListMode,
                                focusedOccupantID: focusedOccupant?.id,
                                documentStacks: documentPlacement.byOccupantID,
                                focusRecordForDesk: { state.focusRecord(for: .desk($0.id)) },
                                onSelect: selectAgent,
                                onNeedsAttention: { destination = .triage },
                                onSelectDocument: { destination = .provenance($0) })
                        }
                    }
                }
                if !floor.alsoHereActive.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.source == .demo ? "Demo agents" : "Also here")
                            .font(.headline)
                        Text(state.source == .demo
                             ? "These sample characters come from Demo data, not the live roster."
                             : "These active profiles have no roster team recorded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        deskCollection(floor.alsoHereActive)
                    }
                    .padding(14)
                    .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
                }
            }

            if !floor.unassignedTasks.isEmpty || !documentPlacement.inTray.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("In-tray")
                        .font(.headline)
                    if !floor.unassignedTasks.isEmpty {
                        Button {
                            destination = .inTray
                        } label: {
                            Label(
                                "\(floor.unassignedTasks.count) unassigned \(floor.unassignedTasks.count == 1 ? "task" : "tasks")",
                                systemImage: "tray")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                    OfficeDocumentMarkerList(
                        title: "Documents without a matching profile",
                        outputs: documentPlacement.inTray,
                        remainingCount: 0,
                        onSelect: { destination = .provenance($0) })
                }
                .padding(14)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            }

            standbyArea
        }
    }

    @ViewBuilder
    private var standbyArea: some View {
        let allStandby = floor.standby + floor.alsoHereStandby
        if !allStandby.isEmpty {
            if horizontalSizeClass == .compact {
                DisclosureGroup(
                    "\(allStandby.count) in standby",
                    isExpanded: $standbyExpanded) {
                        standbyContents
                    }
                    .padding(14)
                    .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Standby")
                        .font(.title3.bold())
                    standbyContents
                }
                .padding(14)
                .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private var standbyContents: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(floor.teamSummaries.filter {
                $0.runningCount + $0.blockedCount + $0.reviewCount + $0.queuedCount == 0
            }) { summary in
                Text("\(summary.team) · \(summary.doneForNowCount) done for now · \(summary.idleCount) with nothing assigned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !floor.standby.isEmpty {
                deskCollection(floor.standby)
            }
            if !floor.alsoHereStandby.isEmpty {
                Text(state.source == .demo ? "Demo agents" : "Also here")
                    .font(.headline)
                deskCollection(floor.alsoHereStandby)
            }
        }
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
    private func deskCollection(_ occupants: [LivingOfficeOccupant]) -> some View {
        if isListMode {
            LazyVStack(spacing: 10) {
                ForEach(occupants) { occupant in
                    desk(occupant)
                }
            }
        } else {
            LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 12) {
                ForEach(occupants) { occupant in
                    desk(occupant)
                }
            }
        }
    }

    private func desk(_ occupant: LivingOfficeOccupant) -> some View {
        LivingOfficeDesk(
            occupant: occupant,
            reduceMotion: reduceMotion,
            isDemo: state.source == .demo,
            isDimmed: focusedOccupant?.id != nil && focusedOccupant?.id != occupant.id,
            documentStack: documentPlacement.byOccupantID[occupant.id],
            frequentlyOpenedRecord: state.focusRecord(for: .desk(occupant.id)),
            action: { selectAgent(occupant) },
            onNeedsAttention: { destination = .triage },
            onSelectDocument: { destination = .provenance($0) })
    }

    private var deskColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 140), spacing: 12)]
    }

    private func selectAgent(_ occupant: LivingOfficeOccupant) {
        state.recordFrequentlyOpenedFocus(.desk(occupant.id))
        focusedOccupantID = occupant.id
        destination = .agent(occupant)
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                floorOffset = CGSize(
                    width: floorOffsetBase.width + value.translation.width,
                    height: floorOffsetBase.height + value.translation.height)
            }
            .onEnded { _ in
                floorOffsetBase = floorOffset
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                floorScale = min(1.8, max(0.72, floorScaleBase * value.magnification))
            }
            .onEnded { _ in
                floorScaleBase = floorScale
            }
    }

    private func resetFloorViewport() {
        floorScale = 1
        floorScaleBase = 1
        floorOffset = .zero
        floorOffsetBase = .zero
    }

    private func hasLoaded(_ status: NativeFeedStatus) -> Bool {
        status == .live || status == .cached || status == .demo
    }

    private func loadOfficeFeeds() async {
        await state.loadAgents()
        guard state.source != .demo else { return }
        await state.loadBoardEvents()
        await state.loadBoardOutputs()
        await state.loadPressure()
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
    case triage
    case inTray
    case workload(WorkloadCounter)
    case provenance(HermesOutput)
    case recordedActivity
    case planSimulation

    var id: String {
        switch self {
        case .roster: "roster"
        case .insights: "insights"
        case .agent(let occupant): "agent:\(occupant.id)"
        case .triage: "triage"
        case .inTray: "in-tray"
        case .workload(let counter): "workload:\(counter.id)"
        case .provenance(let output): "provenance:\(output.taskId):\(output.id)"
        case .recordedActivity: "recorded-activity"
        case .planSimulation: "plan-simulation"
        }
    }
}
