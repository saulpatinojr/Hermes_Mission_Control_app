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
}
