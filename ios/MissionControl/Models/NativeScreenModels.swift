import Foundation

struct RevisionedModelCache<Key: Equatable, Value> {
    private var cachedKey: Key?
    private var cachedValue: Value?
    private(set) var derivationCount = 0

    mutating func value(for key: Key, derive: () -> Value) -> Value {
        if let cachedKey, cachedKey == key, let cachedValue {
            return cachedValue
        }
        let value = derive()
        cachedKey = key
        cachedValue = value
        derivationCount += 1
        return value
    }
}

struct NativeOfficeScreenModel: Equatable {
    var roster: AgentRosterScreenModel
    var office: LivingOfficeSnapshot
    var floor: DraftingFloorSnapshot
    var needsAttention: InsightNeedsAttention
    var pulse: LivingOfficePulse
    var workload: NativeWorkloadSnapshot
    var documentPlacement: OfficeDocumentPlacement
    var exception: DraftingFloorException
    var untouchedLongest: NativeUntouchedActivityItem?
    var eventsLoaded: Bool
    var outputsLoaded: Bool
    var isDemo: Bool
    var documentTitlesByOutputKey: [String: String]

    func documentTitle(for output: HermesOutput) -> String {
        documentTitlesByOutputKey[
            OutputHumanTitle.key(taskID: output.taskId, outputID: output.id)]
            ?? OutputHumanTitle.derive(output: output, task: nil, terms: nil)
    }

    func occupant(id: String?) -> LivingOfficeOccupant? {
        guard let id else { return nil }
        return office.occupants.first { $0.id == id }
    }

    static func derive(
        roster: AgentRosterScreenModel,
        requests: [HermesRequest],
        events: [HermesBoardEvent],
        outputs: [HermesOutput],
        eventsLoaded: Bool,
        outputsLoaded: Bool,
        outputsAllowed: Bool,
        isDemo: Bool,
        outputTextSummaries: [String: OutputPlainTerms] = [:]
    ) -> NativeOfficeScreenModel {
        let requestIndex = roster.requestIndex
        let loadedEvents = eventsLoaded ? events : []
        let loadedOutputs = outputsLoaded ? outputs : []
        let requestsByID = Dictionary(
            requests.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        var documentTitlesByOutputKey: [String: String] = [:]
        for output in loadedOutputs {
            let key = OutputHumanTitle.key(taskID: output.taskId, outputID: output.id)
            documentTitlesByOutputKey[key] = OutputHumanTitle.derive(
                output: output,
                task: requestsByID[output.taskId],
                terms: outputTextSummaries[key])
        }
        let attention = NativeInsights.needsAttention(
            requests: requests,
            events: loadedEvents)
        let office = LivingOfficeSnapshot.derive(
            cards: roster.cards,
            requestIndex: requestIndex)

        return NativeOfficeScreenModel(
            roster: roster,
            office: office,
            floor: DraftingFloorSnapshot.derive(
                office: office,
                requests: requests,
                requestIndex: requestIndex),
            needsAttention: attention,
            pulse: LivingOfficePulse.derive(
                requests: requests,
                events: loadedEvents,
                outputs: loadedOutputs,
                eventsLoaded: eventsLoaded,
                outputsLoaded: outputsLoaded,
                attention: attention,
                requestIndex: requestIndex),
            workload: NativeWorkloadSnapshot.derive(
                requests: requests,
                events: loadedEvents,
                eventsLoaded: eventsLoaded,
                attention: attention,
                requestIndex: requestIndex),
            documentPlacement: OfficeDocumentPlacement.derive(
                outputs: outputs,
                cards: roster.cards,
                outputsLoaded: outputsLoaded,
                outputsAllowed: outputsAllowed,
                isDemo: isDemo),
            exception: DraftingFloorException.derive(
                requests: requests,
                events: loadedEvents,
                eventsLoaded: eventsLoaded,
                attention: attention),
            untouchedLongest: NativeUntouchedActivity.longest(
                requests: requests,
                events: loadedEvents,
                eventsLoaded: eventsLoaded),
            eventsLoaded: eventsLoaded,
            outputsLoaded: outputsLoaded,
            isDemo: isDemo,
            documentTitlesByOutputKey: documentTitlesByOutputKey)
    }
}

struct NativeBoardModelCacheKey: Equatable {
    var revision: UInt64
    var filters: BoardTaskFilters
}
