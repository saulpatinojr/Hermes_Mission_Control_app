import SwiftUI

struct LivingOfficeView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var destination: LivingOfficeDestination?
    @State private var isForgetConfirmationPresented = false
    @State private var isListMode = false
    @State private var standbyExpanded = false
    @State private var focusedOccupantID: String?
    @State private var floorViewportState = LivingOfficeFloorViewportState()

    private var hasBoardSnapshot: Bool {
        state.source == .demo || state.fetchedAt != nil || !state.requests.isEmpty
    }

    var body: some View {
        let model = state.officeScreenModel()
        NavigationStack {
            officeContent(model: model)
            .navigationTitle("Office")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            destination = .planSimulation
                        } label: {
                            Label("Try a what-if", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            destination = .roster
                        } label: {
                            Label("Agents", systemImage: "person.2")
                        }
                        Button {
                            destination = .insights
                        } label: {
                            Label("Overview", systemImage: "chart.bar")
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
                    .accessibilityLabel("More office options")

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
                        .accessibilityLabel("Look back at recent activity")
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
                floorViewportState.reset()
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
                    LivingOfficeAgentDetailSheet(
                        occupant: occupant,
                        recentWork: model.roster.recentWork(for: occupant.card))
                        .environmentObject(state)
                case .triage:
                    DraftingFloorTriageSheet()
                        .environmentObject(state)
                case .inTray:
                    DraftingFloorInTraySheet(tasks: model.floor.unassignedTasks)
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
                        events: model.eventsLoaded ? state.boardEvents : [],
                        eventsLoaded: model.eventsLoaded)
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
    private func officeContent(model: NativeOfficeScreenModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if state.source == .demo {
                    demoNotice
                }
                if hasBoardSnapshot {
                    LivingOfficePulseCard(
                        pulse: model.pulse,
                        documentTitlesByOutputKey: model.documentTitlesByOutputKey) {
                        destination = .triage
                    }
                    if let sentence = model.exception.sentence {
                        Button {
                            destination = .triage
                        } label: {
                            Label(
                                sentence,
                                systemImage: model.exception.level == .trouble
                                    ? "exclamationmark.triangle.fill"
                                    : "hand.raised.fill")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(
                                    model.exception.level == .trouble
                                        ? Color.red.opacity(0.12)
                                        : Color.orange.opacity(0.13),
                                    in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the list of tasks waiting on you.")
                    }
                    NativeWorkloadCard(
                        workload: model.workload,
                        pressure: state.pressureSnapshot,
                        pressureState: state.pressureLoadState,
                        onSelectCounter: { destination = .workload($0) })
                        .environmentObject(state)
                    if let untouchedLongest = model.untouchedLongest {
                        Text("Oldest task update we can see (only tasks with recent activity): “\(untouchedLongest.request.title)” · last update \(HumanTimeFormatter.label(untouchedLongest.lastEventAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if isListMode {
                        officeSections(model: model)
                    } else {
                        floorCanvas(model: model)
                    }
                } else if state.isRefreshing {
                    ProgressView("Loading the board…")
                        .frame(maxWidth: .infinity, minHeight: 180)
                } else {
                    ContentUnavailableView {
                        Label("No work board loaded yet", systemImage: "wifi.slash")
                    } description: {
                        Text(NativeHumanCopy.connectionSummary(
                            state.connection,
                            environmentName: state.activeEnvironmentName,
                            eventStreamState: state.eventStreamState))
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
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 310), spacing: 14, alignment: .top)]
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

    private func floorCanvas(model: NativeOfficeScreenModel) -> some View {
        LivingOfficeFloorViewport(viewportState: floorViewportState) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Office view")
                        .font(.title3.bold())
                    Spacer()
                    Button("Reset view") { floorViewportState.reset() }
                        .font(.caption)
                }
                officeSections(model: model)
            }
        }
    }

    private func officeSections(model: NativeOfficeScreenModel) -> some View {
        let floor = model.floor
        let focusedOccupant = model.occupant(id: focusedOccupantID)
        return VStack(alignment: .leading, spacing: 14) {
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
                    Text("Coordination desk")
                        .font(.headline)
                    Text("A separate desk for the coordinating agent.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    deskCollection([orchestrator], model: model, focusedOccupant: focusedOccupant)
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
                Text("Agents at work")
                    .font(.title3.bold())
                if !floor.activeTeams.isEmpty {
                    LazyVGrid(columns: teamAreaColumns, alignment: .leading, spacing: 14) {
                        ForEach(floor.activeTeams) { area in
                            LivingOfficeTeamArea(
                                summary: area.summary,
                                occupants: area.occupants,
                                reducedMotion: reduceMotion,
                                isDemo: model.isDemo,
                                isListMode: isListMode,
                                focusedOccupantID: focusedOccupant?.id,
                                documentStacks: model.documentPlacement.byOccupantID,
                                documentTitlesByOutputKey: model.documentTitlesByOutputKey,
                                focusRecordForDesk: { state.focusRecord(for: .desk($0.id)) },
                                onSelect: selectAgent,
                                onNeedsAttention: { destination = .triage },
                                onSelectDocument: { destination = .provenance($0) })
                        }
                    }
                }
                if !floor.alsoHereActive.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.source == .demo ? "Demo agents" : "Other agents")
                            .font(.headline)
                        Text(state.source == .demo
                     ? "These sample agents come from Demo data, not your agent connection."
                             : "These active agents don’t have a group listed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        deskCollection(
                            floor.alsoHereActive,
                            model: model,
                            focusedOccupant: focusedOccupant)
                    }
                    .padding(14)
                    .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
                }
            }

            if !floor.unassignedTasks.isEmpty || !model.documentPlacement.inTray.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Work without an agent")
                        .font(.headline)
                    if !floor.unassignedTasks.isEmpty {
                        Button {
                            destination = .inTray
                        } label: {
                            Label(
                                 "\(floor.unassignedTasks.count) \(floor.unassignedTasks.count == 1 ? "task" : "tasks") without an agent",
                                systemImage: "tray")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                    OfficeDocumentMarkerList(
                        title: "Documents with no listed agent",
                        outputs: model.documentPlacement.inTray,
                        remainingCount: 0,
                        onSelect: { destination = .provenance($0) },
                        documentTitlesByOutputKey: model.documentTitlesByOutputKey)
                }
                .padding(14)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            }

            standbyArea(model: model, focusedOccupant: focusedOccupant)
        }
    }

    @ViewBuilder
    private func standbyArea(
        model: NativeOfficeScreenModel,
        focusedOccupant: LivingOfficeOccupant?
    ) -> some View {
        let allStandby = model.floor.standby + model.floor.alsoHereStandby
        if !allStandby.isEmpty {
            if horizontalSizeClass == .compact {
                DisclosureGroup(
                    "\(allStandby.count) waiting or done",
                    isExpanded: $standbyExpanded) {
                        standbyContents(model: model, focusedOccupant: focusedOccupant)
                    }
                    .padding(14)
                    .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                Text("Waiting or done for now")
                        .font(.title3.bold())
                    standbyContents(model: model, focusedOccupant: focusedOccupant)
                }
                .padding(14)
                .background(areaBackground, in: RoundedRectangle(cornerRadius: 16))
            }
        }
    }

    private func standbyContents(
        model: NativeOfficeScreenModel,
        focusedOccupant: LivingOfficeOccupant?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.floor.teamSummaries.filter {
                $0.runningCount + $0.blockedCount + $0.reviewCount + $0.queuedCount == 0
            }) { summary in
                Text("\(summary.team) · \(summary.doneForNowCount) done for now · \(summary.idleCount) with no task assigned")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.floor.standby.isEmpty {
                deskCollection(
                    model.floor.standby,
                    model: model,
                    focusedOccupant: focusedOccupant)
            }
            if !model.floor.alsoHereStandby.isEmpty {
                Text(state.source == .demo ? "Demo agents" : "Other agents")
                    .font(.headline)
                deskCollection(
                    model.floor.alsoHereStandby,
                    model: model,
                    focusedOccupant: focusedOccupant)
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
    private func deskCollection(
        _ occupants: [LivingOfficeOccupant],
        model: NativeOfficeScreenModel,
        focusedOccupant: LivingOfficeOccupant?
    ) -> some View {
        if isListMode {
            LazyVStack(spacing: 10) {
                ForEach(occupants) { occupant in
                    desk(occupant, model: model, focusedOccupant: focusedOccupant)
                }
            }
        } else {
            LazyVGrid(columns: deskColumns, alignment: .leading, spacing: 12) {
                ForEach(occupants) { occupant in
                    desk(occupant, model: model, focusedOccupant: focusedOccupant)
                }
            }
        }
    }

    private func desk(
        _ occupant: LivingOfficeOccupant,
        model: NativeOfficeScreenModel,
        focusedOccupant: LivingOfficeOccupant?
    ) -> some View {
        LivingOfficeDesk(
            occupant: occupant,
            reduceMotion: reduceMotion,
            isDemo: model.isDemo,
            isDimmed: focusedOccupant?.id != nil && focusedOccupant?.id != occupant.id,
            documentStack: model.documentPlacement.byOccupantID[occupant.id],
            documentTitlesByOutputKey: model.documentTitlesByOutputKey,
            frequentlyOpenedRecord: state.focusRecord(for: .desk(occupant.id)),
            action: { selectAgent(occupant) },
            onNeedsAttention: { destination = .triage },
            onSelectDocument: { destination = .provenance($0) })
    }

    private var deskColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), alignment: .top)]
        }
        return [GridItem(.adaptive(minimum: 140), spacing: 12, alignment: .top)]
    }

    private func selectAgent(_ occupant: LivingOfficeOccupant) {
        state.recordFrequentlyOpenedFocus(.desk(occupant.id))
        focusedOccupantID = occupant.id
        destination = .agent(occupant)
    }

    private func loadOfficeFeeds(force: Bool = false) async {
        await state.loadAgents(force: force)
        guard state.source != .demo else { return }
        await state.loadBoardEvents(force: force)
        await state.loadBoardOutputs(force: force)
        await state.loadPressure(force: force)
    }

    private func refreshOffice() async {
        await state.refresh()
        await loadOfficeFeeds(force: true)
    }
}

private struct LivingOfficeFloorViewport<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewportState: LivingOfficeFloorViewportState

    let content: Content

    init(
        viewportState: LivingOfficeFloorViewportState,
        @ViewBuilder content: () -> Content
    ) {
        self.viewportState = viewportState
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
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
        .scaleEffect(viewportState.scale)
        .offset(viewportState.offset)
        .gesture(panGesture)
        .simultaneousGesture(zoomGesture)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                viewportState.reset()
            })
        .accessibilityHint("Drag to move the floor, pinch to zoom, or double-tap to reset.")
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                viewportState.offset = CGSize(
                    width: viewportState.offsetBase.width + value.translation.width,
                    height: viewportState.offsetBase.height + value.translation.height)
            }
            .onEnded { _ in
                viewportState.offsetBase = viewportState.offset
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                viewportState.scale = min(
                    1.8,
                    max(0.72, viewportState.scaleBase * value.magnification))
            }
            .onEnded { _ in
                viewportState.scaleBase = viewportState.scale
            }
    }

}

private final class LivingOfficeFloorViewportState: ObservableObject {
    @Published var scale: CGFloat = 1
    @Published var scaleBase: CGFloat = 1
    @Published var offset = CGSize.zero
    @Published var offsetBase = CGSize.zero

    func reset() {
        scale = 1
        scaleBase = 1
        offset = .zero
        offsetBase = .zero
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
