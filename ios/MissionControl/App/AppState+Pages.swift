import Foundation

/// What the pages read from the app's state, in one place.
extension AppState {
    func boardPageModel(now: Date = Date()) -> BoardPageModel {
        BoardPageModel.derive(
            requests: requests,
            events: boardEvents,
            details: taskDetailStates.compactMapValues(\.detail),
            pressure: pressureSnapshot,
            now: now)
    }

    func taskTime(for taskID: String) -> NativePressureTask? {
        pressureSnapshot?.tasks?.first { $0.taskID == taskID }
    }

    func waitingTask(for task: HermesRequest) -> WaitingTask? {
        let own = (taskDetailStates[task.id]?.events ?? []).enumerated().map { position, event in
            // The list is newest first, so an older place means a lower number.
            BoardMoment(event, position: -position)
        }
        return WaitingTask.derive(
            task: task,
            moments: own + boardEvents.filter { $0.taskId == task.id }.map(BoardMoment.init),
            detail: taskDetailStates[task.id]?.detail,
            time: taskTime(for: task.id))
    }

    func documentRows() -> [DocumentRow] {
        guard source == .demo || capabilities.outputs.list else { return [] }
        let tasks = Dictionary(requests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return boardOutputs.map { output in
            DocumentRow(
                output: output,
                task: tasks[output.taskId],
                terms: outputTextSummary(taskID: output.taskId, outputID: output.id))
        }
    }

    /// What the board page needs besides the task list.
    func loadBoardPage(force: Bool = false) async {
        await loadBoardEvents(force: force)
        await loadPressure(force: force)
        guard source == .demo || connection == .live else { return }
        // The recent changes usually hold the question. Look the others up,
        // a few at a time, so an old one still says why it waits.
        let silent = boardPageModel().needsYou
            .filter { $0.words == nil && taskDetailStates[$0.id] == nil }
            .prefix(5)
        for waiting in silent {
            guard !Task.isCancelled else { return }
            await loadTaskDetail(requestID: waiting.id, initialRequest: waiting.task)
        }
    }

    func reloadAfterAnswer(taskID: String) async {
        await loadTaskDetail(
            requestID: taskID,
            initialRequest: requests.first { $0.id == taskID })
        await loadBoardEvents(force: true)
        await loadPressure(force: true)
    }

    // MARK: While you were away

    /// How far back the replay goes; at most as far as History shows days.
    var replaySince: Date? {
        guard source != .demo, let awaySince else { return nil }
        return max(awaySince, HistoryDay.lastDays(5).last?.start ?? awaySince)
    }

    func replay(now: Date = Date()) -> Replay? {
        guard let since = replaySince, connection == .live else { return nil }
        return Replay.derive(requests: requests, events: boardEvents, since: since, now: now)
    }

    /// Remembers when the person last looked. Coming back within a few
    /// minutes changes nothing.
    func noteLook(isLooking: Bool, hasLeft: Bool) {
        let store = LastLookStore()
        if hasLeft {
            store.leave()
        } else if isLooking, let since = store.comeBack() {
            awaySince = since
        }
    }

    // MARK: Connection

    var connectionWatch: ConnectionWatch {
        guard case .environment(let id) = source else { return ConnectionWatch() }
        return connectionWatches[id] ?? ConnectionWatchStore().load(environmentID: id)
    }

    /// Set while the selected board can't be reached.
    var connectionTrouble: ConnectionTrouble? {
        guard source != .demo, connection != .live else { return nil }
        return connectionWatch.current?.trouble
    }

    func noteConnection(_ trouble: ConnectionTrouble?, environmentID: String, at date: Date = Date()) {
        let store = ConnectionWatchStore()
        var watch = connectionWatches[environmentID] ?? store.load(environmentID: environmentID)
        watch.record(trouble, at: date)
        connectionWatches[environmentID] = watch
        store.save(watch, environmentID: environmentID)
    }

    func connectionPageModel(now: Date = Date()) -> ConnectionPageModel {
        ConnectionPageModel.derive(
            .init(
                device: DeviceWord.this,
                connection: connection,
                liveUpdates: eventStreamState,
                isOtherComputer: identityState == .mismatch,
                watch: connectionWatch,
                boardFrom: HumanTimeFormatter.date(from: fetchedAt),
                lastChange: boardEvents.compactMap { HumanTimeFormatter.date(from: $0.createdAt) }.max(),
                isChecking: isRefreshing,
                notifications: notificationFacts),
            now: now)
    }

    /// The state of notifications for the selected connection, in words.
    var notificationFacts: (tag: String, words: String, isOn: Bool) {
        guard let id = activeEnvironment?.id else { return ("Off", "The demo never sends any", false) }
        switch pushRegistrationState(for: id) {
        case .registered: return ("On", "For what you chose in Settings", true)
        case .waitingForSender: return ("Not set up yet", "Needs one step at Apple", false)
        case .unsupported: return ("Not set up yet", "Your computer needs the newest version", false)
        case .settingUp: return ("Setting up", "One moment", false)
        case .turningOff: return ("Turning off", "One moment", false)
        case .needsConnection: return ("Not set up yet", "They wait for the connection", false)
        case .needsDevicePermission: return ("Off", "Not allowed on this device", false)
        case .failed: return ("Not working", "Setting them up didn’t work", false)
        case .removalFailed: return ("Not sure", "Turning them off didn’t reach your computer", false)
        case .off: return ("Off", "Turn them on in Settings", false)
        case .demo: return ("Off", "The demo never sends any", false)
        }
    }
}
