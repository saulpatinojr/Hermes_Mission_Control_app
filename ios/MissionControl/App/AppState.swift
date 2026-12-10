import Foundation

/// App-wide state: the environment registry, the selected data source
/// (Demo axis or one environment), and the active board's read path.
///
/// Mirrors the web client's model:
/// - exactly one adapter is active at a time, built per environment;
/// - capability posture is per environment (baseline ∩ verified set,
///   read posture until an environment earns more);
/// - the health handshake records a bridge's identity on first sight
///   and flags a different id as a mismatch, which disables writes.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var registry: EnvironmentRegistry
    @Published private(set) var source: DataSource
    @Published private(set) var appearance: AppAppearance

    @Published private(set) var requests: [HermesRequest] = []
    @Published private(set) var connection: ConnectionState = .offline
    @Published private(set) var identityState: IdentityState = .unverified
    @Published private(set) var bridgeIdentity: BridgeIdentity?
    @Published private(set) var fetchedAt: String?
    @Published private(set) var statusDetail: String = "No board data has been loaded."
    @Published private(set) var isRefreshing = false
    @Published private(set) var isWriting = false
    @Published private(set) var writeNotice: String?
    @Published private(set) var writeError: String?
    @Published private(set) var taskDetailStates: [String: NativeTaskDetailState] = [:]
    @Published private(set) var boardOutputs: [HermesOutput] = []
    @Published private(set) var outputsNextBefore: String?
    @Published private(set) var outputsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
    @Published private(set) var isLoadingOutputs = false
    @Published private(set) var outputContents: [String: HermesOutputContent] = [:]
    @Published private(set) var outputErrors: [String: String] = [:]
    @Published private(set) var boardEvents: [HermesBoardEvent] = []
    @Published private(set) var notifications: [HermesNotification] = []
    @Published private(set) var notificationsNextBefore: String?
    @Published private(set) var notificationsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
    @Published private(set) var notificationsUnreadCount = 0
    @Published private(set) var isLoadingNotifications = false
    @Published private(set) var agents: [HermesAgent] = []
    @Published private(set) var agentsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
    @Published private(set) var isLoadingAgents = false
    @Published private(set) var isVerifyingReads = false
    @Published private(set) var readVerificationReport: NativeReadVerificationReport?

    private let store = RegistryStore()
    private let appearanceStore: AppearancePreferenceStore
    private let notificationCursors = NotificationCursorStore()

    init() {
        let appearanceStore = AppearancePreferenceStore()
        self.appearanceStore = appearanceStore
        self.appearance = appearanceStore.load()
        let registry = store.loadRegistry()
        self.registry = registry
        let saved = store.loadDataSource()
        // A saved environment source whose entry is gone falls back to Demo.
        if case .environment(let id) = saved, registry.entry(id: id) != nil {
            self.source = saved
        } else {
            self.source = .demo
        }
    }

    // MARK: - Derived state

    var activeEnvironment: EnvironmentEntry? {
        if case .environment(let id) = source { return registry.entry(id: id) }
        return nil
    }

    var activeEnvironmentName: String {
        activeEnvironment?.name ?? DemoBoard.environmentName
    }

    var verificationBlocker: String? {
        guard let entry = activeEnvironment else { return "Choose a bridge environment first." }
        if connection != .live { return "Connect to the bridge first. It is currently \(connection.label)." }
        if identityState == .mismatch { return "The bridge reports a different identity than the one saved here." }
        if identityState != .verified { return "The bridge hasn't shared an identity we can check." }
        guard let identity = entry.identity,
              bridgeIdentity?.id == identity.id else {
            return "This device hasn't saved the matching bridge identity yet. Check the connection first."
        }
        guard hasToken(for: entry.id) else {
            return "Save this environment's bridge token in Settings."
        }
        return nil
    }

    var canStartCapabilityVerification: Bool {
        guard let entry = activeEnvironment, entry.verifiedCapabilities == nil else { return false }
        return NativeCapabilityPosture.canStartVerification(
            source: source,
            connection: connection,
            identityState: identityState,
            storedIdentityMatches: entry.identity != nil && bridgeIdentity?.id == entry.identity?.id,
            tokenPresent: hasToken(for: entry.id))
    }

    var canEnableVerifiedCapabilities: Bool {
        guard let entry = activeEnvironment,
              entry.verifiedCapabilities == nil,
              let report = readVerificationReport,
              report.environmentID == entry.id else { return false }
        return NativeCapabilityPosture.canEnable(
            report: report,
            source: source,
            identityState: identityState,
            connection: connection,
            storedIdentityMatches: entry.identity != nil && bridgeIdentity?.id == entry.identity?.id,
            tokenPresent: hasToken(for: entry.id))
    }

    /// Effective capability posture for the active environment.
    var capabilities: HermesCapabilities {
        guard let entry = activeEnvironment else {
            // Demo axis: reads of simulated data only.
            return HermesCapabilities(
                requests: .init(read: true, create: false, comment: false, reassign: false,
                                block: false, unblock: false, complete: false, archive: false),
                agents: .init(list: true, status: true, activity: true),
                execution: .init(history: true, cancel: false, stop: false, events: true),
                outputs: .init(list: false, preview: false, approve: false),
                push: .init(subscribe: false))
        }
        var effective = HermesCapabilities.effective(
            verified: entry.verifiedCapabilities?.flags,
            identityState: identityState)
        if identityState != .verified {
            effective.outputs.list = false
            effective.outputs.preview = false
        }
        return effective
    }

    func canWrite(_ action: NativeWriteAction) -> Bool {
        NativeWriteGate.allows(
            action,
            source: source,
            connection: connection,
            identityState: identityState,
            capabilities: capabilities)
            && !isRefreshing
            && !isWriting
    }

    var writeReadinessMessage: String {
        if source == .demo {
            return "Demo data is view-only. No changes go to a bridge."
        }
        if identityState == .mismatch {
            return "The bridge reports a different identity than the one saved here. Controls are off."
        }
        if identityState != .verified {
            return "The bridge identity hasn't been confirmed, so controls are off."
        }
        if connection != .live {
            return "Changes need a LIVE connection. The bridge is currently \(connection.label)."
        }
        if isWriting {
            return "A write is in progress."
        }
        if isRefreshing {
            return "Writes are paused while the board refreshes."
        }
        if activeEnvironment?.verifiedCapabilities == nil {
            return "This board is view-only until you turn on controls."
        }
        return "This action isn't available for this environment."
    }

    func clearWriteFeedback() {
        writeNotice = nil
        writeError = nil
    }

    // MARK: - Source selection

    func selectDemo() {
        source = .demo
        readVerificationReport = nil
        clearWriteFeedback()
        clearScopedContent()
        store.saveDataSource(.demo)
        Task { await refresh() }
    }

    func selectEnvironment(id: String) {
        guard let entry = registry.entry(id: id) else { return }
        source = .environment(id: id)
        readVerificationReport = nil
        registry.activeId = id
        store.saveRegistry(registry)
        store.saveDataSource(.environment(id: id))
        clearWriteFeedback()
        clearScopedContent()
        identityState = .unverified
        bridgeIdentity = nil
        if let cached = store.loadCachedBoard(environmentId: id) {
            requests = cached.requests
            fetchedAt = cached.fetchedAt
            connection = .cached
            statusDetail = "Showing the last board saved for \(entry.name)."
        } else {
            requests = []
            fetchedAt = nil
            connection = .offline
            statusDetail = "We couldn't reach \(entry.name), and no board has been saved yet."
        }
        Task { await refresh() }
    }

    // MARK: - Registry editing (Settings)

    /// Adds an environment in read posture. Adding never switches the
    /// active source — selection is a separate, explicit action.
    func addEnvironment(name: String, bridgeUrl: String, token: String) {
        let entry = EnvironmentEntry(
            id: UUID().uuidString,
            name: name,
            kind: "bridge",
            bridgeUrl: bridgeUrl,
            verifiedCapabilities: nil,
            identity: nil)
        registry.environments.append(entry)
        store.saveRegistry(registry)
        if !token.isEmpty {
            KeychainStore.setToken(token, for: entry.id)
        }
    }

    /// Edits an environment. Changing the URL or token drops the
    /// recorded identity and the verified capability set — the new
    /// endpoint has earned nothing yet (mirrors the web client).
    func updateEnvironment(id: String, name: String, bridgeUrl: String, token: String?) {
        guard let index = registry.environments.firstIndex(where: { $0.id == id }) else { return }
        var entry = registry.environments[index]
        let currentToken = KeychainStore.token(for: id) ?? ""
        let endpointChanged = bridgeUrl != entry.bridgeUrl
            || (token != nil && token != currentToken)
        entry.name = name
        entry.bridgeUrl = bridgeUrl
        if endpointChanged {
            entry.identity = nil
            entry.verifiedCapabilities = nil
            readVerificationReport = nil
            store.clearCachedBoard(environmentId: id)
            clearWriteFeedback()
            if source == .environment(id: id) {
                identityState = .unverified
                bridgeIdentity = nil
                connection = .offline
                requests = []
                fetchedAt = nil
            }
        }
        registry.environments[index] = entry
        store.saveRegistry(registry)
        if let token {
            if token.isEmpty {
                KeychainStore.removeToken(for: id)
            } else {
                KeychainStore.setToken(token, for: id)
            }
        }
        if source == .environment(id: id) {
            Task { await refresh() }
        }
    }

    func removeEnvironment(id: String) {
        registry.environments.removeAll { $0.id == id }
        if registry.activeId == id { registry.activeId = nil }
        store.saveRegistry(registry)
        KeychainStore.removeToken(for: id)
        store.clearCachedBoard(environmentId: id)
        clearWriteFeedback()
        if source == .environment(id: id) {
            selectDemo()
        }
    }

    func hasToken(for environmentId: String) -> Bool {
        !(KeychainStore.token(for: environmentId) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    func setAppearance(_ appearance: AppAppearance) {
        self.appearance = appearance
        appearanceStore.save(appearance)
    }

    /// Runs only read routes for a currently LIVE, identity-matched
    /// environment. Write endpoints are never contacted here.
    func verifyReadsForEnablement() async {
        guard let entry = activeEnvironment,
              let expectedIdentityID = entry.identity?.id,
              canStartCapabilityVerification else { return }
        let scope = entry.id
        let bridgeUrl = entry.bridgeUrl
        let token = (KeychainStore.token(for: scope) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        isVerifyingReads = true
        defer { isVerifyingReads = false }

        let client: BridgeClient
        do {
            client = try BridgeClient(bridgeUrl: bridgeUrl)
        } catch {
            let skipped = NativeProbeOutcome.skipped(
                "No read request was sent because the bridge URL could not be used: \(errorText(error))")
            readVerificationReport = NativeReadVerificationReport(
                environmentID: scope,
                results: NativeReadProbe.allCases.map { NativeReadProbeResult(probe: $0, outcome: skipped) })
            return
        }

        var probeResults: [NativeReadProbeResult] = []
        do {
            let health = try await client.fetchHealth()
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            applyHealth(health, to: entry)
            if health.ok && health.identity?.id == expectedIdentityID && identityState == .verified {
                probeResults.append(.init(
                    probe: .identity,
                    outcome: .passed("Health identity matches the identity recorded for this environment.")))
            } else {
                let detail = identityState == .mismatch
                    ? "The bridge reports a different identity."
                    : (health.identity == nil
                       ? "Health did not include an environment identity."
                       : "Health did not verify against the recorded identity.")
                probeResults.append(.init(probe: .identity, outcome: .failed(detail)))
            }
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .identity, outcome: .failed(errorText(error))))
        }

        var probeRequests = requests
        do {
            let fetched = try await client.fetchBoard(token: token)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeRequests = fetched
            requests = fetched
            connection = .live
            let stamp = nowStamp()
            fetchedAt = stamp
            store.saveCachedBoard(environmentId: scope, requests: fetched, fetchedAt: stamp)
            statusDetail = "The board for \(entry.name) is up to date."
            probeResults.append(.init(probe: .board, outcome: .passed("The board route returned a valid response.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .board, outcome: .failed(errorText(error))))
        }

        do {
            let fetched = try await client.listAgents(token: token, requests: probeRequests)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            agents = fetched
            agentsFeed = NativeFeedState(status: .live, fetchedAt: nowStamp(), error: nil)
            probeResults.append(.init(probe: .agents, outcome: .passed("The agents route returned a valid response.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .agents, outcome: .failed(errorText(error))))
        }

        do {
            _ = try await client.listBoardEvents(token: token, limit: 1)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .events, outcome: .passed("One board-events page loaded.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .events, outcome: .failed(errorText(error))))
        }

        do {
            _ = try await client.listBoardOutputs(
                token: token,
                tasks: probeRequests,
                runsByTask: taskDetailStates.mapValues(\.runs),
                limit: 1)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .outputs, outcome: .passed("One output-list page loaded.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .outputs, outcome: .failed(errorText(error))))
        }
        readVerificationReport = NativeReadVerificationReport(environmentID: scope, results: probeResults)
    }

    func enableVerifiedCapabilities() {
        guard canEnableVerifiedCapabilities,
              let report = readVerificationReport,
              let index = registry.environments.firstIndex(where: { $0.id == report.environmentID }) else { return }
        registry.environments[index] = NativeCapabilityPosture.enable(
            registry.environments[index],
            report: report,
            verifiedAt: nowStamp())
        store.saveRegistry(registry)
        if !report.eventsAvailable {
            boardEvents = []
            notifications = []
            notificationsNextBefore = nil
            notificationsUnreadCount = 0
            notificationsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
        }
        if !report.outputsAvailable {
            boardOutputs = []
            outputsNextBefore = nil
            outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            outputContents = [:]
            outputErrors = [:]
        }
        if !report.eventsAvailable || !report.outputsAvailable {
            for requestID in Array(taskDetailStates.keys) {
                guard var detail = taskDetailStates[requestID] else { continue }
                if !report.eventsAvailable {
                    detail.events = []
                    detail.nextBefore = nil
                    detail.eventsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                }
                if !report.outputsAvailable {
                    detail.outputs = []
                    detail.outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                }
                taskDetailStates[requestID] = detail
            }
        }
    }

    func returnToReadOnly() {
        guard let entry = activeEnvironment,
              let index = registry.environments.firstIndex(where: { $0.id == entry.id }) else { return }
        registry.environments[index] = NativeCapabilityPosture.revoke(registry.environments[index])
        store.saveRegistry(registry)
    }

    private func capabilityVerificationConfigurationIsCurrent(
        environmentID: String,
        bridgeUrl: String,
        token: String,
        identityID: String
    ) -> Bool {
        guard source == .environment(id: environmentID),
              let current = registry.entry(id: environmentID) else { return false }
        return current.bridgeUrl == bridgeUrl
            && current.identity?.id == identityID
            && (KeychainStore.token(for: environmentID) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines) == token
    }

    private var currentScope: String {
        if case .demo = source { return "demo" }
        return activeEnvironment?.id ?? "demo"
    }

    private func clearScopedContent() {
        taskDetailStates = [:]
        boardOutputs = []
        outputsNextBefore = nil
        outputsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        outputContents = [:]
        outputErrors = [:]
        boardEvents = []
        notifications = []
        notificationsNextBefore = nil
        notificationsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        notificationsUnreadCount = 0
        agents = []
        agentsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
    }

    func loadAgents() async {
        if source == .demo {
            agents = DemoBoard.agents
            agentsFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            return
        }
        guard let entry = activeEnvironment else { return }
        let scope = entry.id
        let cached = store.loadCached(NativeAgentsCache.self, bucket: "agents", scope: scope)
        if let cached {
            agents = cached.agents
            agentsFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
        }
        isLoadingAgents = true
        defer { isLoadingAgents = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let fetched = try await client.listAgents(
                token: KeychainStore.token(for: entry.id) ?? "",
                requests: requests)
            guard currentScope == scope else { return }
            let stamp = nowStamp()
            agents = fetched
            agentsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(NativeAgentsCache(agents: fetched, fetchedAt: stamp), bucket: "agents", scope: scope)
        } catch {
            guard currentScope == scope else { return }
            agentsFeed = NativeFeedState(
                status: cached == nil ? .offline : .cached,
                fetchedAt: cached?.fetchedAt,
                error: errorText(error))
        }
    }

    func loadBoardOutputs() async {
        if source == .demo {
            boardOutputs = DemoBoard.outputs
            outputsNextBefore = nil
            outputsFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            return
        }
        guard let entry = activeEnvironment else { return }
        guard capabilities.outputs.list else {
            boardOutputs = []
            outputsNextBefore = nil
            outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            return
        }
        let scope = entry.id
        let cached = store.loadCached(NativeOutputsCache.self, bucket: "outputs", scope: scope)
        if let cached {
            boardOutputs = cached.outputs
            outputsNextBefore = cached.nextBefore
            outputsFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
        }
        isLoadingOutputs = true
        defer { isLoadingOutputs = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let fetched = try await client.listBoardOutputs(
                token: KeychainStore.token(for: entry.id) ?? "",
                tasks: requests,
                runsByTask: taskDetailStates.mapValues(\.runs),
                limit: 100)
            guard currentScope == scope, capabilities.outputs.list else { return }
            boardOutputs = fetched.outputs
            outputsNextBefore = fetched.nextBefore
            let stamp = nowStamp()
            outputsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(
                NativeOutputsCache(outputs: fetched.outputs, nextBefore: fetched.nextBefore, fetchedAt: stamp),
                bucket: "outputs",
                scope: scope)
        } catch {
            guard currentScope == scope else { return }
            guard capabilities.outputs.list else {
                outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                return
            }
            outputsFeed = NativeFeedState(
                status: cached == nil ? .offline : .cached,
                fetchedAt: cached?.fetchedAt,
                error: errorText(error))
        }
    }

    func loadMoreBoardOutputs() async {
        guard let before = outputsNextBefore,
              case .environment(let scope) = source,
              capabilities.outputs.list,
              !isLoadingOutputs,
              let entry = activeEnvironment else { return }
        isLoadingOutputs = true
        defer { isLoadingOutputs = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let page = try await client.listBoardOutputs(
                token: KeychainStore.token(for: entry.id) ?? "",
                tasks: requests,
                runsByTask: taskDetailStates.mapValues(\.runs),
                limit: 100,
                before: before)
            guard currentScope == scope, capabilities.outputs.list else { return }
            boardOutputs.append(contentsOf: page.outputs)
            outputsNextBefore = page.nextBefore
            let stamp = nowStamp()
            outputsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(
                NativeOutputsCache(outputs: boardOutputs, nextBefore: page.nextBefore, fetchedAt: stamp),
                bucket: "outputs",
                scope: scope)
        } catch {
            guard capabilities.outputs.list else {
                boardOutputs = []
                outputsNextBefore = nil
                outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                return
            }
            outputsFeed.error = errorText(error)
        }
    }

    func loadOutputContent(taskID: String, outputID: String) async {
        let key = outputContentKey(taskID: taskID, outputID: outputID)
        guard outputContents[key] == nil else { return }
        let output = boardOutputs.first { $0.id == outputID && $0.taskId == taskID }
            ?? taskDetailStates[taskID]?.outputs.first { $0.id == outputID }
        guard let output, output.available else { return }
        if source == .demo {
            let content = DemoBoard.outputContent(taskID: taskID, outputID: outputID)
            outputContents[key] = content
            if content.missing { markOutputMissing(taskID: taskID, outputID: outputID) }
            return
        }
        guard capabilities.outputs.preview else {
            outputErrors[key] = "Output previews are not enabled for this environment."
            return
        }
        guard connection == .live, let entry = activeEnvironment else {
            outputErrors[key] = "The bridge is not LIVE. Refresh the connection before loading this preview."
            return
        }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let content = try await client.getOutputContent(
                taskID: taskID,
                outputID: outputID,
                token: KeychainStore.token(for: entry.id) ?? "")
            guard currentScope == entry.id, capabilities.outputs.preview else { return }
            outputContents[key] = content
            outputErrors[key] = nil
            if content.missing { markOutputMissing(taskID: taskID, outputID: outputID) }
        } catch {
            guard currentScope == entry.id, capabilities.outputs.preview else { return }
            outputErrors[key] = errorText(error)
        }
    }

    func outputContent(taskID: String, outputID: String) -> HermesOutputContent? {
        outputContents[outputContentKey(taskID: taskID, outputID: outputID)]
    }

    func outputContentError(taskID: String, outputID: String) -> String? {
        outputErrors[outputContentKey(taskID: taskID, outputID: outputID)]
    }

    func loadBoardEvents() async {
        if source == .demo {
            boardEvents = DemoBoard.boardEvents
            notificationsNextBefore = nil
            notificationsFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            notifications = deriveNotifications(events: boardEvents)
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
            return
        }
        guard let entry = activeEnvironment else { return }
        guard capabilities.execution.events else {
            boardEvents = []
            notifications = []
            notificationsNextBefore = nil
            notificationsUnreadCount = 0
            notificationsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            return
        }
        let scope = entry.id
        let cached = store.loadCached(NativeEventsCache.self, bucket: "events", scope: scope)
        if let cached {
            boardEvents = cached.events
            notificationsNextBefore = cached.nextBefore
            notifications = deriveNotifications(events: cached.events)
            notificationsFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
        }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let page = try await client.listBoardEvents(
                token: KeychainStore.token(for: entry.id) ?? "",
                limit: 50)
            guard currentScope == scope else { return }
            boardEvents = page.events
            notifications = deriveNotifications(events: page.events)
            notificationsNextBefore = page.nextBefore
            let stamp = nowStamp()
            notificationsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(
                NativeEventsCache(events: page.events, nextBefore: page.nextBefore, fetchedAt: stamp),
                bucket: "events",
                scope: scope)
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
        } catch {
            guard currentScope == scope else { return }
            notificationsFeed = NativeFeedState(
                status: cached == nil ? .offline : .cached,
                fetchedAt: cached?.fetchedAt,
                error: errorText(error))
        }
    }

    func loadMoreNotifications() async {
        guard let before = notificationsNextBefore,
              capabilities.execution.events,
              !isLoadingNotifications else { return }
        let scope = currentScope
        guard case .environment(let environmentID) = source,
              let entry = activeEnvironment else { return }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let page = try await client.listBoardEvents(
                token: KeychainStore.token(for: environmentID) ?? "",
                limit: 50,
                before: before)
            guard currentScope == scope else { return }
            boardEvents.append(contentsOf: page.events)
            notifications = deriveNotifications(events: boardEvents)
            notificationsNextBefore = page.nextBefore
            let stamp = nowStamp()
            notificationsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(
                NativeEventsCache(events: boardEvents, nextBefore: page.nextBefore, fetchedAt: stamp),
                bucket: "events",
                scope: environmentID)
            updateUnreadCount()
        } catch {
            notificationsFeed.error = errorText(error)
        }
    }

    func markNotificationsRead() {
        guard let newestEventID = boardEvents.map(\.eventId).max() else { return }
        notificationCursors.write(eventId: newestEventID, scope: currentScope)
        updateUnreadCount()
    }

    private func initializeNotificationCursorIfNeeded() {
        guard notificationCursors.read(scope: currentScope) == nil,
              let newestEventID = boardEvents.map(\.eventId).max() else { return }
        notificationCursors.write(eventId: newestEventID, scope: currentScope)
    }

    private func updateUnreadCount() {
        notificationsUnreadCount = countUnread(
            notifications: notifications,
            cursor: notificationCursors.read(scope: currentScope))
    }

    func loadTaskDetail(requestID: String, initialRequest: HermesRequest? = nil) async {
        if source == .demo {
            guard let detail = DemoBoard.taskDetail(id: requestID) else {
                taskDetailStates[requestID] = .empty(request: nil, loading: false)
                return
            }
            let events = DemoBoard.taskEvents(for: requestID)
            taskDetailStates[requestID] = NativeTaskDetailState(
                request: detail.request,
                detail: detail,
                runs: DemoBoard.runs(for: requestID),
                comments: DemoBoard.comments(for: requestID),
                events: events,
                nextBefore: nil,
                outputs: DemoBoard.taskOutputs(for: requestID),
                agents: DemoBoard.agents,
                detailFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                runsFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                commentsFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                eventsFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                outputsFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                agentsFeed: NativeFeedState(status: .demo, fetchedAt: nil, error: nil),
                isLoading: false)
            return
        }

        guard let entry = activeEnvironment else {
            taskDetailStates[requestID] = .empty(request: initialRequest, loading: false)
            return
        }
        let scope = entry.id
        let cached = store.loadCached(NativeTaskDetailCache.self, bucket: "task-detail", scope: scope, item: requestID)
        var state = NativeTaskDetailState.empty(
            request: cached?.request ?? initialRequest,
            loading: true)
        if let cached {
            let cachedFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
            state.detail = cached.detail
            state.runs = cached.runs
            state.comments = cached.comments
            state.events = cached.events
            state.nextBefore = cached.nextBefore
            state.outputs = cached.outputs
            state.agents = cached.agents
            state.detailFeed = cachedFeed
            state.runsFeed = cachedFeed
            state.commentsFeed = cachedFeed
            state.eventsFeed = capabilities.execution.events
                ? cachedFeed
                : NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            state.outputsFeed = capabilities.outputs.list
                ? cachedFeed
                : NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            state.agentsFeed = cachedFeed
        }
        if !capabilities.outputs.list {
            state.outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            state.outputs = []
        }
        if !capabilities.execution.events {
            state.events = []
            state.nextBefore = nil
            state.eventsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
        }
        taskDetailStates[requestID] = state

        let client: BridgeClient
        do {
            client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
        } catch {
            state.detailFeed = NativeFeedState(status: cached == nil ? .offline : .cached, fetchedAt: cached?.fetchedAt, error: errorText(error))
            state.isLoading = false
            taskDetailStates[requestID] = state
            return
        }

        do {
            let detail = try await client.getTaskDetail(
                requestID,
                token: KeychainStore.token(for: entry.id) ?? "")
            guard currentScope == scope else { return }
            guard let detail else {
                store.removeCached(bucket: "task-detail", scope: scope, item: requestID)
                taskDetailStates[requestID] = .empty(request: nil, loading: false)
                taskDetailStates[requestID]?.detailFeed = NativeFeedState(status: .live, fetchedAt: nowStamp(), error: nil)
                return
            }
            state.detail = detail
            state.request = detail.request
            state.detailFeed = NativeFeedState(status: .live, fetchedAt: nowStamp(), error: nil)
        } catch {
            guard currentScope == scope else { return }
            state.detailFeed = NativeFeedState(
                status: cached == nil ? .offline : .cached,
                fetchedAt: cached?.fetchedAt,
                error: errorText(error))
        }

        let token = KeychainStore.token(for: entry.id) ?? ""
        let runsTask = Task { try await client.listRuns(taskID: requestID, token: token) }
        let commentsTask = Task { try await client.listTaskComments(taskID: requestID, token: token) }
        let eventsTask: Task<HermesTaskEventPage, Error>? = capabilities.execution.events
            ? Task { try await client.listTaskEvents(taskID: requestID, token: token, limit: 25) }
            : nil
        let boardRequests = requests
        let agentsTask = Task { try await client.listAgents(token: token, requests: boardRequests) }
        let detailRequest = state.request
        let detailRuns = state.runs
        let outputsTask: Task<[HermesOutput]?, Error>? = capabilities.outputs.list
            ? Task {
                try await client.listTaskOutputs(
                    taskID: requestID,
                    token: token,
                    request: detailRequest,
                    runs: detailRuns)
            }
            : nil

        let runsResult = await captureRead { try await runsTask.value }
        let commentsResult = await captureRead { try await commentsTask.value }
        let eventsResult: Result<HermesTaskEventPage, Error>? = if let eventsTask {
            await captureRead { try await eventsTask.value }
        } else {
            nil
        }
        let agentsResult = await captureRead { try await agentsTask.value }
        let outputsResult: Result<[HermesOutput]?, Error>? = if let outputsTask {
            await captureRead { try await outputsTask.value }
        } else {
            nil
        }
        guard currentScope == scope else { return }

        let stamp = nowStamp()
        applyResult(runsResult, cachedAt: cached?.fetchedAt, fetchedAt: stamp, value: \.runs, feed: \.runsFeed, to: &state)
        applyResult(commentsResult, cachedAt: cached?.fetchedAt, fetchedAt: stamp, value: \.comments, feed: \.commentsFeed, to: &state)
        if capabilities.execution.events, let eventsResult {
            switch eventsResult {
            case .success(let page):
                state.events = page.events
                state.nextBefore = page.nextBefore
                state.eventsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            case .failure(let error):
                state.eventsFeed = NativeFeedState(status: cached == nil ? .offline : .cached, fetchedAt: cached?.fetchedAt, error: errorText(error))
            }
        } else {
            state.events = []
            state.nextBefore = nil
            state.eventsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
        }
        applyResult(agentsResult, cachedAt: cached?.fetchedAt, fetchedAt: stamp, value: \.agents, feed: \.agentsFeed, to: &state)
        if capabilities.outputs.list, let outputsResult {
            switch outputsResult {
            case .success(let items):
                state.outputs = items ?? []
                state.outputsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            case .failure(let error):
                state.outputsFeed = NativeFeedState(status: cached == nil ? .offline : .cached, fetchedAt: cached?.fetchedAt, error: errorText(error))
            }
        } else {
            state.outputs = []
            state.outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
        }
        state.isLoading = false
        taskDetailStates[requestID] = state
        let cache = NativeTaskDetailCache(
            request: state.request,
            detail: state.detail,
            runs: state.runs,
            comments: state.comments,
            events: capabilities.execution.events ? state.events : (cached?.events ?? []),
            nextBefore: capabilities.execution.events ? state.nextBefore : cached?.nextBefore,
            outputs: capabilities.outputs.list ? state.outputs : (cached?.outputs ?? []),
            agents: state.agents,
            fetchedAt: stamp)
        store.saveCached(cache, bucket: "task-detail", scope: scope, item: requestID)
    }

    func loadMoreTaskEvents(requestID: String) async {
        guard var state = taskDetailStates[requestID],
              let before = state.nextBefore,
              capabilities.execution.events,
              case .environment(let scope) = source,
              let entry = activeEnvironment else { return }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let page = try await client.listTaskEvents(
                taskID: requestID,
                token: KeychainStore.token(for: entry.id) ?? "",
                limit: 25,
                before: before)
            guard currentScope == scope else { return }
            state.events.append(contentsOf: page.events)
            state.nextBefore = page.nextBefore
            let stamp = nowStamp()
            state.eventsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            taskDetailStates[requestID] = state
            saveTaskDetailCache(requestID: requestID, state: state, scope: scope, fetchedAt: stamp)
        } catch {
            state.eventsFeed.error = errorText(error)
            taskDetailStates[requestID] = state
        }
    }

    // MARK: - Verified bridge writes

    func createRequest(
        title: String,
        assignee: String,
        tenant: String?,
        idempotencyKey: String,
        environmentID: String
    ) async {
        await performWrite(.create, environmentID: environmentID) { client, token, environmentName in
            let taskID = try await client.createTask(
                title: title,
                assignee: assignee,
                tenant: tenant,
                idempotencyKey: idempotencyKey,
                token: token)
            return "Request \(taskID) created on \(environmentName)."
        }
    }

    func addComment(taskID: String, text: String, environmentID: String) async {
        await performWrite(.comment, environmentID: environmentID) { client, token, environmentName in
            try await client.addComment(taskID: taskID, text: text, token: token)
            return "Comment added on \(environmentName)."
        }
    }

    func holdTask(taskID: String, reason: String, environmentID: String) async {
        await performWrite(.hold, environmentID: environmentID) { client, token, environmentName in
            try await client.holdTask(taskID: taskID, reason: reason, token: token)
            return "Task held on \(environmentName)."
        }
    }

    func approveAndResume(taskID: String, comment: String, environmentID: String) async {
        await performWrite(.approveAndResume, environmentID: environmentID) { client, token, environmentName in
            try await client.approveAndResume(taskID: taskID, comment: comment, token: token)
            return "Task approved and resumed on \(environmentName)."
        }
    }

    func reassignTask(taskID: String, assignee: String, environmentID: String) async {
        await performWrite(.reassign, environmentID: environmentID) { client, token, environmentName in
            try await client.reassignTask(taskID: taskID, assignee: assignee, token: token)
            return "Task reassigned on \(environmentName)."
        }
    }

    func withdrawTask(taskID: String, environmentID: String) async {
        await performWrite(.withdraw, environmentID: environmentID) { client, token, environmentName in
            try await client.withdrawTask(taskID: taskID, token: token)
            return "Task withdrawn on \(environmentName)."
        }
    }

    func stopTask(taskID: String, environmentID: String) async {
        await performWrite(.stop, environmentID: environmentID) { client, token, environmentName in
            try await client.stopTask(taskID: taskID, token: token)
            return "Task stopped on \(environmentName)."
        }
    }

    private func performWrite(
        _ action: NativeWriteAction,
        environmentID: String,
        operation: (BridgeClient, String, String) async throws -> String
    ) async {
        clearWriteFeedback()
        guard activeEnvironment?.id == environmentID else {
            writeError = "The selected environment changed. Reopen this action before confirming it."
            return
        }
        guard canWrite(action), let entry = activeEnvironment else {
            writeError = writeReadinessMessage
            return
        }
        let token = KeychainStore.token(for: entry.id) ?? ""
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            writeError = "No bridge token is saved for \(entry.name). Add its token in Settings before writing."
            return
        }

        isWriting = true
        defer { isWriting = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
            let successMessage = try await operation(client, token, entry.name)
            guard source == .environment(id: entry.id) else { return }
            await refresh()
            guard source == .environment(id: entry.id) else { return }
            if connection == .live {
                writeNotice = successMessage
            } else {
                writeError = "The bridge accepted the write, but the updated board could not be confirmed: \(statusDetail)"
            }
        } catch {
            guard source == .environment(id: entry.id) else { return }
            writeError = (error as? BridgeError)?.description ?? error.localizedDescription
        }
    }

    // MARK: - Read path

    func refresh() async {
        switch source {
        case .demo:
            requests = DemoBoard.requests
            agents = DemoBoard.agents
            agentsFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            connection = .simulated
            identityState = .unverified
            bridgeIdentity = nil
            fetchedAt = nil
            statusDetail = "Demo data — not your real board. No bridge is contacted."
            return
        case .environment(let id):
            guard let entry = registry.entry(id: id) else {
                requests = []
                connection = .offline
                statusDetail = "This environment was removed. Choose another source in Settings."
                return
            }
            await refreshEnvironment(entry)
        }
    }

    private func refreshEnvironment(_ entry: EnvironmentEntry) async {
        isRefreshing = true
        defer { isRefreshing = false }

        let client: BridgeClient
        do {
            client = try BridgeClient(bridgeUrl: entry.bridgeUrl)
        } catch {
            connection = .offline
            statusDetail = "We couldn't prepare the bridge connection. Details: \((error as? BridgeError)?.description ?? error.localizedDescription)"
            requests = store.loadCachedBoard(environmentId: entry.id)?.requests ?? []
            if !requests.isEmpty { connection = .cached }
            return
        }

        // Health first: the identity handshake rides on it, and it is
        // unauthenticated by design.
        if let health = try? await client.fetchHealth() {
            applyHealth(health, to: entry)
        }

        let token = KeychainStore.token(for: entry.id) ?? ""
        do {
            let board = try await client.fetchBoard(token: token)
            requests = board
            connection = .live
            let stamp = ISO8601DateFormatter().string(from: Date())
            fetchedAt = stamp
            store.saveCachedBoard(environmentId: entry.id, requests: board, fetchedAt: stamp)
            statusDetail = "The board for \(entry.name) was checked just now."
        } catch {
            let detail = (error as? BridgeError)?.description ?? error.localizedDescription
            if let cached = store.loadCachedBoard(environmentId: entry.id) {
                requests = cached.requests
                fetchedAt = cached.fetchedAt
                connection = .cached
                statusDetail = "We couldn't reach the bridge. Showing the last board we saved. Details: \(detail)"
            } else {
                requests = []
                connection = .offline
                statusDetail = "We couldn't reach the bridge, and no saved board is available. Details: \(detail)"
            }
        }
    }

    /// Records a bridge's identity on first sight and recomputes the
    /// handshake state. A recorded identity is never overwritten by a
    /// different one — that difference is exactly the mismatch state.
    private func applyHealth(_ health: BridgeHealth, to entry: EnvironmentEntry) {
        bridgeIdentity = health.identity
        identityState = classifyIdentity(recorded: entry.identity, reported: health.identity)
        if let reported = health.identity, entry.identity == nil,
           let index = registry.environments.firstIndex(where: { $0.id == entry.id }) {
            registry.environments[index].identity = reported
            store.saveRegistry(registry)
            identityState = classifyIdentity(recorded: reported, reported: reported)
        }
        if identityState != .verified {
            readVerificationReport = nil
            boardOutputs = []
            outputsNextBefore = nil
            outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            outputContents = [:]
            outputErrors = [:]
            for requestID in Array(taskDetailStates.keys) {
                guard var detail = taskDetailStates[requestID] else { continue }
                detail.outputs = []
                detail.outputsFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                taskDetailStates[requestID] = detail
            }
        }
    }

    private func applyResult<Value>(
        _ result: Result<Value, Error>,
        cachedAt: String?,
        fetchedAt: String,
        value: WritableKeyPath<NativeTaskDetailState, Value>,
        feed: WritableKeyPath<NativeTaskDetailState, NativeFeedState>,
        to state: inout NativeTaskDetailState
    ) {
        switch result {
        case .success(let fetched):
            state[keyPath: value] = fetched
            state[keyPath: feed] = NativeFeedState(status: .live, fetchedAt: fetchedAt, error: nil)
        case .failure(let error):
            state[keyPath: feed] = NativeFeedState(
                status: cachedAt == nil ? .offline : .cached,
                fetchedAt: cachedAt,
                error: errorText(error))
        }
    }

    private func saveTaskDetailCache(
        requestID: String,
        state: NativeTaskDetailState,
        scope: String,
        fetchedAt: String
    ) {
        store.saveCached(
            NativeTaskDetailCache(
                request: state.request,
                detail: state.detail,
                runs: state.runs,
                comments: state.comments,
                events: state.events,
                nextBefore: state.nextBefore,
                outputs: state.outputs,
                agents: state.agents,
                fetchedAt: fetchedAt),
            bucket: "task-detail",
            scope: scope,
            item: requestID)
    }

    private func markOutputMissing(taskID: String, outputID: String) {
        if let index = boardOutputs.firstIndex(where: { $0.id == outputID && $0.taskId == taskID }) {
            boardOutputs[index].available = false
        }
        if var state = taskDetailStates[taskID],
           let index = state.outputs.firstIndex(where: { $0.id == outputID }) {
            state.outputs[index].available = false
            taskDetailStates[taskID] = state
        }
    }

    private func outputContentKey(taskID: String, outputID: String) -> String {
        "\(taskID):\(outputID)"
    }

    private func nowStamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private func errorText(_ error: Error) -> String {
        (error as? BridgeError)?.description ?? error.localizedDescription
    }

    private func captureRead<Value>(
        _ operation: () async throws -> Value
    ) async -> Result<Value, Error> {
        do {
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }
}
