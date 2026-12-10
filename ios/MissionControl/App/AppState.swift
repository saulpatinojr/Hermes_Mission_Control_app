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

    @Published private(set) var requests: [HermesRequest] = []
    @Published private(set) var connection: ConnectionState = .offline
    @Published private(set) var identityState: IdentityState = .unverified
    @Published private(set) var bridgeIdentity: BridgeIdentity?
    @Published private(set) var fetchedAt: String?
    @Published private(set) var statusDetail: String = "No board data has been loaded."
    @Published private(set) var isRefreshing = false

    private let store = RegistryStore()

    init() {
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
        return .effective(verified: entry.verifiedCapabilities?.flags, identityState: identityState)
    }

    // MARK: - Source selection

    func selectDemo() {
        source = .demo
        store.saveDataSource(.demo)
        Task { await refresh() }
    }

    func selectEnvironment(id: String) {
        guard registry.entry(id: id) != nil else { return }
        source = .environment(id: id)
        registry.activeId = id
        store.saveRegistry(registry)
        store.saveDataSource(.environment(id: id))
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
            store.clearCachedBoard(environmentId: id)
            if source == .environment(id: id) {
                identityState = .unverified
                bridgeIdentity = nil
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
        if source == .environment(id: id) {
            selectDemo()
        }
    }

    func hasToken(for environmentId: String) -> Bool {
        !(KeychainStore.token(for: environmentId) ?? "").isEmpty
    }

    // MARK: - Read path

    func refresh() async {
        switch source {
        case .demo:
            requests = DemoBoard.requests
            connection = .simulated
            identityState = .unverified
            bridgeIdentity = nil
            fetchedAt = nil
            statusDetail = "Demo data — simulated environment. No bridge is contacted."
            return
        case .environment(let id):
            guard let entry = registry.entry(id: id) else {
                requests = []
                connection = .offline
                statusDetail = "The selected environment no longer exists."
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
            statusDetail = (error as? BridgeError)?.description ?? error.localizedDescription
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
            statusDetail = "Board fetched from \(entry.name)."
        } catch {
            let detail = (error as? BridgeError)?.description ?? error.localizedDescription
            if let cached = store.loadCachedBoard(environmentId: entry.id) {
                requests = cached.requests
                fetchedAt = cached.fetchedAt
                connection = .cached
                statusDetail = "Showing the last successful fetch. Refresh failed: \(detail)"
            } else {
                requests = []
                connection = .offline
                statusDetail = "No cached board is available. Refresh failed: \(detail)"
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
    }
}
