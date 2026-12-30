import Foundation
import UserNotifications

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
    @Published private(set) var registry: EnvironmentRegistry {
        didSet {
            if oldValue != registry { invalidateOfficeScreenModel() }
        }
    }
    @Published private(set) var source: DataSource {
        didSet {
            if oldValue != source {
                invalidateRosterScreenModel()
                invalidateOfficeScreenModel()
            }
        }
    }
    @Published private(set) var appearance: AppAppearance
    @Published private(set) var frequentlyOpenedEnabled = false
    @Published private(set) var soundsEnabled = false
    @Published private(set) var frequentlyOpenedRecords: [String: NativeFocusRecord] = [:]

    @Published private(set) var requests: [HermesRequest] = [] {
        didSet {
            if oldValue != requests {
                invalidateRosterScreenModel()
                invalidateOfficeScreenModel()
                invalidateBoardScreenModel()
            }
        }
    }
    @Published private(set) var connection: ConnectionState = .offline
    @Published private(set) var identityState: IdentityState = .unverified {
        didSet {
            if oldValue != identityState { invalidateOfficeScreenModel() }
        }
    }
    @Published private(set) var bridgeIdentity: BridgeIdentity?
    /// How the connection's contract version compares with this app's, from the
    /// last answered health check; nil until one is answered for this connection.
    @Published private(set) var bridgeProtocol: BridgeProtocolStatus?
    @Published private(set) var fetchedAt: String?
    @Published private(set) var statusDetail: String = "No tasks have loaded yet."
    @Published private(set) var isRefreshing = false
    @Published private(set) var isWriting = false
    @Published private(set) var writeNotice: String?
    @Published private(set) var writeError: String?
    @Published private(set) var taskDetailStates: [String: NativeTaskDetailState] = [:]
    @Published private(set) var boardOutputs: [HermesOutput] = [] {
        didSet {
            if oldValue != boardOutputs { invalidateOfficeScreenModel() }
        }
    }
    @Published private(set) var outputsNextBefore: String?
    @Published private(set) var outputsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil) {
        didSet {
            if hasLoaded(oldValue.status) != hasLoaded(outputsFeed.status) {
                invalidateOfficeScreenModel()
            }
        }
    }
    @Published private(set) var isLoadingOutputs = false
    @Published private(set) var outputContents: [String: HermesOutputContent] = [:]
    private(set) var outputTextSummaries: [String: OutputPlainTerms] = [:]
    @Published private(set) var outputErrors: [String: String] = [:]
    @Published private(set) var outputProvenances: [String: HermesOutputProvenance] = [:]
    @Published private(set) var outputProvenanceStates: [String: OutputProvenanceLoadState] = [:]
    @Published private(set) var pressureSnapshot: NativePressureSnapshot?
    @Published private(set) var pressureLoadState: NativePressureLoadState = .idle
    @Published private(set) var addonsSnapshot: NativeAddonsSnapshot?
    @Published private(set) var addonsLoadState: NativeAddonsLoadState = .idle
    @Published private(set) var addonsFetchedAt: String?
    @Published private(set) var addonsMessage: String?
    @Published private(set) var recordedActivityWindow: RecordedActivityWindow?
    @Published private(set) var recordedActivitySupport: RecordedActivitySupport = .unchecked
    @Published private(set) var recordedActivityLoadState: RecordedActivityLoadState = .idle
    @Published private(set) var recordedActivityMessage: String?
    @Published private(set) var boardEvents: [HermesBoardEvent] = [] {
        didSet {
            if oldValue != boardEvents {
                invalidateOfficeScreenModel()
                invalidateBoardScreenModel()
            }
        }
    }
    @Published private(set) var notifications: [HermesNotification] = []
    @Published private(set) var notificationsNextBefore: String?
    @Published private(set) var notificationsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil) {
        didSet {
            if hasLoaded(oldValue.status) != hasLoaded(notificationsFeed.status) {
                invalidateOfficeScreenModel()
                invalidateBoardScreenModel()
            }
        }
    }
    @Published private(set) var notificationsUnreadCount = 0
    @Published private(set) var isLoadingNotifications = false
    @Published private(set) var pushPermissionState: NativePushPermissionState = .notAsked
    @Published private(set) var pushDeviceEnabled = false
    @Published private(set) var pushRegistrationStates: [String: NativePushRegistrationState] = [:]
    @Published private(set) var pendingPushDestination: NativePushTapDestination?
    @Published private(set) var pushNotice: String?
    @Published private(set) var agents: [HermesAgent] = [] {
        didSet {
            if oldValue != agents {
                invalidateRosterScreenModel()
                invalidateOfficeScreenModel()
            }
        }
    }
    @Published private(set) var agentsFeed = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
    @Published private(set) var isLoadingAgents = false
    @Published private(set) var isVerifyingReads = false
    @Published private(set) var readVerificationReport: NativeReadVerificationReport?
    @Published private(set) var eventStreamState: EventStreamState = .off
    private(set) var eventStreamStateAssignmentCount = 0

    private let store: RegistryStore
    private let savedToken: (String) -> String?
    private let reconnectDelay: (Int) -> TimeInterval
    private let appearanceStore: AppearancePreferenceStore
    private let localFeatureStore: NativeLocalFeatureStore
    private let pushPreferenceStore: NativePushPreferenceStore
    private let pushRegistrationClient = NativePushRegistrationClient()
    private let notificationCursors: NotificationCursorStore
    private let eventStreamCursors: EventStreamCursorStore
    private let notificationPermission: () async -> UNAuthorizationStatus
    private let eventStreamTransport: EventStreamTransport
    private var rosterDataRevision: UInt64 = 0
    private var officeDataRevision: UInt64 = 0
    private var boardDataRevision: UInt64 = 0
    private var rosterModelCache = RevisionedModelCache<UInt64, AgentRosterScreenModel>()
    private var officeModelCache = RevisionedModelCache<UInt64, NativeOfficeScreenModel>()
    private var boardModelCache = RevisionedModelCache<NativeBoardModelCacheKey, NativeBoardScreenModel>()
    private var eventStreamTask: Task<Void, Never>?
    private var fallbackRefreshTask: Task<Void, Never>?
    private var quietBoardRefreshTask: Task<Void, Never>?
    /// Waits for a connection that did not answer, then opens it again.
    private var connectionRetryTask: Task<Void, Never>?
    private var connectionRetryAttempt = 0
    /// The last board read was refused, or could never be sent, so asking
    /// again would not change the answer.
    private var boardReadWasRefused = false
    private var eventBatchFlushTask: Task<Void, Never>?
    private var eventRefetchTask: Task<Void, Never>?
    private var eventStreamGeneration = 0
    private var pressureGeneration = 0
    private var addonsGeneration = 0
    private var outputProvenanceGeneration = 0
    private var recordedActivityGeneration = 0
    private var outputProvenanceRequestGenerations: [String: Int] = [:]
    private var applicationIsActive = false
    private var pushDeviceToken: String?
    private var registeredPushTokens: [String: String] = [:]
    private var registeredPushSettings: [String: NativePushConnectionSettings] = [:]
    private var healthReceivedEnvironmentID: String?
    private var authBlockedEnvironmentIDs: Set<String> = []
    private var unsupportedEnvironmentIDs: Set<String> = []
    private var streamConfiguration: EventStreamConfiguration?
    private var streamCursor: EventStreamCursor?
    private var lastAppliedStreamSequence: Int64?
    private var pendingStreamMessages: [EventStreamMessage] = []
    private var dirtyStreamSurfaces: Set<EventStreamDirtySurface> = []
    private var streamHelloReceived = false
    private var streamActivityReceived = false
    private var streamResyncRequested = false
    private var cancelCurrentStream: (() -> Void)?
    private var isRefetchingStreamChanges = false

    private struct EventStreamConfiguration: Equatable {
        var environmentID: String
        var bridgeURL: String
        var token: String
        var identityID: String?
        var authKind: BridgeAuthKind
    }

    private struct NativeReadConfiguration: Equatable {
        var environmentID: String
        var bridgeURL: String
        var token: String
        var identityID: String
        var authKind: BridgeAuthKind
    }

    private enum EventStreamConnectionResult {
        case closed(successfullyStreamed: Bool)
        case resync
        case unsupported
        case unauthorized
        case transient
        case stopped
    }

    private enum EventStreamSnapshotResult {
        case applied
        case unsupported
        case unauthorized
        case transient
    }

    init(
        eventStreamTransport: EventStreamTransport = URLSessionEventStreamTransport(),
        localFeatureStore: NativeLocalFeatureStore = NativeLocalFeatureStore(),
        pushPreferenceStore: NativePushPreferenceStore = NativePushPreferenceStore(),
        registryStore: RegistryStore = RegistryStore(),
        notificationCursors: NotificationCursorStore = NotificationCursorStore(),
        eventStreamCursors: EventStreamCursorStore = EventStreamCursorStore(),
        notificationPermission: @escaping () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        savedToken: @escaping (String) -> String? = { KeychainStore.token(for: $0) },
        reconnectDelay: @escaping (Int) -> TimeInterval = {
            EventStreamSupervisor.backoffDelay(attempt: $0, randomUnit: Double.random(in: 0...1))
        }
    ) {
        self.store = registryStore
        self.notificationCursors = notificationCursors
        self.eventStreamCursors = eventStreamCursors
        self.notificationPermission = notificationPermission
        self.savedToken = savedToken
        self.reconnectDelay = reconnectDelay
        self.eventStreamTransport = eventStreamTransport
        self.localFeatureStore = localFeatureStore
        self.pushPreferenceStore = pushPreferenceStore
        self.pushDeviceEnabled = pushPreferenceStore.deviceEnabled
        let appearanceStore = AppearancePreferenceStore()
        self.appearanceStore = appearanceStore
        self.appearance = appearanceStore.load()
        let registry = store.loadRegistry()
        self.registry = registry
        let saved = store.loadDataSource()
        // A saved environment source whose entry is gone falls back to Demo.
        let selectedSource: DataSource
        if case .environment(let id) = saved, registry.entry(id: id) != nil {
            selectedSource = saved
        } else {
            selectedSource = .demo
        }
        self.source = selectedSource
        let environmentID = NativeLocalFeatureScope.environmentID(for: selectedSource)
        let featurePreferences = localFeatureStore.preferences(environmentID: environmentID)
        self.frequentlyOpenedEnabled = featurePreferences.frequentlyOpenedEnabled
        self.soundsEnabled = false
        localFeatureStore.setSoundsEnabled(false)
        self.frequentlyOpenedRecords = environmentID.map {
            localFeatureStore.records(environmentID: $0)
        } ?? [:]
        if let topic = Bundle.main.bundleIdentifier {
            self.pushDeviceToken = KeychainStore.pushDeviceToken(for: topic)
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
        guard let entry = activeEnvironment else { return "Choose an agent connection first." }
        // Viewing-only is not a blocker here: the checks below only
        // read, and what they can turn on for a viewing-only device
        // is documents, never changes (the approved level is applied
        // to the stored and the effective set alike).
        if connection != .live { return "Connect to your agents first. Current status: \(connection.label)." }
        if identityState == .mismatch { return "The connection reports a different identity from the one saved here." }
        if identityState != .verified { return "The connection hasn’t confirmed an identity." }
        guard let identity = entry.identity,
              bridgeIdentity?.id == identity.id else {
            return "This device hasn’t saved the matching connection identity yet. Check the connection first."
        }
        guard hasToken(for: entry.id) else {
            return entry.pairing == nil
                ? "Save this connection’s access token in Settings."
                : "This device’s approval is no longer saved here. Remove this connection and connect again."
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
        // What the computer approved for this device is the ceiling:
        // viewing-only stays viewing-only, and approval for changes
        // still needs the checking and explicit enablement above.
        return HermesCapabilities.applyingPairedAccess(
            entry.pairing?.scope, to: effective)
    }

    var canOpenRecordedActivity: Bool {
        source != .demo
            && capabilities.execution.events
            && recordedActivitySupport != .unsupported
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
            return "Demo data is read-only. No changes go to your agents."
        }
        if identityState == .mismatch {
            return "The connection reports a different identity from the one saved here. Changes aren’t allowed."
        }
        if identityState != .verified {
            return "The connection identity hasn’t been confirmed, so changes aren’t allowed."
        }
        if connection != .live {
            return "Changes need a connected agent. Current status: \(connection.label)."
        }
        if isWriting {
            return "A change is being sent."
        }
        if isRefreshing {
            return "Changes are paused while the work board refreshes."
        }
        if activeEnvironment?.verifiedCapabilities == nil {
            return "You can view this work board, but not change it until you allow changes."
        }
        return "This action isn’t available for this connection."
    }

    func clearWriteFeedback() {
        writeNotice = nil
        writeError = nil
    }

    // MARK: - Source selection

    func selectDemo() {
        stopNativeLiveUpdates()
        source = .demo
        readVerificationReport = nil
        clearWriteFeedback()
        clearScopedContent()
        store.saveDataSource(.demo)
        Task { await refresh() }
    }

    func selectEnvironment(id: String) {
        guard let entry = registry.entry(id: id) else { return }
        stopNativeLiveUpdates()
        source = .environment(id: id)
        readVerificationReport = nil
        registry.activeId = id
        store.saveRegistry(registry)
        store.saveDataSource(.environment(id: id))
        clearWriteFeedback()
        clearScopedContent()
        identityState = .unverified
        bridgeIdentity = nil
        bridgeProtocol = nil
        if let cached = store.loadCachedBoard(environmentId: id) {
            if requests != cached.requests { requests = cached.requests }
            fetchedAt = cached.fetchedAt
            connection = .cached
            statusDetail = "Showing the last board saved for \(entry.name)."
        } else {
            if !requests.isEmpty { requests = [] }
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

    /// Saves a connection the computer approved for this device, in
    /// read posture: approval for changes still needs the existing
    /// checking and explicit enablement, and viewing-only can never
    /// be raised here. The issued secret goes straight to the
    /// Keychain before the record exists; the record holds only the
    /// non-secret metadata. Returns the new entry's id, or nil when
    /// a connection for that computer already exists or the secret
    /// could not be stored — in which case nothing is saved.
    func addPairedEnvironment(_ success: PairingSuccess) -> String? {
        guard !PairingSession.conflicts(
            address: success.address,
            environmentId: success.identity?.id,
            with: registry.environments) else {
            return nil
        }
        let entry = EnvironmentEntry(
            id: UUID().uuidString,
            name: success.suggestedName,
            kind: "bridge",
            bridgeUrl: success.address,
            verifiedCapabilities: nil,
            identity: success.identity,
            pairing: success.metadata)
        guard KeychainStore.setToken(success.issuedSecret, for: entry.id) else {
            return nil
        }
        registry.environments.append(entry)
        store.saveRegistry(registry)
        return entry.id
    }

    /// Edits an environment. Changing the URL or token drops the
    /// recorded identity and the verified capability set — the new
    /// endpoint has earned nothing yet (mirrors the web client).
    func updateEnvironment(id: String, name: String, bridgeUrl: String, token: String?) {
        guard let index = registry.environments.firstIndex(where: { $0.id == id }) else { return }
        if registry.environments[index].pairing != nil {
            // A connection the computer approved keeps the address and
            // the secret it was issued; only its name here can change.
            // A different address means removing it and connecting again.
            registry.environments[index].name = name
            store.saveRegistry(registry)
            return
        }
        var entry = registry.environments[index]
        let currentToken = KeychainStore.token(for: id) ?? ""
        let endpointChanged = bridgeUrl != entry.bridgeUrl
            || (token != nil && token != currentToken)
        let previousEntry = entry
        let previousPushDeviceToken = pushDeviceToken
        let shouldUnregisterOldPush = endpointChanged
            && pushConnectionSettings(for: id).enabled
            && previousPushDeviceToken != nil
        if endpointChanged {
            registeredPushTokens.removeValue(forKey: id)
            registeredPushSettings.removeValue(forKey: id)
            pushRegistrationStates[id] = .needsConnection
        }
        entry.name = name
        entry.bridgeUrl = bridgeUrl
        if endpointChanged {
            eventStreamCursors.clear(environmentID: id)
            authBlockedEnvironmentIDs.remove(id)
            unsupportedEnvironmentIDs.remove(id)
            if source == .environment(id: id) {
                stopNativeLiveUpdates()
            }
            entry.identity = nil
            entry.verifiedCapabilities = nil
            readVerificationReport = nil
            store.clearCachedBoard(environmentId: id)
            clearWriteFeedback()
            if source == .environment(id: id) {
                clearArgonReadData()
                identityState = .unverified
                bridgeIdentity = nil
                bridgeProtocol = nil
                connection = .offline
                if !requests.isEmpty { requests = [] }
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
            Task {
                if shouldUnregisterOldPush, let previousPushDeviceToken {
                    await unregisterPush(
                        entry: previousEntry,
                        bridgeToken: currentToken,
                        deviceToken: previousPushDeviceToken,
                        updateState: true)
                }
                await refresh()
            }
        } else if shouldUnregisterOldPush, let previousPushDeviceToken {
            Task {
                await unregisterPush(
                    entry: previousEntry,
                    bridgeToken: currentToken,
                    deviceToken: previousPushDeviceToken,
                    updateState: true)
            }
        }
    }

    func removeEnvironment(id: String) {
        let pushWasRegistered = pushConnectionSettings(for: id).hasConfirmedRegistration
            || registeredPushTokens[id] != nil
        if let entry = registry.entry(id: id),
           let bridgeToken = KeychainStore.token(for: id),
           let deviceToken = pushDeviceToken {
            Task {
                await unregisterPush(
                    entry: entry,
                    bridgeToken: bridgeToken,
                    deviceToken: deviceToken,
                    updateState: false,
                    wasConfirmed: pushWasRegistered)
            }
        } else if pushWasRegistered {
            pushNotice = "Couldn’t turn off notifications for a removed connection."
        }
        pushPreferenceStore.removeConnectionSettings(environmentID: id)
        registeredPushTokens.removeValue(forKey: id)
        registeredPushSettings.removeValue(forKey: id)
        pushRegistrationStates.removeValue(forKey: id)
        localFeatureStore.removeEnvironmentData(environmentID: id)
        eventStreamCursors.clear(environmentID: id)
        authBlockedEnvironmentIDs.remove(id)
        unsupportedEnvironmentIDs.remove(id)
        if source == .environment(id: id) {
            stopNativeLiveUpdates()
        }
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
        !(savedToken(environmentId) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    func setAppearance(_ appearance: AppAppearance) {
        self.appearance = appearance
        appearanceStore.save(appearance)
    }

    var canEnablePushFromSettings: Bool {
        guard let entry = activeEnvironment,
              case .environment(let environmentID) = source else { return false }
        // The bridge sends notifications only to connections added
        // the original way, never to an approved device.
        return environmentID == entry.id
            && entry.pairing == nil
            && connection == .live
            && identityState == .verified
            && hasToken(for: entry.id)
    }

    var pushEnablementMessage: String? {
        guard !pushDeviceEnabled else { return nil }
        if source == .demo {
            return "Select and connect to an agent connection first. Demo never sends notifications."
        }
        guard let entry = activeEnvironment else {
            return "Add and select an agent connection before turning on notifications."
        }
        if entry.pairing != nil {
            return "Notifications aren’t available for a connection the computer approved for this device."
        }
        if connection != .live || identityState != .verified || !hasToken(for: entry.id) {
            return "Connect to this agent connection and confirm it before turning on notifications."
        }
        return nil
    }

    func pushConnectionSettings(for environmentID: String) -> NativePushConnectionSettings {
        pushPreferenceStore.connectionSettings(environmentID: environmentID)
    }

    func pushRegistrationState(for environmentID: String) -> NativePushRegistrationState {
        if registry.entry(id: environmentID)?.pairing != nil {
            return .unsupported
        }
        let settings = pushConnectionSettings(for: environmentID)
        if pushRegistrationStates[environmentID] == .turningOff {
            return .turningOff
        }
        if pushRegistrationStates[environmentID] == .removalFailed
            || settings.hasConfirmedRegistration && !pushDeviceEnabled {
            return .removalFailed
        }
        if source == .demo, settings.enabled { return .demo }
        guard pushDeviceEnabled, settings.enabled else { return .off }
        guard pushPermissionState == .allowed else { return .needsDevicePermission }
        return pushRegistrationStates[environmentID] ?? .needsConnection
    }

    func refreshPushPermissionState() async {
        pushPermissionState = NativePushPermissionState(authorizationStatus: await notificationPermission())
        if pushPermissionState != .allowed, pushDeviceEnabled, source != .demo {
            await setPushDeviceEnabled(false)
        }
    }

    func setPushDeviceEnabled(_ enabled: Bool) async {
        guard enabled else {
            pushPreferenceStore.setDeviceEnabled(false)
            pushDeviceEnabled = false
            await unregisterPushForEveryConnection()
            return
        }
        guard canEnablePushFromSettings else { return }

        await refreshPushPermissionState()
        if pushPermissionState == .notAsked {
            let allowed = (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert])) ?? false
            await refreshPushPermissionState()
            guard allowed, pushPermissionState == .allowed else { return }
        }
        guard pushPermissionState == .allowed else { return }

        pushPreferenceStore.setDeviceEnabled(true)
        pushDeviceEnabled = true
        guard NativePushAppDelegate.registerForRemoteNotifications() else {
            if let entry = activeEnvironment {
                pushRegistrationStates[entry.id] = .failed
            }
            return
        }
        if let entry = activeEnvironment, pushDeviceToken != nil {
            await registerPush(for: entry.id, force: true, requireActiveConnection: true)
        }
    }

    func setPushConnectionEnabled(_ enabled: Bool, environmentID: String) async {
        // Notifications are original-connections only: an approved
        // device can neither turn them on nor be unregistered over
        // the network, so any stale local flag is simply forgotten.
        if registry.entry(id: environmentID)?.pairing != nil {
            forgetPushLocally(environmentID: environmentID)
            return
        }
        var settings = pushConnectionSettings(for: environmentID)
        guard settings.enabled != enabled else { return }
        let mayBeRegistered = settings.hasConfirmedRegistration
            || registeredPushTokens[environmentID] != nil
        settings.enabled = enabled
        pushPreferenceStore.saveConnectionSettings(settings, environmentID: environmentID)
        guard enabled else {
            if mayBeRegistered { pushRegistrationStates[environmentID] = .turningOff }
            await unregisterPush(for: environmentID)
            return
        }
        guard pushDeviceEnabled, pushPermissionState == .allowed else {
            pushRegistrationStates[environmentID] = .needsDevicePermission
            return
        }
        guard source == .environment(id: environmentID),
              connection == .live,
              identityState == .verified else {
            pushRegistrationStates[environmentID] = .needsConnection
            return
        }
        if pushDeviceToken == nil {
            guard NativePushAppDelegate.registerForRemoteNotifications() else {
                pushRegistrationStates[environmentID] = .failed
                return
            }
            pushRegistrationStates[environmentID] = .settingUp
            return
        }
        await registerPush(for: environmentID, force: true, requireActiveConnection: true)
    }

    func setPushKindEnabled(
        _ enabled: Bool,
        kind: NativePushNotificationKind,
        environmentID: String
    ) {
        var settings = pushConnectionSettings(for: environmentID)
        guard settings.preferences.isEnabled(for: kind) != enabled else { return }
        settings.preferences.setEnabled(enabled, for: kind)
        savePushSettings(settings, environmentID: environmentID)
    }

    func setPushTaskNamesEnabled(_ enabled: Bool, environmentID: String) {
        var settings = pushConnectionSettings(for: environmentID)
        guard settings.showTaskNames != enabled else { return }
        settings.showTaskNames = enabled
        savePushSettings(settings, environmentID: environmentID)
    }

    func setPushApprovalTimeSensitive(_ enabled: Bool, environmentID: String) {
        var settings = pushConnectionSettings(for: environmentID)
        guard settings.preferences.timeSensitiveApproval != enabled else { return }
        settings.preferences.timeSensitiveApproval = enabled
        savePushSettings(settings, environmentID: environmentID)
    }

    func receivePushDeviceToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let topic = Bundle.main.bundleIdentifier,
              KeychainStore.setPushDeviceToken(trimmed, for: topic) else {
            for entry in registry.environments where pushConnectionSettings(for: entry.id).enabled {
                pushRegistrationStates[entry.id] = .failed
            }
            return
        }

        let previousToken = pushDeviceToken
        pushDeviceToken = trimmed
        if let previousToken, previousToken != trimmed {
            for entry in registry.environments where (
                pushConnectionSettings(for: entry.id).hasConfirmedRegistration
                    || registeredPushTokens[entry.id] != nil) {
                await unregisterPush(for: entry.id, deviceToken: previousToken)
            }
        }

        guard pushDeviceEnabled, pushPermissionState == .allowed else {
            return
        }
        guard source != .demo else {
            for entry in registry.environments where pushConnectionSettings(for: entry.id).enabled {
                pushRegistrationStates[entry.id] = .needsConnection
            }
            return
        }
        for entry in registry.environments where pushConnectionSettings(for: entry.id).enabled {
            guard pushRegistrationStates[entry.id] != .removalFailed else { continue }
            await registerPush(for: entry.id, force: true, requireActiveConnection: false)
        }
    }

    func receivePushRegistrationFailure() {
        guard let entry = activeEnvironment else { return }
        pushRegistrationStates[entry.id] = .failed
    }

    func handlePushNotificationTap(_ payload: NativePushPayload?) {
        pendingPushDestination = NativePushTapDestination(payload: payload)
    }

    func clearPendingPushDestination() {
        pendingPushDestination = nil
    }

    func clearPushNotice() {
        pushNotice = nil
    }

    func setFrequentlyOpenedEnabled(_ enabled: Bool) {
        guard let environmentID = NativeLocalFeatureScope.environmentID(for: source) else {
            frequentlyOpenedEnabled = false
            frequentlyOpenedRecords = [:]
            return
        }
        localFeatureStore.setFrequentlyOpenedEnabled(enabled, environmentID: environmentID)
        frequentlyOpenedEnabled = enabled
        frequentlyOpenedRecords = localFeatureStore.records(environmentID: environmentID)
    }

    func recordFrequentlyOpenedFocus(_ target: NativeFocusTarget) {
        guard frequentlyOpenedEnabled,
              let environmentID = NativeLocalFeatureScope.environmentID(for: source) else { return }
        if let updated = localFeatureStore.recordFocus(
            target,
            environmentID: environmentID,
            at: nowStamp(),
            isEnabled: frequentlyOpenedEnabled,
            currentRecords: frequentlyOpenedRecords) {
            frequentlyOpenedRecords = updated
        }
    }

    func focusRecord(for target: NativeFocusTarget) -> NativeFocusRecord? {
        guard frequentlyOpenedEnabled,
              NativeLocalFeatureScope.environmentID(for: source) != nil else { return nil }
        return frequentlyOpenedRecords[target.storageKey]
    }

    func turnOffAndForgetLocalFeatures() {
        localFeatureStore.turnOffAndForget()
        frequentlyOpenedEnabled = false
        soundsEnabled = false
        frequentlyOpenedRecords = [:]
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
            client = try BridgeClient(bridgeUrl: bridgeUrl, authKind: entry.authKind)
        } catch {
            let skipped = NativeProbeOutcome.skipped(
                "Couldn’t check the connection address, so no request was sent: \(errorText(error))")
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
                    outcome: .passed("The connection identity matches the one saved here.")))
            } else {
                let detail = identityState == .mismatch
                    ? "The connection reports a different identity."
                    : (health.identity == nil
                       ? "The connection did not report an identity."
                       : "The connection identity did not match the one saved here.")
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
            if requests != fetched { requests = fetched }
            connection = .live
            let stamp = nowStamp()
            fetchedAt = stamp
            store.saveCachedBoard(environmentId: scope, requests: fetched, fetchedAt: stamp)
            statusDetail = "The board for \(entry.name) is up to date."
            probeResults.append(.init(probe: .board, outcome: .passed("The work board loaded.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .board, outcome: .failed(errorText(error))))
        }

        do {
            let fetched = try await client.listAgents(token: token, requests: probeRequests)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            if agents != fetched { agents = fetched }
            agentsFeed = NativeFeedState(status: .live, fetchedAt: nowStamp(), error: nil)
            probeResults.append(.init(probe: .agents, outcome: .passed("The agent list loaded.")))
        } catch {
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .agents, outcome: .failed(errorText(error))))
        }

        do {
            _ = try await client.listBoardEvents(token: token, limit: 1)
            guard capabilityVerificationConfigurationIsCurrent(
                environmentID: scope, bridgeUrl: bridgeUrl, token: token, identityID: expectedIdentityID) else { return }
            probeResults.append(.init(probe: .events, outcome: .passed("Recent activity loaded.")))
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
            probeResults.append(.init(probe: .outputs, outcome: .passed("The document list loaded.")))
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
            if !boardEvents.isEmpty { boardEvents = [] }
            if !notifications.isEmpty { notifications = [] }
            notificationsNextBefore = nil
            notificationsUnreadCount = 0
            let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            if notificationsFeed != disabledFeed { notificationsFeed = disabledFeed }
        }
        if !report.outputsAvailable {
            if !boardOutputs.isEmpty { boardOutputs = [] }
            outputsNextBefore = nil
            let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            if outputsFeed != disabledFeed { outputsFeed = disabledFeed }
            outputTextSummaries = [:]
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
        if report.eventsAvailable, source == .environment(id: report.environmentID) {
            startEventStreamIfEligible(forceProbe: true)
        }
    }

    func returnToReadOnly() {
        guard let entry = activeEnvironment,
              let index = registry.environments.firstIndex(where: { $0.id == entry.id }) else { return }
        registry.environments[index] = NativeCapabilityPosture.revoke(registry.environments[index])
        store.saveRegistry(registry)
        clearArgonReadData()
        if source == .environment(id: entry.id), !capabilities.execution.events {
            stopNativeLiveUpdates()
        }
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

    var rosterScreenDerivationCount: Int { rosterModelCache.derivationCount }
    var officeScreenDerivationCount: Int { officeModelCache.derivationCount }
    var boardScreenDerivationCount: Int { boardModelCache.derivationCount }

    func rosterScreenModel() -> AgentRosterScreenModel {
        let currentAgents = agents
        let currentRequests = requests
        let isDemo = source == .demo
        return rosterModelCache.value(for: rosterDataRevision) {
            AgentRosterScreenModel.derive(
                agents: currentAgents,
                requests: currentRequests,
                isDemo: isDemo)
        }
    }

    func officeScreenModel() -> NativeOfficeScreenModel {
        let roster = rosterScreenModel()
        let currentRequests = requests
        let currentEvents = boardEvents
        let currentOutputs = boardOutputs
        let currentOutputTextSummaries = outputTextSummaries
        let currentSourceIsDemo = source == .demo
        let eventsLoaded = !currentSourceIsDemo && hasLoaded(notificationsFeed.status)
        let outputsLoaded = !currentSourceIsDemo && hasLoaded(outputsFeed.status)
        let outputsAllowed = capabilities.outputs.list
        return officeModelCache.value(for: officeDataRevision) {
            NativeOfficeScreenModel.derive(
                roster: roster,
                requests: currentRequests,
                events: eventsLoaded ? currentEvents : [],
                outputs: currentOutputs,
                eventsLoaded: eventsLoaded,
                outputsLoaded: outputsLoaded,
                outputsAllowed: outputsAllowed,
                isDemo: currentSourceIsDemo,
                outputTextSummaries: currentOutputTextSummaries)
        }
    }

    func boardScreenModel(filters: BoardTaskFilters) -> NativeBoardScreenModel {
        let key = NativeBoardModelCacheKey(revision: boardDataRevision, filters: filters)
        let currentRequests = requests
        let currentEvents = boardEvents
        let eventsAvailable: Bool
        switch notificationsFeed.status {
        case .live, .cached, .demo: eventsAvailable = true
        case .offline, .capabilityOff: eventsAvailable = false
        }
        return boardModelCache.value(for: key) {
            NativeBoardScreenModel.derive(
                requests: currentRequests,
                events: currentEvents,
                eventsAvailable: eventsAvailable,
                filters: filters)
        }
    }

    private func hasLoaded(_ status: NativeFeedStatus) -> Bool {
        status == .live || status == .cached || status == .demo
    }

    private func invalidateRosterScreenModel() {
        rosterDataRevision &+= 1
    }

    private func invalidateOfficeScreenModel() {
        officeDataRevision &+= 1
    }

    private func invalidateBoardScreenModel() {
        boardDataRevision &+= 1
    }

    private func nativeReadConfiguration(requiresOutputList: Bool) -> NativeReadConfiguration? {
        guard case .environment(let environmentID) = source,
              let entry = registry.entry(id: environmentID),
              connection == .live,
              identityState == .verified,
              healthReceivedEnvironmentID == environmentID,
              let identityID = entry.identity?.id,
              bridgeIdentity?.id == identityID,
              capabilities.requests.read,
              !requiresOutputList || capabilities.outputs.list else { return nil }
        let token = (KeychainStore.token(for: environmentID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        return NativeReadConfiguration(
            environmentID: environmentID,
            bridgeURL: entry.bridgeUrl,
            token: token,
            identityID: identityID,
            authKind: entry.authKind)
    }

    private func isCurrentNativeRead(
        _ configuration: NativeReadConfiguration,
        generation: Int,
        currentGeneration: Int,
        requiresOutputList: Bool
    ) -> Bool {
        generation == currentGeneration
            && nativeReadConfiguration(requiresOutputList: requiresOutputList) == configuration
    }

    private func clearArgonReadData() {
        pressureGeneration += 1
        pressureSnapshot = nil
        pressureLoadState = .idle
        clearAddons()
        outputProvenanceGeneration += 1
        outputProvenanceRequestGenerations = [:]
        outputProvenances = [:]
        outputProvenanceStates = [:]
        clearRecordedActivityWindow()
    }

    private func clearScopedContent() {
        refreshLocalFeatureScope()
        clearArgonReadData()
        taskDetailStates = [:]
        if !boardOutputs.isEmpty { boardOutputs = [] }
        outputsNextBefore = nil
        let offlineOutputs = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        if outputsFeed != offlineOutputs { outputsFeed = offlineOutputs }
        outputTextSummaries = [:]
        outputContents = [:]
        outputErrors = [:]
        if !boardEvents.isEmpty { boardEvents = [] }
        if !notifications.isEmpty { notifications = [] }
        notificationsNextBefore = nil
        let offlineEvents = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        if notificationsFeed != offlineEvents { notificationsFeed = offlineEvents }
        notificationsUnreadCount = 0
        if !agents.isEmpty { agents = [] }
        let offlineAgents = NativeFeedState(status: .offline, fetchedAt: nil, error: nil)
        if agentsFeed != offlineAgents { agentsFeed = offlineAgents }
    }

    private func refreshLocalFeatureScope() {
        let environmentID = NativeLocalFeatureScope.environmentID(for: source)
        let preferences = localFeatureStore.preferences(environmentID: environmentID)
        frequentlyOpenedEnabled = preferences.frequentlyOpenedEnabled
        soundsEnabled = false
        frequentlyOpenedRecords = environmentID.map {
            localFeatureStore.records(environmentID: $0)
        } ?? [:]
    }

    func loadAgents(force: Bool = false) async {
        if source == .demo {
            if agents != DemoBoard.agents { agents = DemoBoard.agents }
            let demoFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            if agentsFeed != demoFeed { agentsFeed = demoFeed }
            return
        }
        guard let entry = activeEnvironment else { return }
        let scope = entry.id
        let feedWasLive = currentScope == scope && agentsFeed.status == .live
        if !force && feedWasLive { return }
        guard !isLoadingAgents else { return }
        let cached = feedWasLive
            ? nil
            : store.loadCached(NativeAgentsCache.self, bucket: "agents", scope: scope)
        if !feedWasLive, let cached {
            if agents != cached.agents { agents = cached.agents }
            let cachedFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
            if agentsFeed != cachedFeed { agentsFeed = cachedFeed }
        }
        isLoadingAgents = true
        defer { isLoadingAgents = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let fetched = try await client.listAgents(
                token: savedToken(entry.id) ?? "",
                requests: requests)
            guard currentScope == scope else { return }
            let stamp = nowStamp()
            if agents != fetched { agents = fetched }
            let liveFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            if agentsFeed != liveFeed { agentsFeed = liveFeed }
            store.saveCached(NativeAgentsCache(agents: fetched, fetchedAt: stamp), bucket: "agents", scope: scope)
        } catch {
            guard currentScope == scope else { return }
            let failedFeed = NativeFeedState(
                status: cached == nil && !feedWasLive ? .offline : .cached,
                fetchedAt: cached?.fetchedAt ?? (feedWasLive ? agentsFeed.fetchedAt : nil),
                error: errorText(error))
            if agentsFeed != failedFeed { agentsFeed = failedFeed }
        }
    }

    func loadBoardOutputs(force: Bool = false) async {
        if source == .demo {
            if boardOutputs != DemoBoard.outputs { boardOutputs = DemoBoard.outputs }
            outputsNextBefore = nil
            let demoFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            if outputsFeed != demoFeed { outputsFeed = demoFeed }
            return
        }
        guard let entry = activeEnvironment else { return }
        guard capabilities.outputs.list else {
            if !boardOutputs.isEmpty { boardOutputs = [] }
            outputsNextBefore = nil
            let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            if outputsFeed != disabledFeed { outputsFeed = disabledFeed }
            return
        }
        let scope = entry.id
        let feedWasLive = currentScope == scope && outputsFeed.status == .live
        if !force && feedWasLive { return }
        guard !isLoadingOutputs else { return }
        let cached = feedWasLive
            ? nil
            : store.loadCached(NativeOutputsCache.self, bucket: "outputs", scope: scope)
        if !feedWasLive, let cached {
            if boardOutputs != cached.outputs { boardOutputs = cached.outputs }
            outputsNextBefore = cached.nextBefore
            let cachedFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
            if outputsFeed != cachedFeed { outputsFeed = cachedFeed }
        }
        isLoadingOutputs = true
        defer { isLoadingOutputs = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let fetched = try await client.listBoardOutputs(
                token: savedToken(entry.id) ?? "",
                tasks: requests,
                runsByTask: taskDetailStates.mapValues(\.runs),
                limit: 100)
            guard currentScope == scope, capabilities.outputs.list else { return }
            if boardOutputs != fetched.outputs { boardOutputs = fetched.outputs }
            outputsNextBefore = fetched.nextBefore
            let stamp = nowStamp()
            let liveFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            if outputsFeed != liveFeed { outputsFeed = liveFeed }
            store.saveCached(
                NativeOutputsCache(outputs: fetched.outputs, nextBefore: fetched.nextBefore, fetchedAt: stamp),
                bucket: "outputs",
                scope: scope)
        } catch {
            guard currentScope == scope else { return }
            guard capabilities.outputs.list else {
                let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                if outputsFeed != disabledFeed { outputsFeed = disabledFeed }
                return
            }
            let failedFeed = NativeFeedState(
                status: cached == nil && !feedWasLive ? .offline : .cached,
                fetchedAt: cached?.fetchedAt ?? (feedWasLive ? outputsFeed.fetchedAt : nil),
                error: errorText(error))
            if outputsFeed != failedFeed { outputsFeed = failedFeed }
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
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let page = try await client.listBoardOutputs(
                token: savedToken(entry.id) ?? "",
                tasks: requests,
                runsByTask: taskDetailStates.mapValues(\.runs),
                limit: 100,
                before: before)
            guard currentScope == scope, capabilities.outputs.list else { return }
            if !page.outputs.isEmpty { boardOutputs.append(contentsOf: page.outputs) }
            outputsNextBefore = page.nextBefore
            let stamp = nowStamp()
            outputsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCached(
                NativeOutputsCache(outputs: boardOutputs, nextBefore: page.nextBefore, fetchedAt: stamp),
                bucket: "outputs",
                scope: scope)
        } catch {
            guard capabilities.outputs.list else {
                if !boardOutputs.isEmpty { boardOutputs = [] }
                outputsNextBefore = nil
                let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
                if outputsFeed != disabledFeed { outputsFeed = disabledFeed }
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
            cacheOutputTextSummary(content, key: key)
            outputContents[key] = content
            if content.missing { markOutputMissing(taskID: taskID, outputID: outputID) }
            return
        }
        guard capabilities.outputs.preview else {
            outputErrors[key] = "Document previews aren’t turned on for this connection."
            return
        }
        guard connection == .live, let entry = activeEnvironment else {
            outputErrors[key] = "Connect to your agents before loading this preview."
            return
        }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let content = try await client.getOutputContent(
                taskID: taskID,
                outputID: outputID,
                token: KeychainStore.token(for: entry.id) ?? "")
            guard currentScope == entry.id, capabilities.outputs.preview else { return }
            cacheOutputTextSummary(content, key: key)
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

    func outputTextSummary(taskID: String, outputID: String) -> OutputPlainTerms? {
        outputTextSummaries[outputContentKey(taskID: taskID, outputID: outputID)]
    }

    func outputContentError(taskID: String, outputID: String) -> String? {
        outputErrors[outputContentKey(taskID: taskID, outputID: outputID)]
    }

    func loadPressure(force: Bool = false) async {
        guard pressureLoadState != .loading else { return }
        guard let configuration = nativeReadConfiguration(requiresOutputList: false) else {
            pressureGeneration += 1
            if pressureSnapshot != nil { pressureSnapshot = nil }
            pressureLoadState = .idle
            return
        }
        if !force && pressureLoadState == .loaded { return }
        pressureGeneration += 1
        let generation = pressureGeneration
        pressureLoadState = .loading
        do {
            let client = try BridgeClient(bridgeUrl: configuration.bridgeURL, authKind: configuration.authKind)
            let pressure = try await client.fetchPressure(token: configuration.token)
            guard isCurrentNativeRead(
                configuration,
                generation: generation,
                currentGeneration: pressureGeneration,
                requiresOutputList: false) else {
                if generation == pressureGeneration, pressureLoadState == .loading {
                    pressureLoadState = .idle
                }
                return
            }
            if pressureSnapshot != pressure { pressureSnapshot = pressure }
            pressureLoadState = .loaded
        } catch {
            guard isCurrentNativeRead(
                configuration,
                generation: generation,
                currentGeneration: pressureGeneration,
                requiresOutputList: false) else {
                if generation == pressureGeneration, pressureLoadState == .loading {
                    pressureLoadState = .idle
                }
                return
            }
            if pressureSnapshot != nil { pressureSnapshot = nil }
            switch NativePressureReadFailure.classify(statusCode: bridgeHTTPStatus(error) ?? 0) {
            case .unsupported:
                pressureLoadState = .unsupported
            case .unauthorized:
                pressureLoadState = .unauthorized
            case .transient:
                pressureLoadState = .failed
            }
        }
    }

    func loadAddons(forceRefresh: Bool = false) async {
        guard addonsLoadState != .loading,
              addonsLoadState != .unsupported else { return }
        guard forceRefresh || addonsLoadState == .idle else { return }
        guard source != .demo else { return }

        addonsGeneration += 1
        let generation = addonsGeneration
        addonsSnapshot = nil
        addonsFetchedAt = nil
        addonsMessage = nil
        guard let configuration = nativeReadConfiguration(requiresOutputList: false) else {
            addonsLoadState = .unavailable
            addonsMessage = "Checking installed tools needs a connected agent, a matching identity, and permission to read."
            return
        }

        addonsLoadState = .loading
        do {
            let client = try BridgeClient(bridgeUrl: configuration.bridgeURL, authKind: configuration.authKind)
            let snapshot = try await client.fetchAddons(token: configuration.token)
            try Task.checkCancellation()
            guard isCurrentNativeRead(
                configuration,
                generation: generation,
                currentGeneration: addonsGeneration,
                requiresOutputList: false) else {
                if generation == addonsGeneration, addonsLoadState == .loading {
                    addonsLoadState = .idle
                }
                return
            }
            addonsSnapshot = snapshot
            addonsFetchedAt = nowStamp()
            addonsLoadState = .loaded
        } catch {
            if Task.isCancelled {
                if generation == addonsGeneration, addonsLoadState == .loading {
                    addonsLoadState = .idle
                }
                return
            }
            guard isCurrentNativeRead(
                configuration,
                generation: generation,
                currentGeneration: addonsGeneration,
                requiresOutputList: false) else {
                if generation == addonsGeneration, addonsLoadState == .loading {
                    addonsLoadState = .idle
                }
                return
            }
            switch NativeAddonsFailure.classify(statusCode: bridgeHTTPStatus(error) ?? 0) {
            case .unsupported:
                addonsLoadState = .unsupported
                addonsMessage = "This connection doesn’t provide installed tool details."
            case .unauthorized:
                addonsLoadState = .unauthorized
                addonsMessage = "This connection didn’t allow installed tool details."
            case .transient:
                addonsLoadState = .failed
                addonsMessage = "Couldn't load installed tool details."
            }
        }
    }

    private func clearAddons() {
        addonsGeneration += 1
        addonsSnapshot = nil
        addonsLoadState = .idle
        addonsFetchedAt = nil
        addonsMessage = nil
    }

    func loadRecordedActivityWindow() async {
        guard recordedActivityLoadState != .loading else { return }
        guard recordedActivitySupport != .unsupported else {
            recordedActivityLoadState = .unsupported
            return
        }
        guard source != .demo, capabilities.execution.events else {
            recordedActivityLoadState = .unavailable
            recordedActivityMessage = "Recent activity isn’t available for this connection."
            return
        }
        recordedActivityGeneration += 1
        let generation = recordedActivityGeneration
        recordedActivityWindow = nil
        recordedActivityMessage = nil
        guard let configuration = nativeReadConfiguration(requiresOutputList: false) else {
            recordedActivityLoadState = .unavailable
            recordedActivityMessage = "Connect to your agents to see recent activity."
            return
        }

        recordedActivityLoadState = .loading
        do {
            let client = try BridgeClient(bridgeUrl: configuration.bridgeURL, authKind: configuration.authKind)
            var didResync = false
            while true {
                try Task.checkCancellation()
                let snapshot = try await client.fetchSpineSnapshot(token: configuration.token)
                guard isCurrentRecordedActivityRead(configuration, generation: generation) else { return }

                let windowWidth = Int64(max(1, min(1_000, snapshot.buffer)))
                let afterOldest = snapshot.oldestSeq > 0 ? snapshot.oldestSeq - 1 : 0
                let afterRecent = max(0, snapshot.headSeq - windowWidth)
                let after = max(afterOldest, afterRecent)
                do {
                    let page = try await client.fetchSpineEvents(
                        token: configuration.token,
                        after: after,
                        limit: 1_000,
                        streamID: snapshot.streamId)
                    guard isCurrentRecordedActivityRead(configuration, generation: generation) else { return }
                    guard page.streamId == snapshot.streamId,
                          page.events.allSatisfy({ $0.streamId == snapshot.streamId }) else {
                        throw BridgeError.http(status: 409, detail: nil)
                    }
                    recordedActivityWindow = RecordedActivityWindow.derive(
                        events: page.events,
                        streamId: page.streamId)
                    recordedActivitySupport = .available
                    recordedActivityLoadState = .loaded
                    return
                } catch {
                    guard isCurrentRecordedActivityRead(configuration, generation: generation) else { return }
                    if bridgeHTTPStatus(error) == 409, !didResync {
                        recordedActivityMessage = "That activity is no longer in the recent history available from this connection."
                        didResync = true
                        continue
                    }
                    throw error
                }
            }
        } catch {
            guard !Task.isCancelled,
                  isCurrentRecordedActivityRead(configuration, generation: generation) else { return }
            switch RecordedActivityFailure.classify(statusCode: bridgeHTTPStatus(error) ?? 0) {
            case .historyExpired:
                recordedActivityLoadState = .failed
                recordedActivityMessage = "That activity is no longer in the recent history available from this connection."
            case .unsupported:
                recordedActivitySupport = .unsupported
                recordedActivityLoadState = .unsupported
                recordedActivityMessage = "Recent activity isn’t available from this connection."
            case .unauthorized:
                recordedActivityLoadState = .unauthorized
                recordedActivityMessage = "This connection didn’t allow access to recent activity."
            case .transient:
                recordedActivityLoadState = .failed
                recordedActivityMessage = "Couldn't load recent activity."
            }
        }
    }

    func cancelRecordedActivityWindowLoad() {
        recordedActivityGeneration += 1
        if recordedActivityLoadState == .loading {
            recordedActivityLoadState = recordedActivityWindow == nil ? .idle : .loaded
        }
    }

    private func isCurrentRecordedActivityRead(
        _ configuration: NativeReadConfiguration,
        generation: Int
    ) -> Bool {
        generation == recordedActivityGeneration
            && capabilities.execution.events
            && isCurrentNativeRead(
                configuration,
                generation: generation,
                currentGeneration: recordedActivityGeneration,
                requiresOutputList: false)
    }

    private func clearRecordedActivityWindow() {
        recordedActivityGeneration += 1
        recordedActivityWindow = nil
        recordedActivitySupport = .unchecked
        recordedActivityLoadState = .idle
        recordedActivityMessage = nil
    }

    func loadOutputProvenance(taskID: String, outputID: String) async {
        let key = outputProvenanceKey(taskID: taskID, outputID: outputID)
        switch outputProvenanceStates[key] {
        case .loading, .loaded, .notAvailable:
            return
        default:
            break
        }
        let output = boardOutputs.first { $0.id == outputID && $0.taskId == taskID }
            ?? taskDetailStates[taskID]?.outputs.first { $0.id == outputID }
        guard output != nil,
              source != .demo,
              let configuration = nativeReadConfiguration(requiresOutputList: true) else {
            outputProvenanceStates[key] = .notAvailable
            return
        }

        let scopeGeneration = outputProvenanceGeneration
        let requestGeneration = (outputProvenanceRequestGenerations[key] ?? 0) + 1
        outputProvenanceRequestGenerations[key] = requestGeneration
        outputProvenanceStates[key] = .loading
        do {
            let client = try BridgeClient(bridgeUrl: configuration.bridgeURL, authKind: configuration.authKind)
            let provenance = try await client.getOutputProvenance(
                taskID: taskID,
                outputID: outputID,
                token: configuration.token)
            guard isCurrentNativeRead(
                configuration,
                generation: scopeGeneration,
                currentGeneration: outputProvenanceGeneration,
                requiresOutputList: true),
                outputProvenanceRequestGenerations[key] == requestGeneration else {
                if scopeGeneration == outputProvenanceGeneration,
                   outputProvenanceRequestGenerations[key] == requestGeneration,
                   outputProvenanceStates[key] == .loading {
                    outputProvenanceStates[key] = .failed
                }
                return
            }
            if let provenance {
                outputProvenances[key] = provenance
                outputProvenanceStates[key] = .loaded
            } else {
                outputProvenances[key] = nil
                outputProvenanceStates[key] = .notAvailable
            }
        } catch {
            guard isCurrentNativeRead(
                configuration,
                generation: scopeGeneration,
                currentGeneration: outputProvenanceGeneration,
                requiresOutputList: true),
                outputProvenanceRequestGenerations[key] == requestGeneration else {
                if scopeGeneration == outputProvenanceGeneration,
                   outputProvenanceRequestGenerations[key] == requestGeneration,
                   outputProvenanceStates[key] == .loading {
                    outputProvenanceStates[key] = .failed
                }
                return
            }
            outputProvenances[key] = nil
            let status = bridgeHTTPStatus(error)
            outputProvenanceStates[key] = status == 401 || status == 403
                ? .unauthorized
                : .failed
        }
    }

    func outputProvenance(taskID: String, outputID: String) -> HermesOutputProvenance? {
        outputProvenances[outputProvenanceKey(taskID: taskID, outputID: outputID)]
    }

    func outputProvenanceState(taskID: String, outputID: String) -> OutputProvenanceLoadState {
        outputProvenanceStates[outputProvenanceKey(taskID: taskID, outputID: outputID)] ?? .notRequested
    }

    func loadBoardEvents(force: Bool = false) async {
        if source == .demo {
            if boardEvents != DemoBoard.boardEvents { boardEvents = DemoBoard.boardEvents }
            notificationsNextBefore = nil
            let demoFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            if notificationsFeed != demoFeed { notificationsFeed = demoFeed }
            let demoNotifications = deriveNotifications(events: DemoBoard.boardEvents)
            if notifications != demoNotifications { notifications = demoNotifications }
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
            return
        }
        guard let entry = activeEnvironment else { return }
        guard capabilities.execution.events else {
            if !boardEvents.isEmpty { boardEvents = [] }
            if !notifications.isEmpty { notifications = [] }
            notificationsNextBefore = nil
            notificationsUnreadCount = 0
            let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            if notificationsFeed != disabledFeed { notificationsFeed = disabledFeed }
            return
        }
        let scope = entry.id
        let feedWasLive = currentScope == scope && notificationsFeed.status == .live
        if !force && feedWasLive { return }
        guard !isLoadingNotifications else { return }
        let cached = feedWasLive
            ? nil
            : store.loadCached(NativeEventsCache.self, bucket: "events", scope: scope)
        if !feedWasLive, let cached {
            if boardEvents != cached.events { boardEvents = cached.events }
            notificationsNextBefore = cached.nextBefore
            let cachedNotifications = deriveNotifications(events: cached.events)
            if notifications != cachedNotifications { notifications = cachedNotifications }
            let cachedFeed = NativeFeedState(status: .cached, fetchedAt: cached.fetchedAt, error: nil)
            if notificationsFeed != cachedFeed { notificationsFeed = cachedFeed }
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
        }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let page = try await client.listBoardEvents(
                token: savedToken(entry.id) ?? "",
                limit: 50)
            guard currentScope == scope else { return }
            if boardEvents != page.events { boardEvents = page.events }
            let fetchedNotifications = deriveNotifications(events: page.events)
            if notifications != fetchedNotifications { notifications = fetchedNotifications }
            notificationsNextBefore = page.nextBefore
            let stamp = nowStamp()
            let liveFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            if notificationsFeed != liveFeed { notificationsFeed = liveFeed }
            store.saveCached(
                NativeEventsCache(events: page.events, nextBefore: page.nextBefore, fetchedAt: stamp),
                bucket: "events",
                scope: scope)
            initializeNotificationCursorIfNeeded()
            updateUnreadCount()
        } catch {
            guard currentScope == scope else { return }
            let failedFeed = NativeFeedState(
                status: cached == nil && !feedWasLive ? .offline : .cached,
                fetchedAt: cached?.fetchedAt ?? (feedWasLive ? notificationsFeed.fetchedAt : nil),
                error: errorText(error))
            if notificationsFeed != failedFeed { notificationsFeed = failedFeed }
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
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let page = try await client.listBoardEvents(
                token: KeychainStore.token(for: environmentID) ?? "",
                limit: 50,
                before: before)
            guard currentScope == scope else { return }
            if !page.events.isEmpty { boardEvents.append(contentsOf: page.events) }
            let updatedNotifications = deriveNotifications(events: boardEvents)
            if notifications != updatedNotifications { notifications = updatedNotifications }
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
            client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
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
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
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
            _ = try await client.createTask(
                title: title,
                assignee: assignee,
                tenant: tenant,
                idempotencyKey: idempotencyKey,
                token: token)
            return "Task created for \(environmentName)."
        }
    }

    func addComment(taskID: String, text: String, environmentID: String) async {
        await performWrite(.comment, environmentID: environmentID) { client, token, environmentName in
            try await client.addComment(taskID: taskID, text: text, token: token)
            return "Note added for \(environmentName)."
        }
    }

    func holdTask(taskID: String, reason: String, environmentID: String) async {
        await performWrite(.hold, environmentID: environmentID) { client, token, environmentName in
            try await client.holdTask(taskID: taskID, reason: reason, token: token)
            return "Task marked stuck for \(environmentName)."
        }
    }

    func approveAndResume(taskID: String, comment: String, environmentID: String) async {
        await performWrite(.approveAndResume, environmentID: environmentID) { client, token, environmentName in
            try await client.approveAndResume(taskID: taskID, comment: comment, token: token)
            return "Task approved and continued for \(environmentName)."
        }
    }

    func reassignTask(taskID: String, assignee: String, environmentID: String) async {
        await performWrite(.reassign, environmentID: environmentID) { client, token, environmentName in
            try await client.reassignTask(taskID: taskID, assignee: assignee, token: token)
            return "Task assigned to a different agent for \(environmentName)."
        }
    }

    func withdrawTask(taskID: String, environmentID: String) async {
        await performWrite(.withdraw, environmentID: environmentID) { client, token, environmentName in
            try await client.withdrawTask(taskID: taskID, token: token)
            return "Task put away for \(environmentName)."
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
            writeError = "The selected connection changed. Reopen this action before confirming it."
            return
        }
        guard canWrite(action), let entry = activeEnvironment else {
            writeError = writeReadinessMessage
            return
        }
        let token = KeychainStore.token(for: entry.id) ?? ""
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            writeError = "No access token is saved for \(entry.name). Add one in Settings before making changes."
            return
        }

        isWriting = true
        defer { isWriting = false }
        do {
            let client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
            let successMessage = try await operation(client, token, entry.name)
            guard source == .environment(id: entry.id) else { return }
            await refresh()
            guard source == .environment(id: entry.id) else { return }
            if connection == .live {
                writeNotice = successMessage
            } else {
                writeError = "The connection accepted the change, but the work board update could not be confirmed: \(statusDetail)"
            }
        } catch {
            guard source == .environment(id: entry.id) else { return }
            writeError = (error as? BridgeError)?.description ?? error.localizedDescription
        }
    }

    // MARK: - Read path

    func setApplicationIsActive(_ active: Bool) async {
        guard applicationIsActive != active else { return }
        applicationIsActive = active
        if active {
            showConnectingIfExpected()
            await refreshPushPermissionState()
            if source != .demo, pushDeviceEnabled, pushPermissionState == .allowed {
                _ = NativePushAppDelegate.registerForRemoteNotifications()
            }
            if source != .demo, !pushDeviceEnabled,
               registry.environments.contains(where: {
                   pushConnectionSettings(for: $0.id).hasConfirmedRegistration
               }) {
                await unregisterPushForEveryConnection()
            }
            await refresh()
        } else {
            stopNativeLiveUpdates()
        }
    }

    func refresh(tryEventStream: Bool = true) async {
        switch source {
        case .demo:
            stopNativeLiveUpdates()
            if requests != DemoBoard.requests { requests = DemoBoard.requests }
            if agents != DemoBoard.agents { agents = DemoBoard.agents }
            let demoAgentsFeed = NativeFeedState(status: .demo, fetchedAt: nil, error: nil)
            if agentsFeed != demoAgentsFeed { agentsFeed = demoAgentsFeed }
            connection = .simulated
            identityState = .unverified
            bridgeIdentity = nil
            bridgeProtocol = nil
            fetchedAt = nil
            statusDetail = "Demo data — not your real board. No agent connection is contacted."
            return
        case .environment(let id):
            guard let entry = registry.entry(id: id) else {
                stopNativeLiveUpdates()
                if !requests.isEmpty { requests = [] }
                connection = .offline
                statusDetail = "This connection was removed. Choose Demo or another connection in Settings."
                return
            }
            if tryEventStream { showConnectingIfExpected() }
            await refreshEnvironment(entry)
            if connection == .live {
                let pushSettings = pushConnectionSettings(for: id)
                if pushSettings.hasConfirmedRegistration
                    && (!pushDeviceEnabled || !pushSettings.enabled) {
                    await unregisterPush(for: id)
                } else {
                    await registerPush(
                        for: id,
                        force: pushRegistrationStates[id] == .removalFailed,
                        requireActiveConnection: true)
                }
            }
            if tryEventStream {
                startEventStreamIfEligible(forceProbe: true)
            }
        }
    }

    private func refreshEnvironment(_ entry: EnvironmentEntry) async {
        healthReceivedEnvironmentID = nil
        isRefreshing = true
        defer { isRefreshing = false }

        let client: BridgeClient
        do {
            client = try BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind)
        } catch {
            boardReadWasRefused = true
            connection = .offline
            statusDetail = "We couldn’t prepare the agent connection. Details: \((error as? BridgeError)?.description ?? error.localizedDescription)"
            let cachedRequests = store.loadCachedBoard(environmentId: entry.id)?.requests ?? []
            if requests != cachedRequests { requests = cachedRequests }
            if !requests.isEmpty { connection = .cached }
            return
        }

        // Health first: the identity handshake rides on it, and it is
        // unauthenticated by design.
        if let health = try? await client.fetchHealth() {
            healthReceivedEnvironmentID = entry.id
            applyHealth(health, to: entry)
        }

        let token = savedToken(entry.id) ?? ""
        do {
            let board = try await client.fetchBoard(token: token)
            boardReadWasRefused = false
            if requests != board { requests = board }
            connection = .live
            let stamp = ISO8601DateFormatter().string(from: Date())
            fetchedAt = stamp
            store.saveCachedBoard(environmentId: entry.id, requests: board, fetchedAt: stamp)
            statusDetail = "The board for \(entry.name) was checked just now."
        } catch {
            boardReadWasRefused = !EventStreamSupervisor.isWorthRetrying(error)
            let detail = (error as? BridgeError)?.description ?? error.localizedDescription
            if let cached = store.loadCachedBoard(environmentId: entry.id) {
                if requests != cached.requests { requests = cached.requests }
                fetchedAt = cached.fetchedAt
                connection = .cached
                statusDetail = "Couldn't reach your agents. Showing the last saved work board. Details: \(detail)"
            } else {
                if !requests.isEmpty { requests = [] }
                connection = .offline
                statusDetail = "Couldn't reach your agents, and no saved work board is available. Details: \(detail)"
            }
        }
    }

    /// Records a bridge's identity on first sight and recomputes the
    /// handshake state. A recorded identity is never overwritten by a
    /// different one — that difference is exactly the mismatch state.
    private func applyHealth(_ health: BridgeHealth, to entry: EnvironmentEntry) {
        bridgeIdentity = health.identity
        let protocolStatus = BridgeProtocolStatus.classify(reported: health.protocolVersion)
        if bridgeProtocol != protocolStatus { bridgeProtocol = protocolStatus }
        identityState = classifyIdentity(recorded: entry.identity, reported: health.identity)
        if let reported = health.identity, entry.identity == nil,
           let index = registry.environments.firstIndex(where: { $0.id == entry.id }) {
            registry.environments[index].identity = reported
            store.saveRegistry(registry)
            identityState = classifyIdentity(recorded: reported, reported: reported)
        }
        if let configuration = streamConfiguration,
           configuration.environmentID == entry.id,
           configuration.identityID != registry.entry(id: entry.id)?.identity?.id {
            eventStreamCursors.clear(environmentID: entry.id)
            stopNativeLiveUpdates()
        }
        if identityState == .mismatch {
            eventStreamCursors.clear(environmentID: entry.id)
            stopNativeLiveUpdates()
        }
        if identityState != .verified {
            clearArgonReadData()
            readVerificationReport = nil
            if !boardOutputs.isEmpty { boardOutputs = [] }
            outputsNextBefore = nil
            let disabledFeed = NativeFeedState(status: .capabilityOff, fetchedAt: nil, error: nil)
            if outputsFeed != disabledFeed { outputsFeed = disabledFeed }
            outputTextSummaries = [:]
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

    private func startEventStreamIfEligible(forceProbe: Bool) {
        guard case .environment(let environmentID) = source,
              let entry = registry.entry(id: environmentID) else {
            stopNativeLiveUpdates()
            return
        }
        let cleanToken = (savedToken(environmentID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let eligible = EventStreamSupervisor.canStart(
            isEnvironment: true,
            tokenPresent: !cleanToken.isEmpty,
            eventsEnabled: capabilities.execution.events,
            appActive: applicationIsActive,
            boardLive: connection == .live,
            healthReceivedThisRefresh: healthReceivedEnvironmentID == environmentID,
            identityMismatch: identityState == .mismatch)
        guard eligible else {
            if !applicationIsActive || cleanToken.isEmpty
                || !capabilities.execution.events || identityState == .mismatch {
                stopNativeLiveUpdates()
            } else {
                keepTryingToConnect(environmentID: environmentID)
            }
            return
        }
        guard !authBlockedEnvironmentIDs.contains(environmentID) else {
            stopNativeLiveUpdates()
            return
        }
        connectionRetryTask?.cancel()
        connectionRetryTask = nil
        connectionRetryAttempt = 0
        if eventStreamTask != nil { return }
        if unsupportedEnvironmentIDs.contains(environmentID), !forceProbe {
            setEventStreamState(.checkingRegularly)
            startFallbackRefreshes(
                configuration: EventStreamConfiguration(
                    environmentID: environmentID,
                    bridgeURL: entry.bridgeUrl,
                    token: cleanToken,
                    identityID: entry.identity?.id,
                    authKind: entry.authKind),
                generation: eventStreamGeneration)
            return
        }

        unsupportedEnvironmentIDs.remove(environmentID)
        fallbackRefreshTask?.cancel()
        fallbackRefreshTask = nil
        quietBoardRefreshTask?.cancel()
        quietBoardRefreshTask = nil
        eventStreamGeneration += 1
        let generation = eventStreamGeneration
        let configuration = EventStreamConfiguration(
            environmentID: environmentID,
            bridgeURL: entry.bridgeUrl,
            token: cleanToken,
            identityID: entry.identity?.id,
            authKind: entry.authKind)
        streamConfiguration = configuration
        streamCursor = eventStreamCursors.load(
            environmentID: environmentID,
            bridgeIdentityID: configuration.identityID)
        lastAppliedStreamSequence = streamCursor?.seq
        pendingStreamMessages = []
        dirtyStreamSurfaces = []
        streamHelloReceived = false
        streamActivityReceived = false
        streamResyncRequested = false
        // Coming back from a lost connection stays "Reconnecting" until it
        // is live. Every other start is a normal one and says "Connecting".
        let resumesLostConnection = eventStreamState == .reconnecting
        setEventStreamState(EventStreamSupervisor.waitingState(interrupted: resumesLostConnection))
        eventStreamTask = Task { [weak self] in
            guard let self else { return }
            await self.runEventStream(
                configuration: configuration,
                generation: generation,
                resumesLostConnection: resumesLostConnection)
            if EventStreamSupervisor.isCurrentGeneration(generation, current: self.eventStreamGeneration) {
                self.eventStreamTask = nil
            }
        }
    }

    private func keepTryingToConnect(environmentID: String) {
        // A running stream or the regular checks already keep trying.
        guard eventStreamTask == nil, fallbackRefreshTask == nil else { return }
        guard !boardReadWasRefused, !authBlockedEnvironmentIDs.contains(environmentID) else {
            stopNativeLiveUpdates()
            return
        }
        guard connectionRetryTask == nil else { return }
        setEventStreamState(.reconnecting)
        connectionRetryTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.waitBeforeReconnect(attempt: self.connectionRetryAttempt)
                guard self.isWaitingForConnection(environmentID) else { return }
                if self.isAnyReadOrWriteBusy { continue }
                self.connectionRetryAttempt += 1
                // Only the health address is asked while waiting, so the
                // screens stay still until something answers.
                let answered = await self.connectionAnswers(environmentID)
                guard self.isWaitingForConnection(environmentID) else { return }
                guard answered, !self.isAnyReadOrWriteBusy else { continue }
                self.connectionRetryTask = nil
                await self.refreshAfterReconnect()
                return
            }
        }
    }

    private func isWaitingForConnection(_ environmentID: String) -> Bool {
        !Task.isCancelled && applicationIsActive && source == .environment(id: environmentID)
    }

    private func connectionAnswers(_ environmentID: String) async -> Bool {
        guard let entry = registry.entry(id: environmentID),
              let client = try? BridgeClient(bridgeUrl: entry.bridgeUrl, authKind: entry.authKind) else {
            return false
        }
        return (try? await client.fetchHealth()) != nil
    }

    /// One normal refresh, plus the lists that failed to load while nothing
    /// answered. Opening live updates again, or waiting some more, follows.
    private func refreshAfterReconnect() async {
        await refresh(tryEventStream: false)
        if connection == .live {
            if agentsFeed.error != nil { await loadAgents(force: true) }
            if notificationsFeed.error != nil { await loadBoardEvents(force: true) }
            // Documents also read as turned off until the identity is confirmed.
            if capabilities.outputs.list,
               outputsFeed.error != nil || outputsFeed.status == .capabilityOff {
                await loadBoardOutputs(force: true)
            }
        }
        startEventStreamIfEligible(forceProbe: true)
    }

    /// Says "Connecting" while a first attempt has no answer yet, instead of
    /// showing the outcome of an attempt that has not finished.
    private func showConnectingIfExpected() {
        guard eventStreamState == .off,
              applicationIsActive,
              case .environment(let environmentID) = source,
              hasToken(for: environmentID),
              capabilities.execution.events,
              identityState != .mismatch,
              !authBlockedEnvironmentIDs.contains(environmentID) else { return }
        setEventStreamState(.connecting)
    }

    private func runEventStream(
        configuration: EventStreamConfiguration,
        generation: Int,
        resumesLostConnection: Bool
    ) async {
        // True once there was something to interrupt: an attempt failed, or
        // live updates had been connected.
        var interrupted = resumesLostConnection
        var attempt = 0
        var transientFailures = 0
        var needsSnapshot = streamCursor == nil

        while isCurrentEventStream(configuration, generation: generation), !Task.isCancelled {
            if needsSnapshot {
                switch await fetchAndApplySpineSnapshot(configuration, generation: generation) {
                case .applied:
                    needsSnapshot = false
                case .unsupported:
                    enterRegularRefreshFallback(
                        configuration: configuration,
                        generation: generation,
                        clearCursor: false)
                    return
                case .unauthorized:
                    authBlockedEnvironmentIDs.insert(configuration.environmentID)
                    stopNativeLiveUpdates()
                    return
                case .transient:
                    interrupted = true
                    transientFailures += 1
                    attempt += 1
                    if EventStreamSupervisor.shouldEnterFallback(transientFailures: transientFailures) {
                        enterRegularRefreshFallback(
                            configuration: configuration,
                            generation: generation,
                            clearCursor: true)
                        return
                    }
                    setEventStreamState(.reconnecting)
                    await waitBeforeReconnect(attempt: attempt - 1)
                    continue
                }
            }

            guard let entry = registry.entry(id: configuration.environmentID) else { return }
            let request: URLRequest
            do {
                request = try EventStreamRequestBuilder.makeStreamRequest(
                    baseURLString: entry.bridgeUrl,
                    token: configuration.token,
                    cursor: streamCursor,
                    authKind: configuration.authKind)
            } catch {
                interrupted = true
                transientFailures += 1
                attempt += 1
                if EventStreamSupervisor.shouldEnterFallback(transientFailures: transientFailures) {
                    enterRegularRefreshFallback(
                        configuration: configuration,
                        generation: generation,
                        clearCursor: true)
                    return
                }
                setEventStreamState(.reconnecting)
                await waitBeforeReconnect(attempt: attempt - 1)
                continue
            }

            setEventStreamState(EventStreamSupervisor.waitingState(interrupted: interrupted))
            quietBoardRefreshTask?.cancel()
            quietBoardRefreshTask = nil
            let result = await consumeEventStream(
                request: request,
                configuration: configuration,
                generation: generation)

            switch result {
            case .stopped:
                return
            case .unauthorized:
                authBlockedEnvironmentIDs.insert(configuration.environmentID)
                stopNativeLiveUpdates()
                return
            case .unsupported:
                enterRegularRefreshFallback(
                    configuration: configuration,
                    generation: generation,
                    clearCursor: false)
                return
            case .resync:
                if eventStreamState == .live { interrupted = true }
                setEventStreamState(EventStreamSupervisor.waitingState(interrupted: interrupted))
                needsSnapshot = true
            case .transient:
                interrupted = true
                transientFailures += 1
                attempt += 1
                if EventStreamSupervisor.shouldEnterFallback(transientFailures: transientFailures) {
                    enterRegularRefreshFallback(
                        configuration: configuration,
                        generation: generation,
                        clearCursor: true)
                    return
                }
                setEventStreamState(.reconnecting)
                await waitBeforeReconnect(attempt: attempt - 1)
            case .closed(let successfullyStreamed):
                if successfullyStreamed {
                    attempt = 0
                    transientFailures = 0
                }
                attempt += 1
                interrupted = true
                setEventStreamState(.reconnecting)
                await waitBeforeReconnect(attempt: attempt - 1)
            }
        }
    }

    private func consumeEventStream(
        request: URLRequest,
        configuration: EventStreamConfiguration,
        generation: Int
    ) async -> EventStreamConnectionResult {
        let response: EventStreamTransportResponse
        do {
            response = try await eventStreamTransport.open(request)
        } catch {
            return Task.isCancelled ? .stopped : .transient
        }
        guard isCurrentEventStream(configuration, generation: generation) else {
            response.cancel()
            return .stopped
        }

        let decision = EventStreamSupervisor.responseDecision(
            statusCode: response.statusCode,
            contentType: response.contentType)
        guard decision == .accept else {
            response.cancel()
            switch decision {
            case .resync: return .resync
            case .unsupported: return .unsupported
            case .unauthorized: return .unauthorized
            case .accept, .transient: return .transient
            }
        }

        var parser = SSEParser()
        var heartbeatCommentCountAtHello: Int?
        streamHelloReceived = false
        streamActivityReceived = false
        streamResyncRequested = false
        cancelCurrentStream = response.cancel
        let liveness = response.liveness
        let watchdog = Task {
            while !Task.isCancelled {
                let elapsed = liveness.secondsSinceActivity()
                let remaining = max(0, EventStreamSupervisor.heartbeatDeadlineSeconds - elapsed)
                let nanoseconds = UInt64(remaining * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { return }
                if liveness.deadlineExceeded(EventStreamSupervisor.heartbeatDeadlineSeconds) {
                    liveness.markExpired()
                    response.cancel()
                    return
                }
            }
        }
        defer {
            watchdog.cancel()
            cancelCurrentStream = nil
        }

        do {
            for try await chunk in response.chunks {
                guard isCurrentEventStream(configuration, generation: generation) else {
                    response.cancel()
                    return .stopped
                }
                liveness.recordActivity()
                for frame in parser.append(chunk) {
                    let message = try EventStreamFrameDecoder.decode(frame)
                    guard enqueueStreamMessage(
                        message,
                        configuration: configuration,
                        generation: generation) else {
                        response.cancel()
                        return .resync
                    }
                    if case .snapshotRequired = message {
                        _ = flushPendingStreamBatch(configuration: configuration, generation: generation)
                        response.cancel()
                        return .resync
                    }
                }
                // The bridge proves an idle stream is alive with
                // heartbeat comments, which never become frames or
                // messages. Once the hello has been accepted, the next
                // heartbeat is the activity that marks the stream live;
                // without this, a quiet board never leaves connecting
                // on a healthy stream.
                if streamHelloReceived {
                    if let heartbeatCommentCountAtHello {
                        if parser.heartbeatCommentCount > heartbeatCommentCountAtHello,
                           !streamActivityReceived {
                            streamActivityReceived = true
                            if EventStreamSupervisor.streamIsLive(
                                helloReceived: streamHelloReceived,
                                activityReceived: streamActivityReceived) {
                                markEventStreamLive(
                                    configuration: configuration,
                                    generation: generation)
                            }
                        }
                    } else {
                        heartbeatCommentCountAtHello = parser.heartbeatCommentCount
                    }
                }
                if streamResyncRequested {
                    response.cancel()
                    return .resync
                }
            }
            _ = flushPendingStreamBatch(configuration: configuration, generation: generation)
            if streamResyncRequested { return .resync }
            if liveness.expired { return .transient }
            return .closed(successfullyStreamed: EventStreamSupervisor.streamIsLive(
                helloReceived: streamHelloReceived,
                activityReceived: streamActivityReceived))
        } catch {
            _ = flushPendingStreamBatch(configuration: configuration, generation: generation)
            if streamResyncRequested { return .resync }
            if Task.isCancelled, isCurrentEventStream(configuration, generation: generation) == false {
                return .stopped
            }
            return .transient
        }
    }

    private func enqueueStreamMessage(
        _ message: EventStreamMessage,
        configuration: EventStreamConfiguration,
        generation: Int
    ) -> Bool {
        guard isCurrentEventStream(configuration, generation: generation) else { return false }
        guard message != .ignored else { return true }
        pendingStreamMessages.append(message)
        if pendingStreamMessages.count >= EventStreamSupervisor.batchMessageLimit {
            return !flushPendingStreamBatch(configuration: configuration, generation: generation)
        }
        if eventBatchFlushTask == nil {
            eventBatchFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: EventStreamSupervisor.batchIntervalNanoseconds)
                guard !Task.isCancelled, let self else { return }
                self.eventBatchFlushTask = nil
                let resync = self.flushPendingStreamBatch(
                    configuration: configuration,
                    generation: generation)
                if resync {
                    self.cancelCurrentStream?()
                }
            }
        }
        return true
    }

    @discardableResult
    private func flushPendingStreamBatch(
        configuration: EventStreamConfiguration,
        generation: Int
    ) -> Bool {
        eventBatchFlushTask?.cancel()
        eventBatchFlushTask = nil
        guard isCurrentEventStream(configuration, generation: generation) else {
            pendingStreamMessages = []
            return false
        }
        let messages = pendingStreamMessages
        pendingStreamMessages = []
        guard !messages.isEmpty else { return false }

        var shouldResync = false
        var cursorAdvanced = false
        for message in messages {
            switch message {
            case .hello(let hello):
                guard let cursor = streamCursor,
                      EventStreamSupervisor.streamIDsMatch(
                        expected: cursor.streamId,
                        received: hello.streamId) else {
                    shouldResync = true
                    break
                }
                streamHelloReceived = true
            case .event(let event), .heartbeat(let event):
                guard streamHelloReceived,
                      let cursor = streamCursor,
                      EventStreamSupervisor.streamIDsMatch(
                        expected: cursor.streamId,
                        received: event.streamId) else {
                    shouldResync = true
                    break
                }
                streamActivityReceived = true
                guard EventStreamSupervisor.shouldApply(
                    sequence: event.seq,
                    lastApplied: lastAppliedStreamSequence) else {
                    if EventStreamSupervisor.streamIsLive(
                        helloReceived: streamHelloReceived,
                        activityReceived: streamActivityReceived) {
                        markEventStreamLive(configuration: configuration, generation: generation)
                    }
                    continue
                }
                lastAppliedStreamSequence = event.seq
                streamCursor = EventStreamCursor(
                    seq: event.seq,
                    streamId: event.streamId,
                    bridgeIdentityId: configuration.identityID,
                    updatedAt: nowStamp())
                cursorAdvanced = true
                if case .event = message {
                    let openTaskID = event.taskId.flatMap { taskDetailStates[$0] == nil ? nil : $0 }
                    dirtyStreamSurfaces.formUnion(EventStreamSupervisor.dirtySurfaces(
                        kind: event.kind,
                        eventsEnabled: capabilities.execution.events,
                        agentsAlreadyLoaded: agentsFeed.status == .live || agentsFeed.status == .cached,
                        outputsEnabledAndLoaded: capabilities.outputs.list
                            && (outputsFeed.status == .live || outputsFeed.status == .cached),
                        openTaskID: openTaskID))
                }
                if EventStreamSupervisor.streamIsLive(
                    helloReceived: streamHelloReceived,
                    activityReceived: streamActivityReceived) {
                    markEventStreamLive(configuration: configuration, generation: generation)
                }
            case .snapshotRequired:
                shouldResync = true
            case .ignored:
                break
            }
            if shouldResync { break }
        }

        if cursorAdvanced, let cursor = streamCursor {
            eventStreamCursors.save(cursor, environmentID: configuration.environmentID)
        }
        if !dirtyStreamSurfaces.isEmpty {
            scheduleEventStreamRefetch(configuration: configuration, generation: generation)
        }
        if shouldResync {
            streamResyncRequested = true
            cancelCurrentStream?()
        }
        return shouldResync
    }

    func setEventStreamState(_ newState: EventStreamState) {
        guard eventStreamState != newState else { return }
        eventStreamState = newState
        eventStreamStateAssignmentCount += 1
    }

    private func markEventStreamLive(
        configuration: EventStreamConfiguration,
        generation: Int
    ) {
        guard isCurrentEventStream(configuration, generation: generation) else { return }
        setEventStreamState(.live)
        startQuietBoardRefreshes(configuration: configuration, generation: generation)
    }

    private func fetchAndApplySpineSnapshot(
        _ configuration: EventStreamConfiguration,
        generation: Int
    ) async -> EventStreamSnapshotResult {
        while isAnyReadOrWriteBusy,
              isCurrentEventStream(configuration, generation: generation),
              !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard isCurrentEventStream(configuration, generation: generation) else { return .transient }
        eventRefetchTask?.cancel()
        eventRefetchTask = nil
        isRefetchingStreamChanges = true
        defer { isRefetchingStreamChanges = false }
        let client: BridgeClient
        do {
            client = try BridgeClient(bridgeUrl: configuration.bridgeURL, authKind: configuration.authKind)
            let snapshot = try await client.fetchSpineSnapshot(token: configuration.token)
            guard isCurrentEventStream(configuration, generation: generation) else { return .transient }
            let stamp = nowStamp()
            if requests != snapshot.tasks { requests = snapshot.tasks }
            if agents != snapshot.agents { agents = snapshot.agents }
            connection = .live
            fetchedAt = stamp
            statusDetail = "The board for \(activeEnvironmentName) is up to date."
            agentsFeed = NativeFeedState(status: .live, fetchedAt: stamp, error: nil)
            store.saveCachedBoard(
                environmentId: configuration.environmentID,
                requests: snapshot.tasks,
                fetchedAt: stamp)
            store.saveCached(
                NativeAgentsCache(agents: snapshot.agents, fetchedAt: stamp),
                bucket: "agents",
                scope: configuration.environmentID)
            let cursor = EventStreamCursor(
                seq: snapshot.seq,
                streamId: snapshot.streamId,
                bridgeIdentityId: configuration.identityID,
                updatedAt: stamp)
            streamCursor = cursor
            lastAppliedStreamSequence = snapshot.seq
            eventStreamCursors.save(cursor, environmentID: configuration.environmentID)
            if capabilities.execution.events, !isLoadingNotifications {
                await loadBoardEvents(force: true)
            }
            dirtyStreamSurfaces.subtract([.board, .events, .agents])
            if !dirtyStreamSurfaces.isEmpty {
                scheduleEventStreamRefetch(configuration: configuration, generation: generation)
            }
            return .applied
        } catch {
            guard isCurrentEventStream(configuration, generation: generation) else { return .transient }
            if let bridgeError = error as? BridgeError,
               case .http(let status, _) = bridgeError {
                switch status {
                case 401, 403: return .unauthorized
                case 404: return .unsupported
                default: return .transient
                }
            }
            return .transient
        }
    }

    private func scheduleEventStreamRefetch(
        configuration: EventStreamConfiguration,
        generation: Int
    ) {
        eventRefetchTask?.cancel()
        eventRefetchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: EventStreamSupervisor.quietIntervalNanoseconds)
            guard !Task.isCancelled, let self,
                  self.isCurrentEventStream(configuration, generation: generation) else { return }
            await self.refetchDirtyEventStreamSurfaces(
                configuration: configuration,
                generation: generation)
        }
    }

    private func refetchDirtyEventStreamSurfaces(
        configuration: EventStreamConfiguration,
        generation: Int
    ) async {
        guard isCurrentEventStream(configuration, generation: generation),
              !dirtyStreamSurfaces.isEmpty else { return }
        guard !isAnyReadOrWriteBusy else {
            scheduleEventStreamRefetch(configuration: configuration, generation: generation)
            return
        }
        let surfaces = dirtyStreamSurfaces
        dirtyStreamSurfaces = []
        isRefetchingStreamChanges = true
        await refresh(tryEventStream: false)
        guard isCurrentEventStream(configuration, generation: generation) else {
            isRefetchingStreamChanges = false
            return
        }
        if surfaces.contains(.events), capabilities.execution.events, !isLoadingNotifications {
            await loadBoardEvents(force: true)
        }
        if surfaces.contains(.agents),
           (agentsFeed.status == .live || agentsFeed.status == .cached),
           !isLoadingAgents {
            await loadAgents(force: true)
        }
        if surfaces.contains(.outputs),
           capabilities.outputs.list,
           (outputsFeed.status == .live || outputsFeed.status == .cached),
           !isLoadingOutputs {
            await loadBoardOutputs(force: true)
        }
        let taskIDs = surfaces.compactMap { surface -> String? in
            if case .taskDetail(let id) = surface { return id }
            return nil
        }.sorted()
        for taskID in taskIDs {
            guard isCurrentEventStream(configuration, generation: generation) else { break }
            guard let detail = taskDetailStates[taskID], !detail.isLoading else { continue }
            await loadTaskDetail(
                requestID: taskID,
                initialRequest: requests.first { $0.id == taskID })
        }
        isRefetchingStreamChanges = false
        if !dirtyStreamSurfaces.isEmpty {
            scheduleEventStreamRefetch(configuration: configuration, generation: generation)
        }
    }

    private func startQuietBoardRefreshes(
        configuration: EventStreamConfiguration,
        generation: Int
    ) {
        guard quietBoardRefreshTask == nil else { return }
        quietBoardRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = EventStreamSupervisor.quietBoardRefreshIntervalSeconds
                    * Double.random(in: 0.9...1.1)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      self.isCurrentEventStream(configuration, generation: generation),
                      self.eventStreamState == .live else { return }
                if !self.isAnyReadOrWriteBusy {
                    await self.refresh(tryEventStream: false)
                }
            }
        }
    }

    private func enterRegularRefreshFallback(
        configuration: EventStreamConfiguration,
        generation: Int,
        clearCursor: Bool
    ) {
        guard isCurrentEventStream(configuration, generation: generation) else { return }
        if clearCursor {
            eventStreamCursors.clear(environmentID: configuration.environmentID)
            streamCursor = nil
            lastAppliedStreamSequence = nil
        }
        unsupportedEnvironmentIDs.insert(configuration.environmentID)
        setEventStreamState(.checkingRegularly)
        quietBoardRefreshTask?.cancel()
        quietBoardRefreshTask = nil
        if !dirtyStreamSurfaces.isEmpty {
            scheduleEventStreamRefetch(configuration: configuration, generation: generation)
        }
        startFallbackRefreshes(configuration: configuration, generation: generation)
    }

    private func startFallbackRefreshes(
        configuration: EventStreamConfiguration,
        generation: Int
    ) {
        guard fallbackRefreshTask == nil else { return }
        fallbackRefreshTask = Task { [weak self] in
            var nextProbeAt = Date().addingTimeInterval(
                EventStreamSupervisor.streamProbeIntervalSeconds)
            while !Task.isCancelled {
                let interval = EventStreamSupervisor.fallbackIntervalSeconds
                    * Double.random(in: 0.8...1.2)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      self.isCurrentEventStream(configuration, generation: generation) else { return }
                guard !self.isAnyReadOrWriteBusy else { continue }
                let probeDue = Date() >= nextProbeAt
                await self.performBoundedRefresh(
                    configuration: configuration,
                    generation: generation)
                guard self.isCurrentEventStream(configuration, generation: generation) else { return }
                // Nothing answered, so this is a lost connection and not one
                // without live updates. Waiting for it to answer brings live
                // updates back at once instead of at the next probe.
                if probeDue || self.connection != .live {
                    nextProbeAt = Date().addingTimeInterval(
                        EventStreamSupervisor.streamProbeIntervalSeconds)
                    self.fallbackRefreshTask = nil
                    self.startEventStreamIfEligible(forceProbe: true)
                    if self.eventStreamTask != nil || self.connectionRetryTask != nil { return }
                    guard self.isCurrentEventStream(configuration, generation: generation) else { return }
                    self.setEventStreamState(.checkingRegularly)
                    self.startFallbackRefreshes(
                        configuration: configuration,
                        generation: generation)
                    return
                }
            }
        }
    }

    private func performBoundedRefresh(
        configuration: EventStreamConfiguration,
        generation: Int
    ) async {
        guard isCurrentEventStream(configuration, generation: generation),
              !isAnyReadOrWriteBusy else { return }
        let reloadAgents = agentsFeed.status == .live || agentsFeed.status == .cached
        let reloadOutputs = capabilities.outputs.list
            && (outputsFeed.status == .live || outputsFeed.status == .cached)
        await refresh(tryEventStream: false)
        guard isCurrentEventStream(configuration, generation: generation) else { return }
        if capabilities.execution.events, !isLoadingNotifications {
            await loadBoardEvents(force: true)
        }
        if reloadAgents, !isLoadingAgents {
            await loadAgents(force: true)
        }
        if reloadOutputs, capabilities.outputs.list, !isLoadingOutputs {
            await loadBoardOutputs(force: true)
        }
    }

    private func waitBeforeReconnect(attempt: Int) async {
        let delay = reconnectDelay(attempt)
        guard delay > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }

    private func isCurrentEventStream(
        _ configuration: EventStreamConfiguration,
        generation: Int
    ) -> Bool {
        guard EventStreamSupervisor.isCurrentGeneration(generation, current: eventStreamGeneration),
              applicationIsActive,
              streamConfiguration == configuration,
              source == .environment(id: configuration.environmentID),
              let entry = registry.entry(id: configuration.environmentID),
              entry.bridgeUrl == configuration.bridgeURL,
              entry.authKind == configuration.authKind,
              entry.identity?.id == configuration.identityID,
              identityState != .mismatch,
              capabilities.execution.events else { return false }
        return (savedToken(configuration.environmentID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines) == configuration.token
    }

    private var isAnyReadOrWriteBusy: Bool {
        isRefreshing || isWriting || isLoadingNotifications || isLoadingAgents || isLoadingOutputs
            || isRefetchingStreamChanges || taskDetailStates.values.contains(where: \.isLoading)
    }

    private func stopNativeLiveUpdates() {
        eventStreamGeneration += 1
        eventStreamTask?.cancel()
        eventStreamTask = nil
        fallbackRefreshTask?.cancel()
        fallbackRefreshTask = nil
        quietBoardRefreshTask?.cancel()
        quietBoardRefreshTask = nil
        connectionRetryTask?.cancel()
        connectionRetryTask = nil
        connectionRetryAttempt = 0
        eventBatchFlushTask?.cancel()
        eventBatchFlushTask = nil
        eventRefetchTask?.cancel()
        eventRefetchTask = nil
        cancelCurrentStream?()
        cancelCurrentStream = nil
        streamConfiguration = nil
        streamCursor = nil
        lastAppliedStreamSequence = nil
        pendingStreamMessages = []
        dirtyStreamSurfaces = []
        streamHelloReceived = false
        streamActivityReceived = false
        streamResyncRequested = false
        isRefetchingStreamChanges = false
        setEventStreamState(.off)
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
        OutputHumanTitle.key(taskID: taskID, outputID: outputID)
    }

    private func cacheOutputTextSummary(_ content: HermesOutputContent, key: String) {
        let text = content.preview ?? content.content
        let summary = OutputPlainTerms.parse(text)
        guard outputTextSummaries[key] != summary else { return }
        if let summary {
            outputTextSummaries[key] = summary
        } else {
            outputTextSummaries.removeValue(forKey: key)
        }
        invalidateOfficeScreenModel()
    }

    private func outputProvenanceKey(taskID: String, outputID: String) -> String {
        "\(taskID.utf8.count):\(taskID)\(outputID)"
    }

    /// Clears every local notification flag for a connection that
    /// cannot send notifications, without any network call.
    private func forgetPushLocally(environmentID: String) {
        var settings = pushConnectionSettings(for: environmentID)
        settings.enabled = false
        settings.hasConfirmedRegistration = false
        pushPreferenceStore.saveConnectionSettings(settings, environmentID: environmentID)
        registeredPushTokens.removeValue(forKey: environmentID)
        registeredPushSettings.removeValue(forKey: environmentID)
        pushRegistrationStates[environmentID] = .unsupported
    }

    private func savePushSettings(_ settings: NativePushConnectionSettings, environmentID: String) {
        pushPreferenceStore.saveConnectionSettings(settings, environmentID: environmentID)
        guard settings.enabled else { return }
        Task {
            await registerPush(
                for: environmentID,
                force: true,
                requireActiveConnection: true)
        }
    }

    private func registerPush(
        for environmentID: String,
        force: Bool,
        requireActiveConnection: Bool
    ) async {
        let settings = pushConnectionSettings(for: environmentID)
        guard settings.enabled else {
            pushRegistrationStates[environmentID] = .off
            return
        }
        guard source != .demo else {
            pushRegistrationStates[environmentID] = .demo
            return
        }
        guard pushDeviceEnabled, pushPermissionState == .allowed else {
            pushRegistrationStates[environmentID] = .needsDevicePermission
            return
        }
        guard let entry = registry.entry(id: environmentID) else {
            pushRegistrationStates[environmentID] = .needsConnection
            return
        }
        guard entry.pairing == nil else {
            pushRegistrationStates[environmentID] = .unsupported
            return
        }
        if requireActiveConnection {
            guard source == .environment(id: environmentID),
                  connection == .live,
                  identityState == .verified,
                  hasToken(for: environmentID) else {
                pushRegistrationStates[environmentID] = .needsConnection
                return
            }
        } else {
            guard entry.identity != nil,
                  entry.verifiedCapabilities != nil,
                  hasToken(for: environmentID) else {
                pushRegistrationStates[environmentID] = .needsConnection
                return
            }
        }

        guard let token = pushDeviceToken,
              let topic = Bundle.main.bundleIdentifier,
              !topic.isEmpty else {
            pushRegistrationStates[environmentID] = .settingUp
            guard NativePushAppDelegate.registerForRemoteNotifications() else {
                pushRegistrationStates[environmentID] = .failed
                return
            }
            return
        }

        if !force,
           registeredPushTokens[environmentID] == token,
           registeredPushSettings[environmentID] == settings {
            pushRegistrationStates[environmentID] = .registered
            return
        }

        guard let bridgeToken = KeychainStore.token(for: environmentID),
              !bridgeToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            pushRegistrationStates[environmentID] = .needsConnection
            return
        }

        let body = NativePushRegistrationBody(
            deviceToken: token,
            platform: .current,
            topic: topic,
            preferences: settings.preferences,
            showTaskNames: settings.showTaskNames)
        pushRegistrationStates[environmentID] = .settingUp
        do {
            try await pushRegistrationClient.register(
                baseURLString: entry.bridgeUrl,
                bridgeToken: bridgeToken,
                body: body,
                authKind: entry.authKind)
            var savedSettings = settings
            savedSettings.hasConfirmedRegistration = true
            pushPreferenceStore.saveConnectionSettings(savedSettings, environmentID: environmentID)
            registeredPushTokens[environmentID] = token
            registeredPushSettings[environmentID] = savedSettings
            pushRegistrationStates[environmentID] = .registered
        } catch NativePushRegistrationError.unsupported {
            if settings.hasConfirmedRegistration || registeredPushTokens[environmentID] != nil {
                pushRegistrationStates[environmentID] = .failed
            } else {
                pushRegistrationStates[environmentID] = .unsupported
            }
        } catch {
            pushRegistrationStates[environmentID] = .failed
        }
    }

    private func unregisterPushForEveryConnection(
        deviceToken: String? = nil
    ) async {
        for entry in registry.environments {
            let settings = pushConnectionSettings(for: entry.id)
            if settings.hasConfirmedRegistration || registeredPushTokens[entry.id] != nil {
                pushRegistrationStates[entry.id] = .turningOff
            }
        }
        for entry in registry.environments {
            let settings = pushConnectionSettings(for: entry.id)
            guard settings.enabled
                    || settings.hasConfirmedRegistration
                    || registeredPushTokens[entry.id] != nil else {
                pushRegistrationStates[entry.id] = .off
                continue
            }
            await unregisterPush(for: entry.id, deviceToken: deviceToken)
        }
    }

    private func unregisterPush(
        for environmentID: String,
        deviceToken: String? = nil
    ) async {
        if registry.entry(id: environmentID)?.pairing != nil {
            forgetPushLocally(environmentID: environmentID)
            return
        }
        guard let entry = registry.entry(id: environmentID),
              let bridgeToken = KeychainStore.token(for: environmentID) else {
            if pushConnectionSettings(for: environmentID).hasConfirmedRegistration
                || registeredPushTokens[environmentID] != nil {
                pushRegistrationStates[environmentID] = .removalFailed
            } else {
                pushRegistrationStates[environmentID] = .off
            }
            return
        }
        let token = deviceToken
            ?? registeredPushTokens[environmentID]
            ?? pushDeviceToken
            ?? (Bundle.main.bundleIdentifier.flatMap { KeychainStore.pushDeviceToken(for: $0) })
        guard let token else {
            let settings = pushConnectionSettings(for: environmentID)
            pushRegistrationStates[environmentID] =
                settings.hasConfirmedRegistration || registeredPushTokens[environmentID] != nil
                    ? .removalFailed
                    : .off
            return
        }
        await unregisterPush(
            entry: entry,
            bridgeToken: bridgeToken,
            deviceToken: token,
            updateState: true)
    }

    private func unregisterPush(
        entry: EnvironmentEntry,
        bridgeToken: String,
        deviceToken: String,
        updateState: Bool,
        wasConfirmed: Bool = false
    ) async {
        let environmentID = entry.id
        // Never send an approved device's issued secret to the
        // original-connections-only notification route, and never
        // report a removal failure for a registration that could
        // not have existed. A removed connection keeps no settings.
        guard entry.pairing == nil else {
            registeredPushTokens.removeValue(forKey: environmentID)
            registeredPushSettings.removeValue(forKey: environmentID)
            if updateState { forgetPushLocally(environmentID: environmentID) }
            return
        }
        guard let topic = Bundle.main.bundleIdentifier, !topic.isEmpty else {
            if updateState { pushRegistrationStates[environmentID] = .removalFailed }
            else { pushNotice = "Couldn’t turn off notifications for a removed connection." }
            return
        }
        let body = NativePushUnregistrationBody(
            deviceToken: deviceToken,
            platform: .current,
            topic: topic)
        do {
            try await pushRegistrationClient.unregister(
                baseURLString: entry.bridgeUrl,
                bridgeToken: bridgeToken,
                body: body,
                authKind: entry.authKind)
            registeredPushTokens.removeValue(forKey: environmentID)
            registeredPushSettings.removeValue(forKey: environmentID)
            if updateState {
                var settings = pushConnectionSettings(for: environmentID)
                settings.hasConfirmedRegistration = false
                pushPreferenceStore.saveConnectionSettings(settings, environmentID: environmentID)
                pushRegistrationStates[environmentID] =
                    pushConnectionSettings(for: environmentID).enabled ? .needsConnection : .off
            }
        } catch NativePushRegistrationError.unsupported {
            let hadRegistration = wasConfirmed
                || pushConnectionSettings(for: environmentID).hasConfirmedRegistration
                || registeredPushTokens[environmentID] != nil
            if hadRegistration {
                if updateState { pushRegistrationStates[environmentID] = .removalFailed }
                else { pushNotice = "Couldn’t turn off notifications for a removed connection." }
            } else if updateState {
                pushRegistrationStates[environmentID] =
                    pushConnectionSettings(for: environmentID).enabled ? .needsConnection : .off
            }
        } catch {
            if updateState {
                pushRegistrationStates[environmentID] = .removalFailed
            } else {
                pushNotice = "Couldn’t turn off notifications for a removed connection."
            }
        }
    }

    private func nowStamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    private func errorText(_ error: Error) -> String {
        (error as? BridgeError)?.description ?? error.localizedDescription
    }

    private func bridgeHTTPStatus(_ error: Error) -> Int? {
        guard let bridgeError = error as? BridgeError,
              case let .http(status, _) = bridgeError else { return nil }
        return status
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
