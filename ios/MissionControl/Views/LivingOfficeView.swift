import SwiftUI

struct LivingOfficeView: View {
    @EnvironmentObject private var state: AppState
    @State private var destination: LivingOfficeDestination?
    @State private var isForgetConfirmationPresented = false
    @State private var isListMode = false
    @State private var isSearching = false
    @State private var focusedOccupantID: String?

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
                    Button {
                        isSearching = true
                    } label: {
                        Label("Search everything", systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly)
                    }
                    Menu {
                        Button {
                            destination = .planSimulation
                        } label: {
                            Label("Try a what-if", systemImage: "slider.horizontal.3")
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
            .navigationDestination(isPresented: $isSearching) { SearchPage() }
            .task { await loadOfficeFeeds() }
            .onChange(of: state.source) { _, _ in
                focusedOccupantID = nil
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
                case .insights:
                    NavigationStack {
                        InsightsView().environmentObject(state)
                    }
                case .agent(let occupant):
                    AgentSheet(card: occupant.card)
                        .environmentObject(state)
                case .handOver:
                    HandOverSheet()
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
                case .document(let output):
                    DocumentSheet(output: output)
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

    /// The time of the last good check, while the board can't be reached.
    private var stoppedAt: String? {
        guard state.connectionTrouble != nil else { return nil }
        return HumanTimeFormatter.date(from: state.fetchedAt).map { HumanTimeFormatter.moment($0) }
    }

    /// Nothing runs, nothing is stuck and nothing waits for the person.
    private func nothingHappens(_ model: NativeOfficeScreenModel) -> Bool {
        guard !isListMode, state.connectionTrouble == nil, model.exception.sentence == nil,
              model.floor.unassignedTasks.isEmpty else { return false }
        return !state.requests.contains { [.running, .blocked, .review].contains($0.status) }
    }

    private func wallMessage(isQuiet: Bool) -> ControlRoomWall.Message? {
        if isQuiet {
            return .init(title: "A quiet moment", words: "Nothing is running or waiting for you.")
        }
        guard state.connectionTrouble != nil,
              let date = HumanTimeFormatter.date(from: state.fetchedAt) else { return nil }
        return .init(
            title: HumanTimeFormatter.clock(date),
            words: "The clock stopped at the last good check",
            isStopped: true)
    }

    private func quietOffice(model: NativeOfficeScreenModel) -> some View {
        let board = state.boardPageModel()
        return QuietOffice(
            finished: board.finishedToday,
            next: board.nextUp,
            resting: (model.office.occupants + model.office.alsoHere).filter { $0.state != .queued },
            onSelect: selectAgent,
            onHandOver: { destination = .handOver })
    }

    @ViewBuilder
    private func officeContent(model: NativeOfficeScreenModel) -> some View {
        let isQuiet = nothingHappens(model)
        ScrollView {
            if hasBoardSnapshot {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        if state.source == .demo {
                            demoNotice
                        }
                        if let trouble = state.connectionTrouble {
                            DisconnectedStrip(trouble: trouble)
                        }
                        needsYouStrip(model: model)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 14)

                    ControlRoomWall(
                        title: state.connection == .cached ? "Saved copy" : "Right now",
                        note: state.fetchedAt.map { "Checked \(HumanTimeFormatter.label($0))" },
                        workload: model.workload,
                        onSelect: { destination = .workload($0) },
                        message: wallMessage(isQuiet: isQuiet))

                    VStack(alignment: .leading, spacing: 26) {
                        if let focusedOccupant = model.occupant(id: focusedOccupantID) {
                            focusCard(for: focusedOccupant)
                        }
                        if isQuiet {
                            quietOffice(model: model)
                        } else {
                            OfficeFloorView(
                                model: model,
                                isListMode: isListMode,
                                focusedOccupantID: model.occupant(id: focusedOccupantID)?.id,
                                focusRecord: { state.focusRecord(for: .desk($0.id)) },
                                onSelect: selectAgent,
                                onNeedsAttention: { destination = .triage },
                                onSelectDocument: { destination = .document($0) },
                                onShowInTray: { destination = .inTray },
                                stoppedWords: stoppedAt.map { "As of \($0)" })
                        }
                        if state.connectionTrouble != nil {
                            Text("You can read everything here. Approving and handing over wait until the board is back.")
                                .font(.subheadline)
                                .foregroundStyle(ControlRoomColor.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 6)
                        }
                        boardDetails(model: model)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ControlRoomFloor())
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
        .background(backdrop)
    }

    /// The page above and the floor below, so pulling past either end never
    /// shows another color.
    private var backdrop: some View {
        VStack(spacing: 0) {
            ControlRoomColor.page
            hasBoardSnapshot ? ControlRoomColor.floor : ControlRoomColor.page
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func needsYouStrip(model: NativeOfficeScreenModel) -> some View {
        let waiting = model.pulse.waitingTasks
        if let sentence = model.exception.sentence {
            OfficeNeedsYouStrip(
                title: waiting.isEmpty ? sentence : OfficeNeedsYouCopy.title(count: waiting.count),
                detail: waiting.isEmpty
                    ? "Work stopped unexpectedly."
                    : OfficeNeedsYouCopy.detail(
                        tasks: waiting,
                        approvalRequiredTaskIDs: model.pulse.approvalRequiredTaskIDs),
                action: { destination = .triage })
        }
    }

    private func focusCard(for occupant: LivingOfficeOccupant) -> some View {
        DraftingFloorFocusCard(
            task: occupant.representativeTask,
            links: DraftingFloorLinks.derive(
                detail: occupant.representativeTask
                    .flatMap { state.taskDetailStates[$0.id]?.detail },
                requests: state.requests),
            onClear: { focusedOccupantID = nil })
            .environmentObject(state)
    }

    @ViewBuilder
    private func boardDetails(model: NativeOfficeScreenModel) -> some View {
        LivingOfficeLatestPanels(
            pulse: model.pulse,
            documentTitlesByOutputKey: model.documentTitlesByOutputKey,
            onSelectDocument: { destination = .document($0) })
        NativeWorkloadCard(
            workload: model.workload,
            pressure: state.pressureSnapshot,
            pressureState: state.pressureLoadState,
            onSelectCounter: { destination = .workload($0) })
            .environmentObject(state)
        if let untouchedLongest = model.untouchedLongest {
            Text("Oldest task update we can see (only tasks with recent activity): “\(untouchedLongest.request.title)”, last update \(HumanTimeFormatter.label(untouchedLongest.lastEventAt))")
                .font(.caption)
                .foregroundStyle(ControlRoomColor.secondaryInk)
        }
    }

    private var demoNotice: some View {
        Label("Demo data — not your real board.", systemImage: "sparkles")
            .font(.caption.bold())
            .foregroundStyle(ControlRoomColor.stuck)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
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

private enum LivingOfficeDestination: Identifiable {
    case insights
    case agent(LivingOfficeOccupant)
    case handOver
    case triage
    case inTray
    case workload(WorkloadCounter)
    case document(HermesOutput)
    case recordedActivity
    case planSimulation

    var id: String {
        switch self {
        case .insights: "insights"
        case .agent(let occupant): "agent:\(occupant.id)"
        case .handOver: "hand-over"
        case .triage: "triage"
        case .inTray: "in-tray"
        case .workload(let counter): "workload:\(counter.id)"
        case .document(let output): "document:\(output.taskId):\(output.id)"
        case .recordedActivity: "recorded-activity"
        case .planSimulation: "plan-simulation"
        }
    }
}
