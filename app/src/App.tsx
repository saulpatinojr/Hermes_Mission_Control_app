import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent, type ReactNode } from 'react';
import { Link, Route, Switch, Router as WouterRouter, useLocation } from 'wouter';
import {
  Activity, AlertCircle, Archive, ArrowLeft, ArrowUpRight, Bell, Bot, Check, CheckCircle2,
  ChevronRight, CircleDot, Clock3, FileText, Filter, Gauge, LayoutDashboard, ListTodo,
  MessageSquare, Plus, RefreshCw, Search, Settings, ShieldAlert, X,
} from 'lucide-react';
import { MockAdapter } from './lib/mock-adapter';
import {
  createEnvironmentAdapter, DesktopAdapter, normalizeBaseUrl, readDesktopBoardCacheFetchedAt,
  type BoardReconnectDelta, type BridgeIdentity, type DesktopWriteAdapter,
} from './lib/desktop-adapter';
import {
  addEnvironment, loadEnvironmentRegistry, saveEnvironmentRegistry, setActiveEnvironment,
  removeEnvironment, sourceAfterEnvironmentRemoval, updateEnvironment,
  type EnvironmentEntry, type EnvironmentRegistry,
} from './lib/environments';
import {
  DesktopNewRequestForm, DesktopPhaseTwoControls,
  type DesktopActionPerformer, type DesktopActionResult, type DesktopActionSuccessMessage,
} from './components/desktop-phase-two-controls';
import {
  OutputsPage, RequestOutputsSection,
  type OutputContentReader, type OutputFeedState,
} from './components/output-views';
import type {
  HermesAdapter, HermesAgent, HermesBoardEvent, HermesCapabilities, HermesComment, HermesDemoActions,
  HermesEnvironment, HermesHealth, HermesNotification, HermesOutput, HermesRequest, HermesRequestStatus,
  HermesRun, HermesTaskDetail, HermesTaskEvent,
} from './lib/hermes-types';
import { countUnread, deriveNotifications, readSeenEventCursor, writeSeenEventCursor } from './lib/notifications';
import {
  buildPushEnvironmentInput, classifyPushEnvironment, runPushSubscribe, runPushUnsubscribe, type PushUiState,
} from './lib/push';

const mockAdapter = new MockAdapter();
const demoActions: HermesDemoActions = mockAdapter;
const DATA_SOURCE_KEY = 'hermes.data-source.v1';
const requestStatuses: HermesRequestStatus[] = ['triage', 'todo', 'ready', 'running', 'blocked', 'review', 'done', 'archived'];
type DataSource = string;
const navItems = [
  { href: '/', label: 'Requests', icon: ListTodo },
  { href: '/board', label: 'Board', icon: LayoutDashboard },
  { href: '/agents', label: 'Agents', icon: Bot },
  { href: '/outputs', label: 'Outputs', icon: FileText },
  { href: '/notifications', label: 'Notifications', icon: Bell },
  { href: '/office', label: 'Office', icon: Gauge },
  { href: '/settings', label: 'Settings', icon: Settings },
];
const mobileNavItems = navItems.filter((item) => item.label !== 'Office');

type WorkspaceData = {
  adapter: HermesAdapter;
  source: DataSource;
  requests: HermesRequest[];
  agents: HermesAgent[];
  outputs: HermesOutput[];
  outputFeed: OutputFeedState;
  boardEvents: HermesBoardEvent[];
  notifications: HermesNotification[];
  notificationFeed: NotificationFeedState;
  capabilities: HermesCapabilities;
  environment: HermesEnvironment;
  health: HermesHealth;
  reconnectDelta: BoardReconnectDelta | null;
};

type BoardEventsReader = {
  listBoardEvents(options?: { limit?: number; before?: string }): Promise<{
    events: HermesBoardEvent[];
    nextBefore: string | null;
  }>;
};

type TaskOutputsReader = {
  listTaskOutputs(requestId: string): Promise<HermesOutput[] | null>;
};

type WorkspaceAdapter = HermesAdapter & BoardEventsReader & TaskOutputsReader & OutputContentReader;
type ReconnectDeltaAdapter = {
  getReconnectDelta?(): BoardReconnectDelta | null;
  dismissReconnectDelta?(): void;
};

type NotificationFeedState = {
  status: 'live' | 'cached' | 'offline' | 'demo';
  fetchedAt: string | null;
  error: string | null;
};

function readDataSource(registry: EnvironmentRegistry): DataSource {
  const activeEntry = registry.environments.find((entry) => entry.id === registry.activeId);
  try {
    const stored = window.localStorage.getItem(DATA_SOURCE_KEY);
    if (stored === 'demo') return 'demo';
    if (stored === 'desktop') return activeEntry?.id ?? 'demo';
    if (stored && registry.environments.some((entry) => entry.id === stored)) return stored;
    return activeEntry?.id ?? 'demo';
  } catch {
    return activeEntry?.id ?? 'demo';
  }
}

async function fetchBoardEventHistory(adapter: BoardEventsReader, cursor: number | null): Promise<HermesBoardEvent[]> {
  const events: HermesBoardEvent[] = [];
  const seenCursors = new Set<string>();
  let before: string | undefined;
  while (true) {
    const page = await adapter.listBoardEvents({ limit: 100, ...(before ? { before } : {}) });
    events.push(...page.events);
    if (!page.nextBefore || cursor === null || page.events.some((event) => Number(event.id) <= cursor)) break;
    if (seenCursors.has(page.nextBefore)) throw new Error('The events feed repeated a pagination cursor.');
    seenCursors.add(page.nextBefore);
    before = page.nextBefore;
  }
  return events;
}

function useWorkspace(adapter: WorkspaceAdapter, source: DataSource) {
  const cursorScope = source === 'demo' ? 'demo' : source;
  const [data, setData] = useState<WorkspaceData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const generation = useRef(0);
  const eventFeedCache = useRef<{
    adapter: WorkspaceAdapter;
    source: DataSource;
    events: HermesBoardEvent[];
    fetchedAt: string;
  } | null>(null);
  const outputFeedCache = useRef<{
    adapter: WorkspaceAdapter;
    source: DataSource;
    outputs: HermesOutput[];
    fetchedAt: string;
  } | null>(null);
  const [seenEventCursor, setSeenEventCursor] = useState<number | null>(() => readSeenEventCursor(cursorScope));
  const seenEventCursorRef = useRef(seenEventCursor);
  const updateSeenEventCursor = useCallback((cursor: number) => {
    seenEventCursorRef.current = cursor;
    setSeenEventCursor(cursor);
  }, []);
  const markNotificationsSeen = useCallback((eventId: number) => {
    const current = seenEventCursorRef.current;
    if (current !== null && eventId <= current) return;
    writeSeenEventCursor(cursorScope, eventId);
    updateSeenEventCursor(eventId);
  }, [cursorScope, updateSeenEventCursor]);
  const refresh = useCallback(async (): Promise<boolean> => {
    const currentGeneration = generation.current + 1;
    generation.current = currentGeneration;
    setLoading(true);
    setError('');
    try {
      await adapter.connect();
      const [requests, health] = await Promise.all([adapter.listRequests(), adapter.getHealth()]);
      const reconnectDelta = (adapter as WorkspaceAdapter & ReconnectDeltaAdapter).getReconnectDelta?.() ?? null;
      const eventsResult = fetchBoardEventHistory(adapter, seenEventCursorRef.current)
        .then((events) => ({ ok: true as const, events }))
        .catch((reason: unknown) => ({ ok: false as const, reason }));
      const [agents, capabilities, fetchedEvents] = await Promise.all([
        adapter.listAgents(), adapter.getCapabilities(),
        eventsResult,
      ]);
      let outputs: HermesOutput[];
      let outputFeed: OutputFeedState;
      if (!capabilities.outputs.list) {
        outputs = [];
        outputFeed = { status: 'disabled', fetchedAt: null, error: null };
      } else {
        try {
          outputs = await adapter.listOutputs();
          const fetchedAt = new Date().toISOString();
          outputFeedCache.current = { adapter, source, outputs, fetchedAt };
          outputFeed = { status: source === 'demo' ? 'demo' : 'live', fetchedAt, error: null };
        } catch (reason) {
          const cached = outputFeedCache.current;
          if (cached?.adapter === adapter && cached.source === source) {
            outputs = cached.outputs;
            outputFeed = {
              status: source === 'demo' ? 'demo' : 'cached',
              fetchedAt: cached.fetchedAt,
              error: errorMessage(reason),
            };
          } else {
            outputs = [];
            outputFeed = {
              status: source === 'demo' ? 'demo' : 'offline',
              fetchedAt: null,
              error: errorMessage(reason),
            };
          }
        }
      }
      let boardEvents: HermesBoardEvent[];
      let notificationFeed: NotificationFeedState;
      if (fetchedEvents.ok) {
        boardEvents = fetchedEvents.events;
        const fetchedAt = new Date().toISOString();
        eventFeedCache.current = { adapter, source, events: boardEvents, fetchedAt };
        notificationFeed = {
          status: source === 'demo' ? 'demo' : 'live',
          fetchedAt,
          error: null,
        };
        if (seenEventCursorRef.current === null && boardEvents.length) {
          const newestEventId = Number(boardEvents[0]?.id);
          if (Number.isSafeInteger(newestEventId)) {
            writeSeenEventCursor(cursorScope, newestEventId);
            updateSeenEventCursor(newestEventId);
          }
        }
      } else {
        const cached = eventFeedCache.current;
        if (cached?.adapter === adapter && cached.source === source) {
          boardEvents = cached.events;
          notificationFeed = {
            status: source === 'demo' ? 'demo' : 'cached',
            fetchedAt: cached.fetchedAt,
            error: errorMessage(fetchedEvents.reason),
          };
        } else {
          boardEvents = [];
          notificationFeed = {
            status: source === 'demo' ? 'demo' : 'offline',
            fetchedAt: null,
            error: errorMessage(fetchedEvents.reason),
          };
        }
      }
      const environment = await adapter.getEnvironment();
      if (generation.current !== currentGeneration) return false;
      setData({
        adapter, source, requests, agents, outputs, capabilities, environment, health,
        reconnectDelta,
        outputFeed,
        boardEvents,
        notifications: deriveNotifications(boardEvents),
        notificationFeed,
      });
      return true;
    } catch (reason) {
      if (generation.current === currentGeneration) {
        setError(reason instanceof Error ? reason.message : 'Unable to load the adapter data.');
      }
      return false;
    } finally {
      if (generation.current === currentGeneration) setLoading(false);
    }
  }, [adapter, cursorScope, source]);
  useEffect(() => {
    const cursor = readSeenEventCursor(cursorScope);
    seenEventCursorRef.current = cursor;
    setSeenEventCursor(cursor);
  }, [cursorScope]);
  useEffect(() => {
    void refresh();
    return () => { generation.current += 1; };
  }, [refresh]);
  const visibleData = data?.adapter === adapter && data.source === source ? data : null;
  const dismissReconnectDelta = useCallback(() => {
    (adapter as WorkspaceAdapter & ReconnectDeltaAdapter).dismissReconnectDelta?.();
    setData((current) => current?.adapter === adapter && current.source === source
      ? { ...current, reconnectDelta: null }
      : current);
  }, [adapter, source]);
  return {
    data: visibleData, loading: loading || !visibleData, error, refresh, adapter, source,
    dismissReconnectDelta,
    seenEventCursor, markNotificationsSeen,
  };
}

function App() {
  const [registry, setRegistry] = useState<EnvironmentRegistry>(loadEnvironmentRegistry);
  const registryRef = useRef(registry);
  registryRef.current = registry;
  const [source, setSourceState] = useState<DataSource>(() => readDataSource(registry));
  const sourceEnvironment = source === 'demo'
    ? null
    : registry.environments.find((entry) => entry.id === source) ?? null;
  const selectedEnvironment = sourceEnvironment
    ?? registry.environments.find((entry) => entry.id === registry.activeId)
    ?? null;
  const desktopLabel = selectedEnvironment?.name || 'Desktop';
  const recordIdentityForEntry = useCallback((
    environmentId: string,
    bridgeUrl: string,
    token: string,
    identity: BridgeIdentity,
  ) => {
    const current = registryRef.current;
    const existing = current.environments.find((entry) => entry.id === environmentId);
    if (!existing || existing.bridgeUrl !== bridgeUrl || existing.token !== token) return;
    if (existing.identity?.id === identity.id
      && existing.identity.name === identity.name
      && existing.identity.role === identity.role) return;
    const updated: EnvironmentRegistry = {
      ...current,
      environments: current.environments.map((entry) => entry.id === environmentId
        ? { ...entry, identity: { ...identity } }
        : entry),
    };
    saveEnvironmentRegistry(updated);
    registryRef.current = updated;
    setRegistry(updated);
  }, []);
  const adapter = useMemo<WorkspaceAdapter>(() => source === 'demo'
    ? mockAdapter
    : sourceEnvironment
      ? createEnvironmentAdapter(sourceEnvironment, {
        onIdentityRecorded: (identity) => recordIdentityForEntry(
          sourceEnvironment.id,
          sourceEnvironment.bridgeUrl,
          sourceEnvironment.token,
          identity,
        ),
      })
      : mockAdapter,
  [
    source,
    sourceEnvironment?.id,
    sourceEnvironment?.bridgeUrl,
    sourceEnvironment?.token,
    sourceEnvironment?.verifiedCapabilities,
    sourceEnvironment?.identity,
    sourceEnvironment?.name,
    recordIdentityForEntry,
  ]);
  const workspace = useWorkspace(adapter, source);
  const unreadCount = countUnread(workspace.data?.notifications ?? [], workspace.seenEventCursor);
  const [toast, setToast] = useState('');
  const showToast = useCallback((message: string) => {
    setToast(message);
    window.setTimeout(() => setToast(''), 2600);
  }, []);

  const setSource = useCallback((next: DataSource) => {
    const target = next === 'desktop' ? registry.activeId ?? 'demo' : next;
    setSourceState(target);
    try { window.localStorage.setItem(DATA_SOURCE_KEY, target); } catch { /* Mode remains available for this session. */ }
    if (target !== 'demo' && registry.environments.some((entry) => entry.id === target)) {
      const updated = setActiveEnvironment(registry, target);
      try { saveEnvironmentRegistry(updated); } catch { /* The selected environment remains active for this session. */ }
      if (updated.activeId !== registry.activeId) {
        setRegistry(updated);
      }
    }
  }, [registry]);

  const saveEnvironmentEntry = useCallback((
    input: { name: string; bridgeUrl: string; token: string },
    environmentId?: string,
  ) => {
    const updated = environmentId
      ? updateEnvironment(registry, environmentId, input)
      : addEnvironment(registry, input);
    saveEnvironmentRegistry(updated);
    setRegistry(updated);
  }, [registry]);

  const removeEnvironmentEntry = useCallback((environmentId: string) => {
    const nextSource = sourceAfterEnvironmentRemoval(source, registry.activeId, environmentId);
    const updated = removeEnvironment(registry, environmentId);
    saveEnvironmentRegistry(updated);
    setRegistry(updated);
    if (nextSource !== source) {
      setSourceState(nextSource);
      try { window.localStorage.setItem(DATA_SOURCE_KEY, nextSource); } catch { /* Demo remains selected for this session. */ }
    }
  }, [registry, source]);

  useEffect(() => {
    if (source === 'demo'
      || registry.activeId === source
      || !registry.environments.some((entry) => entry.id === source)) return;
    const updated = setActiveEnvironment(registry, source);
    setRegistry(updated);
    try { saveEnvironmentRegistry(updated); } catch { /* The active environment remains selected for this session. */ }
  }, [registry, source]);

  useEffect(() => {
    if (source === 'demo') return undefined;
    const timer = window.setInterval(workspace.refresh, 30_000);
    return () => window.clearInterval(timer);
  }, [source, workspace.refresh]);

  const runAction = useCallback(async (action: () => Promise<unknown>, message: string) => {
    if (source !== 'demo') {
      showToast('Desktop mode is read-only.');
      return;
    }
    try {
      await action();
      workspace.refresh();
      showToast(message);
    } catch (reason) {
      showToast(reason instanceof Error ? reason.message : 'Action failed.');
    }
  }, [source, workspace.refresh, showToast]);

  const performDesktopAction = useCallback<DesktopActionPerformer>(async (action, confirmation, successMessage): Promise<DesktopActionResult> => {
    if (source === 'demo' || !window.confirm(confirmation)) return 'cancelled';
    try {
      const actionResult = await action();
      const formatMessage = (message: DesktopActionSuccessMessage) =>
        typeof message === 'function' ? message(actionResult) : message;
      const refreshed = await workspace.refresh();
      if (refreshed) {
        showToast(formatMessage(successMessage));
        return 'success';
      }
      showToast(typeof successMessage === 'function'
        ? `${formatMessage(successMessage)} Bridge state refresh failed; check the connection.`
        : 'The bridge accepted the action, but refreshing state failed. Check the connection before retrying.');
      return 'failed';
    } catch (reason) {
      showToast(reason instanceof Error ? reason.message : 'The bridge action failed.');
      return 'failed';
    }
  }, [source, workspace.refresh, showToast]);

  return (
    <WouterRouter base={import.meta.env.BASE_URL.replace(/\/$/, '')}>
      <div className="app-shell noise">
        <Shell
          data={workspace.data}
          source={source}
          desktopLabel={desktopLabel}
          hasEnvironment={registry.activeId !== null}
          loading={workspace.loading}
          unreadCount={unreadCount}
          onSourceChange={setSource}
          onDismissReconnectDelta={workspace.dismissReconnectDelta}
        >
          {workspace.error ? (
            <ErrorState message={workspace.error} onRetry={workspace.refresh} />
          ) : workspace.loading && !workspace.data ? (
            <LoadingState source={source} />
          ) : workspace.data ? (
            <Switch>
              <Route path="/">
                <RequestsPage
                  data={workspace.data}
                  source={source === 'demo' ? 'demo' : 'desktop'}
                  environmentName={desktopLabel}
                  identityMismatch={workspace.data.environment.identityState === 'mismatch'}
                  isLive={workspace.data.environment.connection === 'live'}
                  desktopAdapter={source !== 'demo' && workspace.adapter instanceof DesktopAdapter ? workspace.adapter : null}
                  refresh={workspace.refresh}
                  runAction={runAction}
                  performDesktopAction={performDesktopAction}
                />
              </Route>
              <Route path="/board">
                <BoardPage requests={workspace.data.requests} source={source} />
              </Route>
              <Route path="/agents">
                <AgentsPage agents={workspace.data.agents} requests={workspace.data.requests} capabilities={workspace.data.capabilities} source={source} />
              </Route>
              <Route path="/outputs">
                <OutputsPage
                  outputs={workspace.data.outputs}
                  requests={workspace.data.requests}
                  capabilities={workspace.data.capabilities}
                  source={source === 'demo' ? 'demo' : 'desktop'}
                  feed={workspace.data.outputFeed}
                  reader={workspace.adapter}
                />
              </Route>
              <Route path="/notifications">
                <NotificationsPage
                  notifications={workspace.data.notifications}
                  feed={workspace.data.notificationFeed}
                  source={source}
                  unreadCount={unreadCount}
                  onOpen={workspace.markNotificationsSeen}
                />
              </Route>
              <Route path="/office"><OfficePage source={source} /></Route>
              <Route path="/settings">
                <SettingsPage
                  source={source}
                  onSourceChange={setSource}
                  environments={registry.environments}
                  activeEnvironmentId={registry.activeId}
                  onSaveEnvironment={saveEnvironmentEntry}
                  onRemoveEnvironment={removeEnvironmentEntry}
                  desktopLabel={desktopLabel}
                  environment={workspace.data.environment}
                  health={workspace.data.health}
                  capabilities={workspace.data.capabilities}
                  desktopAdapter={source !== 'demo' && workspace.adapter instanceof DesktopAdapter ? workspace.adapter : null}
                  refresh={workspace.refresh}
                />
              </Route>
              <Route path="/requests/:id">
                {(params) => (
                  <RequestDetailPage
                    id={params.id}
                    adapter={workspace.adapter}
                    outputReader={workspace.adapter}
                    source={source}
                    environmentName={desktopLabel}
                    identityMismatch={workspace.data!.environment.identityState === 'mismatch'}
                    isLive={workspace.data!.environment.connection === 'live'}
                    agents={workspace.data!.agents}
                    requests={workspace.data!.requests}
                    capabilities={workspace.data!.capabilities}
                    desktopAdapter={source !== 'demo' && workspace.adapter instanceof DesktopAdapter ? workspace.adapter : null}
                    performDesktopAction={performDesktopAction}
                    refreshKey={`${workspace.data!.environment.fetchedAt ?? ''}|${workspace.data!.requests.map((request) => `${request.id}:${request.status}:${request.comments.length}:${request.assignee}`).join('|')}`}
                    refresh={workspace.refresh}
                    runAction={runAction}
                  />
                )}
              </Route>
              <Route><NotFoundPage /></Route>
            </Switch>
          ) : <LoadingState source={source} />}
        </Shell>
        {toast && <div className="toast-note" role="status" data-testid="status-toast">{toast}</div>}
      </div>
    </WouterRouter>
  );
}

function Shell({ children, data, source, desktopLabel, hasEnvironment, loading, unreadCount, onSourceChange, onDismissReconnectDelta }: {
  children: ReactNode;
  data: WorkspaceData | null;
  source: DataSource;
  desktopLabel: string;
  hasEnvironment: boolean;
  loading: boolean;
  unreadCount: number;
  onSourceChange: (source: DataSource) => void;
  onDismissReconnectDelta: () => void;
}) {
  const [location] = useLocation();
  const requestCount = data?.requests.filter((request) => !['done', 'archived'].includes(request.status)).length ?? 0;
  const section = location.startsWith('/requests/') ? 'Request detail' : navItems.find((item) => item.href === location)?.label ?? 'Mission control';
  const identityMismatch = source !== 'demo' && data?.environment.identityState === 'mismatch';
  return (
    <div className="layout">
      <aside className="sidebar" aria-label="Primary navigation">
        <Link href="/" className="brand" data-testid="link-home">
          <span className="brand-mark"><Activity size={17} /></span>
          <span><span className="brand-name">Hermes</span><span className="brand-kicker">MISSION CONTROL</span></span>
        </Link>
        <div className="nav-label">Workspace</div>
        <nav>
          {navItems.map(({ href, label, icon: Icon }) => (
            <Link href={href} key={href} className={`nav-link ${location === href || (href === '/' && location.startsWith('/requests/')) ? 'active' : ''}`} data-testid={`nav-${label.toLowerCase()}`}>
              <Icon size={16} strokeWidth={1.8} /><span>{label}</span>
              {label === 'Requests' && <span className="count">{requestCount.toString().padStart(2, '0')}</span>}
              {label === 'Notifications' && unreadCount > 0 && <span className="notification-badge" aria-label={`${unreadCount} unread notifications`} data-testid="notifications-unread-badge">{unreadCount > 99 ? '99+' : unreadCount}</span>}
            </Link>
          ))}
        </nav>
        <div className="sidebar-spacer" />
        {source === 'demo' ? <div className="demo-card" data-testid="status-demo-mode">
          <div className="demo-tag"><CircleDot size={12} /> Demo environment</div>
          <p>Local sample state only. No Hermes service is connected and no agent work is running.</p>
        </div> : <div className="demo-card desktop-card" data-testid="status-desktop-mode">
          <div className="demo-tag"><CircleDot size={12} /> Desktop bridge</div>
          <p>Read-only board data from the configured bridge. Unsupported data is not simulated.</p>
        </div>}
        <div className="user-strip">
          <div className="avatar">MC</div>
          <div><div className="user-name">Mara Chen</div><div className="user-role">Workspace owner</div></div>
        </div>
      </aside>
      <div className="main-area">
        <header className="topbar">
          <div className="crumb">HERMES <span style={{ color: '#46505a' }}>/</span> <strong>{section}</strong></div>
          <Link href="/settings" className="settings-shortcut" data-testid="link-settings"><Settings size={14} /> Settings</Link>
        </header>
        <div className="source-control" aria-label="Data source selector">
          <span className="source-label">DATA SOURCE</span>
          <div className="source-switcher">
            <button type="button" className={source === 'demo' ? 'selected' : ''} onClick={() => onSourceChange('demo')} aria-pressed={source === 'demo'} data-testid="source-demo">Demo</button>
            <button type="button" className={source !== 'demo' ? 'selected' : ''} onClick={() => onSourceChange('desktop')} aria-pressed={source !== 'demo'} disabled={!hasEnvironment} data-testid="source-desktop">{desktopLabel}</button>
          </div>
          {source !== 'demo' && <span className={`connection-state ${identityMismatch ? 'state-identity-mismatch' : `state-${data?.environment.connection ?? (loading ? 'connecting' : 'offline')}`}`} data-testid="status-desktop-connection">
            {identityMismatch
              ? <><span>{desktopLabel}</span><strong className="identity-warning-badge" data-testid="status-identity-mismatch">IDENTITY MISMATCH · NOT LIVE · WRITES DISABLED</strong></>
              : data?.environment.connection === 'live'
                ? `${desktopLabel} · LIVE · ${formatTime(data.environment.fetchedAt)}`
                : data?.environment.connection === 'cached'
                  ? `${desktopLabel} · CACHED · ${formatTime(data.environment.fetchedAt)}`
                  : data?.environment.connection === 'offline'
                    ? `${desktopLabel} · OFFLINE · NO DATA`
                    : loading ? `${desktopLabel} · CONNECTING` : `${desktopLabel} · OFFLINE · NO DATA`}
          </span>}
        </div>
        {source === 'demo' && <div className="runtime-ribbon demo-banner" role="status" data-testid="status-demo-banner">
          <strong>DEMO DATA</strong><span>THIS APP IS SHOWING DEMO DATA ONLY · NOT CONNECTED TO A LIVE HERMES ENVIRONMENT</span>
        </div>}
        {data?.environment && (source === 'demo' ? <section className="runtime-ribbon environment-card" aria-label="Simulated environment health" data-testid="status-simulated-environment">
          <span>SIMULATED ENVIRONMENT</span>
          <span>DEPLOYMENT {data.environment.deployment.toUpperCase()}</span>
          <span>GATEWAY {data.environment.gateway.toUpperCase()} · MOCK</span>
          <span>DISPATCHER {data.environment.dispatcher.toUpperCase()} · MOCK</span>
          <span className={`environment-connection connection-${data.environment.connection}`} data-testid="status-environment-connection">CACHED · DEMO</span>
          <span className="runtime-health">HEALTH {data.health.state.toUpperCase()} · SIMULATED</span>
        </section> : <section className="runtime-ribbon environment-card desktop-environment" aria-label="Desktop bridge health" data-testid="status-desktop-environment">
          <span>{desktopLabel.toUpperCase()} BRIDGE</span>
          <span>GATEWAY {data.environment.gateway.toUpperCase()}</span>
          <span>HEALTH {data.health.state.toUpperCase()}</span>
          <span className={`environment-connection ${identityMismatch ? 'identity-mismatch' : `connection-${data.environment.connection}`}`} data-testid="status-environment-connection">
            {identityMismatch
              ? 'IDENTITY MISMATCH · NOT LIVE'
              : data.environment.connection === 'live' ? 'LIVE' : data.environment.connection === 'cached' ? 'CACHED' : 'OFFLINE'}
          </span>
          {data.environment.identityState === 'unverified' && <span className="identity-qualifier" data-testid="status-identity-unverified">Bridge identity as configured on this device</span>}
          <span className="runtime-health">{data.environment.fetchedAt ? `FETCHED ${formatDate(data.environment.fetchedAt)}` : 'NO BOARD FETCH'}</span>
        </section>)}
        {source !== 'demo' && data?.reconnectDelta && <section className="reconnect-delta" role="status" data-testid="reconnect-delta">
          <div className="reconnect-delta-copy">
            <strong>{data.reconnectDelta.completed > 0
              ? `${data.reconnectDelta.completed} task${data.reconnectDelta.completed === 1 ? '' : 's'} completed while you were offline.`
              : 'The board changed while you were offline.'}</strong>
            {(data.reconnectDelta.added > 0 || data.reconnectDelta.removed > 0 || data.reconnectDelta.statusChanged > 0) && <span>
              {[
                data.reconnectDelta.added > 0 && `${data.reconnectDelta.added} new`,
                data.reconnectDelta.removed > 0 && `${data.reconnectDelta.removed} removed`,
                data.reconnectDelta.statusChanged > 0 && `${data.reconnectDelta.statusChanged} other status change${data.reconnectDelta.statusChanged === 1 ? '' : 's'}`,
              ].filter(Boolean).join(' · ')}
            </span>}
          </div>
          <button type="button" className="reconnect-delta-dismiss" onClick={onDismissReconnectDelta} aria-label="Dismiss board changes">
            <X size={15} />
          </button>
        </section>}
        <main>{children}</main>
      </div>
      <nav className="mobile-tabs" aria-label="Mobile navigation">
        {mobileNavItems.map(({ href, label, icon: Icon }) => (
          <Link href={href} key={href} className={`mobile-tab ${location === href || (href === '/' && location.startsWith('/requests/')) ? 'active' : ''}`} data-testid={`mobile-nav-${label.toLowerCase()}`}>
            <Icon size={17} /><span>{label}</span>
            {label === 'Notifications' && unreadCount > 0 && <span className="notification-badge mobile-notification-badge" aria-label={`${unreadCount} unread notifications`} data-testid="mobile-notifications-unread-badge">{unreadCount > 99 ? '99+' : unreadCount}</span>}
          </Link>
        ))}
      </nav>
    </div>
  );
}

function PageHead({ eyebrow, title, description, children }: { eyebrow: string; title: string; description?: string; children?: ReactNode }) {
  return (
    <div className="page-head">
      <div><div className="eyebrow">{eyebrow}</div><h1 className="page-title">{title}</h1>{description && <p className="page-subtitle">{description}</p>}</div>
      {children}
    </div>
  );
}

function StatusBadge({ status, testId }: { status: HermesRequestStatus | string; testId?: string }) {
  return <span className={`status-badge status-${status}`} data-testid={testId ?? `status-${status}`}><i className="status-dot" />{status}</span>;
}

function AgentChip({ name }: { name: string }) {
  return <span className="agent-chip" data-testid={`agent-chip-${name}`}><i className="agent-dot" />{name}</span>;
}

function RequestCard({ request }: { request: HermesRequest }) {
  return (
    <Link href={`/requests/${request.id}`} className="request-row" data-testid={`request-card-${request.id}`}>
      <div>
        <div className="request-title">{request.title}</div>
        <div className="request-body">{request.body}</div>
        <div className="row-meta"><StatusBadge status={request.status} testId={`request-status-${request.id}`} /><AgentChip name={request.assignee} /><span className="metric">{request.tenant}</span></div>
      </div>
      <div className="row-trailing"><span className="row-date">{formatDate(request.createdAt)}</span><ChevronRight size={15} color="#64707b" /></div>
    </Link>
  );
}

function RequestsPage({ data, source, environmentName, identityMismatch, isLive, desktopAdapter, refresh, runAction, performDesktopAction }: {
  data: WorkspaceData;
  source: DataSource;
  environmentName: string;
  identityMismatch: boolean;
  isLive: boolean;
  desktopAdapter: DesktopWriteAdapter | null;
  refresh: () => Promise<boolean>;
  runAction: (action: () => Promise<unknown>, message: string) => Promise<void>;
  performDesktopAction: DesktopActionPerformer;
}) {
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState<HermesRequestStatus | 'all'>('all');
  const [agent, setAgent] = useState('all');
  const [dialog, setDialog] = useState(false);
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const canCreate = data.capabilities.requests.create;
  const filtered = useMemo(() => data.requests.filter((request) => {
    const term = search.toLowerCase().trim();
    return (status === 'all' || request.status === status)
      && (agent === 'all' || request.assignee === agent)
      && (!term || `${request.title} ${request.body} ${request.id} ${request.tenant}`.toLowerCase().includes(term));
  }), [data.requests, search, status, agent]);
  const create = async (event: FormEvent) => {
    event.preventDefault();
    if (!title.trim() || !body.trim() || !canCreate) return;
    await runAction(() => demoActions.createRequest({ title, body }), 'Request added to triage');
    setTitle(''); setBody(''); setDialog(false); refresh();
  };
  return (
    <div className="content">
      <PageHead
        eyebrow={source === 'demo' ? 'Work inventory · demo data' : 'Work inventory · desktop bridge'}
        title="Requests"
        description={source === 'demo'
          ? 'Every assignment, visible from intake through completion. All records below are local sample data.'
          : 'Read-only tasks from the connected Desktop bridge. Refreshes run automatically while Desktop mode is active.'}
      >
        {source === 'demo' ? (
          <button className="btn btn-primary" onClick={() => setDialog(true)} disabled={!canCreate} data-testid="button-create-request"><Plus size={15} /> New request</button>
        ) : desktopAdapter && canCreate && isLive ? (
          <DesktopNewRequestForm source="desktop" isLive={isLive} environmentName={environmentName} canCreate={canCreate} agents={data.agents} adapter={desktopAdapter} perform={performDesktopAction} />
        ) : (
          <button className="btn btn-primary" disabled data-testid="button-create-request"><Plus size={15} /> Read only</button>
        )}
      </PageHead>
      {source !== 'demo' && identityMismatch && <div className="phase-two-identity-note" role="status" data-testid="requests-identity-mismatch-note">
        Writes are disabled because the bridge reports a different identity than expected.
      </div>}
      <div className="toolbar">
        <div className="searchbox"><Search size={15} /><input className="input" type="search" placeholder="Search requests…" value={search} onChange={(event) => setSearch(event.target.value)} aria-label="Search requests" data-testid="input-search-requests" /></div>
        <div style={{ display: 'flex', gap: 5, overflowX: 'auto', maxWidth: '100%' }} aria-label="Filter by status">
          <button className={`filter-chip ${status === 'all' ? 'selected' : ''}`} onClick={() => setStatus('all')} data-testid="filter-status-all">All</button>
          {requestStatuses.map((item) => <button key={item} className={`filter-chip ${status === item ? 'selected' : ''}`} onClick={() => setStatus(item)} data-testid={`filter-status-${item}`}>{item}</button>)}
        </div>
        <select className="select" aria-label="Filter by agent" value={agent} onChange={(event) => setAgent(event.target.value)} style={{ width: 160 }} data-testid="select-agent-filter">
          <option value="all">All agents</option>
          {data.agents.map((item) => <option key={item.name} value={item.name}>{item.name}</option>)}
        </select>
        <span className="metric"><Filter size={12} style={{ verticalAlign: 'middle' }} /> {filtered.length} RECORDS</span>
      </div>
      {filtered.length ? <div className="request-list">{filtered.map((request) => <RequestCard key={request.id} request={request} />)}</div> : (
        <div className="empty-state"><Search size={19} /><strong>No matching requests</strong><p>Try another status, agent, or search term.</p></div>
      )}
      {dialog && source === 'demo' && <div className="dialog-backdrop" role="presentation" onMouseDown={(event) => event.target === event.currentTarget && setDialog(false)}>
        <form className="dialog" onSubmit={create} aria-labelledby="create-title">
          <div className="dialog-head"><div><div className="eyebrow">New intake · local demo</div><h2 className="dialog-title" id="create-title">Add a request</h2></div><button type="button" className="btn btn-quiet btn-sm" onClick={() => setDialog(false)} aria-label="Close dialog" data-testid="button-close-create"><X size={16} /></button></div>
          <div className="field"><label htmlFor="request-title">Title</label><input id="request-title" autoFocus required maxLength={120} className="input" value={title} onChange={(event) => setTitle(event.target.value)} placeholder="What needs to get done?" data-testid="input-request-title" /></div>
          <div className="field"><label htmlFor="request-body">Description</label><textarea id="request-body" required className="textarea" value={body} onChange={(event) => setBody(event.target.value)} placeholder="Add context, constraints, and a useful next step." data-testid="input-request-body" /></div>
          <div className="tiny muted">New requests enter <span className="mono">triage</span>. Demo data stays in this browser session.</div>
          <div className="dialog-actions"><button type="button" className="btn" onClick={() => setDialog(false)} data-testid="button-cancel-create">Cancel</button><button type="submit" className="btn btn-primary" disabled={!canCreate || !title.trim() || !body.trim()} data-testid="button-submit-request"><Plus size={14} /> Add to triage</button></div>
        </form>
      </div>}
    </div>
  );
}

function BoardPage({ requests, source }: { requests: HermesRequest[]; source: DataSource }) {
  const groupedRunning = useMemo(() => {
    const groups = new Map<string, HermesRequest[]>();
    requests.filter((request) => request.status === 'running').forEach((request) => {
      const key = request.assignee;
      groups.set(key, [...(groups.get(key) ?? []), request]);
    });
    return groups;
  }, [requests]);
  return (
    <div className="content">
      <PageHead eyebrow={source === 'demo' ? 'Flow state · demo data' : 'Flow state · desktop bridge'} title="Board" description="The whole queue, including quiet work and blocked work. Running assignments are grouped by agent." />
      <div className="toolbar"><span className="env-pill"><span className="env-dot" style={{ background: source === 'demo' ? '#d99a67' : '#72c29d', boxShadow: 'none' }} /> {source === 'demo' ? 'LOCAL SAMPLE BOARD' : 'BRIDGE BOARD · READ ONLY'}</span><span className="metric">{requests.length} REQUESTS ACROSS {requestStatuses.length} STATES</span></div>
      <div className="board" data-testid="board-kanban">
        {requestStatuses.map((status) => {
          const items = requests.filter((request) => request.status === status);
          return <section className="board-col" key={status} data-testid={`board-column-${status}`}>
            <div className="column-head"><div className="column-name"><i className={`status-dot status-${status}`} />{status}</div><span className="column-count">{items.length}</span></div>
            <div className="board-stack">
              {status === 'running' ? Array.from(groupedRunning.entries()).map(([name, group]) => (
                <div className="running-group" key={name}><div className="running-label">{name}</div>{group.map((request) => <BoardCard key={request.id} request={request} />)}</div>
              )) : items.map((request) => <BoardCard key={request.id} request={request} />)}
              {!items.length && <div className="tiny muted" style={{ padding: '11px 4px' }}>No requests here</div>}
            </div>
          </section>;
        })}
      </div>
    </div>
  );
}

function BoardCard({ request }: { request: HermesRequest }) {
  return <Link href={`/requests/${request.id}`} className="board-card" data-testid={`board-request-${request.id}`}>
    <h3>{request.title}</h3><p>{request.body}</p><AgentChip name={request.assignee} />
  </Link>;
}

function AgentsPage({ agents, requests, capabilities, source }: {
  agents: HermesAgent[];
  requests: HermesRequest[];
  capabilities: HermesCapabilities;
  source: DataSource;
}) {
  return (
    <div className="content">
      <PageHead
        eyebrow={source === 'demo' ? 'Local team · demo data' : 'Assignees · desktop bridge'}
        title="Agents"
        description={source === 'demo'
          ? 'A readable roster of the local agent team. Availability and activity are sample state, not a live signal.'
          : 'Profiles are derived from board assignees. Busy status means at least one assigned task is running.'}
      />
      <div className="toolbar"><span className="cache-pill" data-testid="status-agent-data">STATUS · {capabilities.agents.status ? source === 'demo' ? 'SUPPORTED IN DEMO' : 'DERIVED FROM BOARD' : 'UNAVAILABLE'}</span><span className="metric">{agents.length} TEAM PROFILES</span></div>
      <div className="agent-grid">
        {agents.map((agent) => {
          const assignment = agent.currentRequestId ? requests.find((request) => request.id === agent.currentRequestId) : null;
          const activity = requests.filter((request) => request.assignee === agent.name);
          const visibleRuns = agent.runCount ?? activity.reduce((total, request) => total + request.runs.length, 0);
          const completedTasks = agent.doneCount ?? activity.filter((request) => request.status === 'done').length;
          const failedRuns = agent.failedCount ?? activity.reduce((total, request) => total + request.runs.filter((run) => run.status === 'failed').length, 0);
          return <article className="agent-card" key={agent.name} data-testid={`agent-card-${agent.name}`}>
            <div className="agent-card-head"><div className="agent-icon"><Bot size={17} /></div><div><h3>{agent.name}</h3><div className="agent-role">{agent.role}</div></div></div>
            <p className="agent-desc">{agent.description}</p>
            <div className={`availability ${agent.availability === 'busy' ? 'busy' : ''}`} data-testid={`agent-availability-${agent.name}`}><span className="status-dot" />{agent.availability.toUpperCase()} · {source === 'demo' ? 'DEMO' : 'BOARD-DERIVED'}</div>
            <div style={{ marginTop: 15 }}>
              <div className="key-value"><span>Current assignment</span><span>{assignment ? <Link href={`/requests/${assignment.id}`} style={{ color: '#e8b66f', textDecoration: 'none' }} data-testid={`agent-assignment-${agent.name}`}>{assignment.title}</Link> : 'None'}</span></div>
              <div className="key-value"><span>Visible activity</span><span data-testid={`agent-activity-${agent.name}`}>{capabilities.agents.activity ? `${activity.length} request${activity.length === 1 ? '' : 's'}` : 'Unavailable'}</span></div>
              <div className="key-value"><span>Runs · done · failed</span><span data-testid={`agent-run-stats-${agent.name}`}>{capabilities.agents.activity ? `${visibleRuns} · ${completedTasks} · ${failedRuns}` : 'Unavailable'}</span></div>
              <div className="key-value"><span>Last active</span><span data-testid={`agent-last-active-${agent.name}`}>{capabilities.agents.activity && agent.lastActive ? formatDate(agent.lastActive) : capabilities.agents.activity ? 'Not recorded' : 'Unavailable'}</span></div>
              {activity.slice(0, 2).map((request) => <div className="key-value" key={request.id}><span>{request.id}</span><span><StatusBadge status={request.status} testId={`agent-activity-status-${request.id}`} /></span></div>)}
            </div>
          </article>;
        })}
      </div>
    </div>
  );
}

function NotificationsPage({ notifications, feed, source, unreadCount, onOpen }: {
  notifications: HermesNotification[];
  feed: NotificationFeedState;
  source: DataSource;
  unreadCount: number;
  onOpen: (eventId: number) => void;
}) {
  useEffect(() => {
    const newest = notifications[0];
    if (newest) onOpen(newest.eventId);
  }, [notifications, onOpen]);

  const feedLabel = feed.status === 'live'
    ? `LIVE · ${formatTime(feed.fetchedAt)}`
    : feed.status === 'cached'
      ? `CACHED · ${formatTime(feed.fetchedAt)}`
      : feed.status === 'offline'
        ? 'OFFLINE · NO FEED DATA'
        : 'DEMO · LOCAL DATA';

  return (
    <div className="content">
      <PageHead
        eyebrow={source === 'demo' ? 'In-app activity · demo data' : 'In-app activity · Desktop bridge'}
        title="Notifications"
        description="Updates for completed work, failures, blocked tasks, and required review."
      />
      <div className="toolbar">
        <span className={`connection-state state-${feed.status}`} data-testid="status-notifications-feed">{feedLabel}</span>
        <span className="env-pill"><Bell size={12} /> {unreadCount} UNREAD</span>
      </div>
      {feed.error && <div className="detail-suberror notification-feed-error" role="status" data-testid="notifications-feed-error">
        {feed.status === 'cached' ? `Showing the last successful feed. Refresh failed: ${feed.error}` : `Events feed unavailable: ${feed.error}`}
      </div>}
      {feed.status === 'offline' ? (
        <EmptyPanel icon={<AlertCircle size={20} />} title="Events feed unavailable" copy={feed.error ?? 'No successful events feed is available yet.'} />
      ) : notifications.length ? (
        <div className="notification-list" data-testid="notifications-list">
          {notifications.map((notification) => (
            <Link
              href={`/requests/${encodeURIComponent(notification.taskId)}`}
              className={`notification-row notification-${notification.class}`}
              key={notification.id}
              data-testid={`notification-${notification.id}`}
            >
              <span className="notification-class">{notification.class.replaceAll('-', ' ')}</span>
              <span className="notification-copy">
                <strong>{notification.taskTitle}</strong>
                <span>{notification.message}</span>
              </span>
              <time className="notification-time">{formatDate(notification.createdAt)}</time>
              <ArrowUpRight size={14} />
            </Link>
          ))}
        </div>
      ) : (
        <EmptyPanel icon={<Bell size={20} />} title="No in-app notifications" copy="No completed, failed, blocked, or review-required events are in this feed." />
      )}
      {source === 'demo' && <p className="tiny muted" data-testid="notifications-demo-label">Demo notifications are derived from local sample activity.</p>}
    </div>
  );
}

function RequestDetailPage({
  id, adapter, outputReader, source, environmentName, identityMismatch, isLive, agents, requests, capabilities, refreshKey, refresh,
  runAction, desktopAdapter, performDesktopAction,
}: {
  id?: string; adapter: HermesAdapter; outputReader: OutputContentReader & TaskOutputsReader; source: DataSource; environmentName: string; identityMismatch: boolean; isLive: boolean;
  agents: HermesAgent[]; requests: HermesRequest[];
  capabilities: HermesCapabilities; refreshKey: string; refresh: () => Promise<boolean>;
  runAction: (action: () => Promise<unknown>, message: string) => Promise<void>;
  desktopAdapter: DesktopWriteAdapter | null;
  performDesktopAction: DesktopActionPerformer;
}) {
  const [detail, setDetail] = useState<HermesTaskDetail | null>(null);
  const [request, setRequest] = useState<HermesRequest | null>(null);
  const [runs, setRuns] = useState<HermesRun[]>([]);
  const [comments, setComments] = useState<HermesComment[]>([]);
  const [events, setEvents] = useState<HermesTaskEvent[]>([]);
  const [taskOutputs, setTaskOutputs] = useState<HermesOutput[] | null>(null);
  const [taskOutputsError, setTaskOutputsError] = useState('');
  const [nextBefore, setNextBefore] = useState<string | null>(null);
  const [detailError, setDetailError] = useState('');
  const [runsError, setRunsError] = useState('');
  const [commentsError, setCommentsError] = useState('');
  const [eventsError, setEventsError] = useState('');
  const [loading, setLoading] = useState(true);
  const [eventsLoading, setEventsLoading] = useState(false);
  const [taskOutputsLoading, setTaskOutputsLoading] = useState(true);
  const [comment, setComment] = useState('');
  const [assignee, setAssignee] = useState('');
  useEffect(() => {
    let active = true;
    setLoading(true);
    setDetailError('');
    setRunsError('');
    setCommentsError('');
    setEventsError('');
    setTaskOutputsError('');
    setTaskOutputs(null);
    setTaskOutputsLoading(true);
    setEvents([]);
    setNextBefore(null);
    const load = async () => {
      try {
        const nextDetail = await adapter.getTaskDetail(id ?? '');
        if (!active) return;
        setDetail(nextDetail);
        setRequest(nextDetail?.request ?? null);
        setAssignee(nextDetail?.request.assignee ?? 'default');
        if (!nextDetail) {
          setTaskOutputsLoading(false);
          return;
        }
        const [runsResult, commentsResult, eventsResult, outputsResult] = await Promise.allSettled([
          adapter.listRuns(id ?? ''),
          adapter.listTaskComments(id ?? ''),
          adapter.listTaskEvents(id ?? '', { limit: 25 }),
          outputReader.listTaskOutputs(id ?? ''),
        ]);
        if (!active) return;
        if (runsResult.status === 'fulfilled') setRuns(runsResult.value);
        else setRunsError(errorMessage(runsResult.reason));
        if (commentsResult.status === 'fulfilled') setComments(commentsResult.value);
        else setCommentsError(errorMessage(commentsResult.reason));
        if (eventsResult.status === 'fulfilled') {
          setEvents(eventsResult.value.events);
          setNextBefore(eventsResult.value.nextBefore);
        } else setEventsError(errorMessage(eventsResult.reason));
        if (outputsResult.status === 'fulfilled') setTaskOutputs(outputsResult.value);
        else setTaskOutputsError(errorMessage(outputsResult.reason));
      } catch (reason) {
        const fallback = await adapter.getRequest(id ?? '').catch(() => null);
        if (active) {
          setDetail(null);
          setRequest(fallback);
          setAssignee(fallback?.assignee ?? 'default');
          setDetailError(errorMessage(reason));
        }
      } finally {
        if (active) setTaskOutputsLoading(false);
        if (active) setLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [adapter, id, outputReader, refreshKey]);
  const loadMoreEvents = async () => {
    if (!request || !nextBefore || eventsLoading) return;
    setEventsLoading(true);
    setEventsError('');
    try {
      const page = await adapter.listTaskEvents(request.id, { limit: 25, before: nextBefore });
      setEvents((current) => [...current, ...page.events]);
      setNextBefore(page.nextBefore);
    } catch (reason) {
      setEventsError(errorMessage(reason));
    } finally {
      setEventsLoading(false);
    }
  };
  if (loading) return <div className="content"><LoadingState source={source} /></div>;
  if (!request) return <div className="content">
    <EmptyPanel icon={<AlertCircle size={20} />} title={detailError ? 'Task detail unavailable' : 'Request not found'} copy={detailError || (source === 'demo' ? 'This record is not present in the local demo dataset.' : 'This task is not present in the current bridge board.')} />
    <Link href="/" className="btn" style={{ marginTop: 16 }}><ArrowLeft size={14} /> Back to requests</Link>
  </div>;
  const reviewReason = request.status === 'blocked'
    ? findReviewRequiredReason([
      detail?.blockReason,
      detail?.failureInfo,
      ...comments.map((item) => item.body),
      ...events.map((item) => item.message),
      request.body,
    ])
    : null;
  const submitComment = async (event: FormEvent) => {
    event.preventDefault();
    if (!comment.trim() || !capabilities.requests.comment) return;
    await runAction(() => demoActions.addComment(request.id, comment), 'Comment added');
    setComment('');
    refresh();
  };
  const reassign = async (event: FormEvent) => {
    event.preventDefault();
    if (!capabilities.requests.reassign) return;
    await runAction(() => demoActions.reassignRequest(request.id, assignee), 'Assignment updated');
  };
  const block = request.status === 'blocked'
    ? () => demoActions.unblockRequest(request.id)
    : () => demoActions.blockRequest(request.id);
  return (
    <div className="content">
      <Link href="/" className="btn btn-quiet btn-sm" style={{ marginBottom: 17 }} data-testid="link-back-requests"><ArrowLeft size={13} /> All requests</Link>
      <PageHead eyebrow={`Request ${request.id} · ${request.tenant}`} title={request.title} description={`Created ${formatDate(request.createdAt)} · ${source === 'demo' ? 'Local demo record' : 'Read-only Desktop bridge task'}`}>
        <StatusBadge status={request.status} />
      </PageHead>
      {detailError && <div className="detail-error" role="status" data-testid="task-detail-error">Full task detail could not be loaded: {detailError} Showing the available board record.</div>}
      <DesktopPhaseTwoControls
        source={source === 'demo' ? 'demo' : 'desktop'}
        isLive={isLive}
        environmentName={environmentName}
        identityMismatch={identityMismatch}
        stopEnabled={capabilities.execution.stop}
        capabilities={capabilities.requests}
        requestId={request.id}
        requestStatus={request.status}
        requestAssignee={request.assignee}
        reviewReason={reviewReason}
        agents={agents}
        adapter={desktopAdapter}
        perform={performDesktopAction}
      />
      <div className="grid-2">
        <div className="stack">
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Assignment brief</div><span className="tiny mono muted">DESCRIPTION</span></div>
            <div className="panel-content"><div className="detail-description" data-testid="text-request-description">{request.body}</div></div>
          </section>
          {detail?.taskFields.length ? <section className="panel">
            <div className="panel-heading"><div className="panel-title">Task fields</div><span className="tiny mono muted">BRIDGE RECORD</span></div>
            <div className="panel-content task-field-list">
              {detail.taskFields.map((field) => <div className="key-value" key={field.label} data-testid={`task-field-${field.label.toLowerCase().replaceAll(' ', '-')}`}><span>{field.label}</span><span>{field.value}</span></div>)}
            </div>
          </section> : null}
          {detail?.result && <section className="panel">
            <div className="panel-heading"><div className="panel-title">Result</div><CheckCircle2 size={15} color="#83b89a" /></div>
            <div className="panel-content"><div className="detail-description" data-testid="text-task-result">{detail.result}</div></div>
          </section>}
          {detail?.failureInfo && <section className="panel task-failure">
            <div className="panel-heading"><div className="panel-title">Failure information</div><AlertCircle size={15} color="#e88d83" /></div>
            <div className="panel-content"><div className="detail-description" data-testid="text-task-failure">{detail.failureInfo}</div></div>
          </section>}
          {(detail?.parents.length || detail?.children.length) ? <section className="panel">
            <div className="panel-heading"><div className="panel-title">Related tasks</div><span className="tiny mono muted">PARENT · CHILD</span></div>
            <div className="panel-content task-relations">
              {detail.parents.length > 0 && <div><div className="section-label">Parents</div>{detail.parents.map((relatedId) => {
                const related = requests.find((item) => item.id === relatedId);
                return <Link key={relatedId} href={`/requests/${encodeURIComponent(relatedId)}`} className="task-relation-link" data-testid={`task-parent-${relatedId}`}><span>{related?.title ?? relatedId}</span><ArrowUpRight size={13} /></Link>;
              })}</div>}
              {detail.children.length > 0 && <div><div className="section-label">Children</div>{detail.children.map((relatedId) => {
                const related = requests.find((item) => item.id === relatedId);
                return <Link key={relatedId} href={`/requests/${encodeURIComponent(relatedId)}`} className="task-relation-link" data-testid={`task-child-${relatedId}`}><span>{related?.title ?? relatedId}</span><ArrowUpRight size={13} /></Link>;
              })}</div>}
            </div>
          </section> : null}
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Comments <span className="metric">({detail?.commentCount ?? comments.length})</span></div><MessageSquare size={15} color="#78838e" /></div>
            <div className="panel-content">
              {commentsError && <div className="detail-suberror" role="status" data-testid="comments-load-error">{commentsError}</div>}
              {comments.length ? comments.map((item) => <div className="comment" key={item.id} data-testid={`comment-${item.id}`}>
                <div className="comment-avatar">{item.author.split(' ').map((part) => part[0]).join('').slice(0, 2).toUpperCase()}</div>
                <div><div className="comment-by">{item.author} <span className="muted mono" style={{ fontWeight: 400, marginLeft: 7 }}>{formatDate(item.createdAt)}</span></div><div className="comment-copy">{item.body}</div></div>
              </div>) : !commentsError && <div className="tiny muted" style={{ padding: '2px 0 14px' }}>{source === 'demo' && capabilities.requests.comment ? 'No comments yet. Add context for the next person.' : 'No comments have been recorded for this task.'}</div>}
              {source === 'demo' && <form onSubmit={submitComment} style={{ borderTop: '1px solid #2a3138', paddingTop: 13 }}>
                <label htmlFor="comment-input" className="section-label" style={{ display: 'block' }}>Add a note</label>
                <textarea id="comment-input" className="textarea" value={comment} onChange={(event) => setComment(event.target.value)} placeholder="Leave a useful update…" disabled={!capabilities.requests.comment} data-testid="input-comment" />
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginTop: 9 }}><span className="tiny muted">{capabilities.requests.comment ? 'Local demo comment' : 'Commenting unsupported by this read-only adapter'}</span><button className="btn btn-sm btn-primary" type="submit" disabled={!capabilities.requests.comment || !comment.trim()} data-testid="button-submit-comment"><MessageSquare size={12} /> Add comment</button></div>
              </form>}
            </div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Execution history</div><span className="tiny mono muted">{capabilities.execution.history ? `${detail?.runCount ?? runs.length} RUNS` : 'UNAVAILABLE'}</span></div>
            <div className="panel-content">
              {runsError && <div className="detail-suberror" role="status" data-testid="runs-load-error">{runsError}</div>}
              {!capabilities.execution.history ? <div className="tiny muted">Execution history is not supported by the active adapter.</div> : runs.length ? runs.map((run) => <RunRow key={run.id} run={run} />) : <div className="tiny muted">No execution runs recorded for this request.</div>}
              {!capabilities.execution.cancel && <div className="tiny muted" style={{ marginTop: 9 }}>Run cancellation is unsupported by this adapter.</div>}
            </div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Event timeline</div><span className="tiny mono muted">{capabilities.execution.events ? `${events.length} EVENTS` : 'UNAVAILABLE'}</span></div>
            <div className="panel-content">
              {eventsError && <div className="detail-suberror" role="status" data-testid="events-load-error">{eventsError}</div>}
              {!capabilities.execution.events ? <div className="tiny muted">Task events are not supported by the active adapter.</div> : events.length ? <div className="event-timeline">
                {events.map((item) => <article className="event-item" key={item.id} data-testid={`task-event-${item.id}`}>
                  <span className="event-marker"><Activity size={12} /></span>
                  <div className="event-main">
                    <div className="event-heading"><strong>{item.type.replaceAll('_', ' ')}</strong><span>{formatDate(item.createdAt)}</span></div>
                    <div className="event-message">{item.message}</div>
                    <div className="event-actor">{item.actor}</div>
                  </div>
                </article>)}
              </div> : !eventsError && <div className="tiny muted">No task events recorded.</div>}
              {capabilities.execution.events && nextBefore && <button className="btn btn-sm" type="button" onClick={() => void loadMoreEvents()} disabled={eventsLoading} data-testid="button-load-more-events">{eventsLoading ? 'Loading…' : 'Load older events'}</button>}
            </div>
          </section>
          <RequestOutputsSection
            outputs={taskOutputs}
            loading={taskOutputsLoading}
            error={taskOutputsError}
            requests={requests}
            canPreview={capabilities.outputs.preview}
            reader={outputReader}
          />
        </div>
        <aside className="stack">
          {source === 'demo' && <section className="panel">
            <div className="panel-heading"><div className="panel-title">Controls</div><ShieldAlert size={14} color="#d8ad71" /></div>
            <div className="panel-content">
              <form onSubmit={reassign}>
                <label className="section-label" htmlFor="reassign-agent">ASSIGNEE</label>
                <div style={{ display: 'flex', gap: 7 }}>
                  <select id="reassign-agent" className="select" value={assignee} onChange={(event) => setAssignee(event.target.value)} disabled={!capabilities.requests.reassign} data-testid="select-reassign-agent">
                    {agents.map((agent) => <option key={agent.name} value={agent.name}>{agent.name} · {agent.role}</option>)}
                  </select>
                  <button className="btn btn-sm" type="submit" disabled={!capabilities.requests.reassign || assignee === request.assignee} data-testid="button-reassign">Assign</button>
                </div>
              </form>
              <div style={{ height: 1, background: '#2b333b', margin: '16px 0' }} />
              <div className="section-label">WORKFLOW</div>
              <div style={{ display: 'grid', gap: 8 }}>
                {request.status === 'blocked' ? (
                  <button className="btn" onClick={() => void runAction(block, 'Request unblocked')} disabled={!capabilities.requests.unblock} data-testid="button-unblock"><CheckCircle2 size={14} /> Unblock request</button>
                ) : (
                  <button className="btn" onClick={() => void runAction(block, 'Request blocked')} disabled={!capabilities.requests.block || request.status === 'done' || request.status === 'archived'} data-testid="button-block"><ShieldAlert size={14} /> Block request</button>
                )}
                <button className="btn btn-primary" onClick={() => void runAction(() => demoActions.completeRequest(request.id), 'Request marked complete')} disabled={!capabilities.requests.complete || request.status === 'done' || request.status === 'archived'} data-testid="button-complete"><Check size={14} /> Mark complete</button>
              </div>
              {(!capabilities.requests.block || !capabilities.requests.complete) && <div className="tiny muted" style={{ marginTop: 10 }}>Unsupported controls are disabled by adapter capabilities.</div>}
            </div>
          </section>}
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Attachments</div><span className="metric">{request.attachments.length}</span></div>
            <div className="panel-content">
              {request.attachments.length ? request.attachments.map((item) => <div className="run-row" key={item.id} data-testid={`attachment-${item.id}`}><div style={{ display: 'flex', alignItems: 'center', gap: 9 }}><FileText size={14} color="#92aaa2" /><div><div className="run-title">{item.name}</div><div className="run-time">{item.kind.toUpperCase()} {item.sizeLabel ? `· ${item.sizeLabel}` : ''}</div></div></div><Archive size={13} color="#687580" /></div>) : <div className="tiny muted">{source === 'demo' ? 'No attachments on this request.' : 'Attachments are not exposed by the current bridge endpoint.'}</div>}
            </div>
          </section>
        </aside>
      </div>
    </div>
  );
}

function RunRow({ run }: { run: HermesRun }) {
  return <div className="run-row" data-testid={`run-${run.id}`}>
    <div className="run-main"><div className="run-heading"><Clock3 size={14} color={run.status === 'running' ? '#e7b36b' : '#81928e'} /><div><div className="run-title">{run.status === 'running' ? 'Execution in progress' : `Execution ${run.status}`}</div><div className="run-time">STARTED {formatDate(run.startedAt)}{run.finishedAt ? ` · FINISHED ${formatDate(run.finishedAt)}` : ' · NO FINISH TIME'}{run.profile ? ` · ${run.profile}` : ''}</div></div></div>
      {run.summary && <div className="run-summary" data-testid={`run-summary-${run.id}`}>{run.summary}</div>}
      {run.error && <div className="run-error" data-testid={`run-error-${run.id}`}>{run.error}</div>}
    </div>
    <span className={`status-badge status-${run.status === 'running' ? 'running' : run.status === 'succeeded' ? 'done' : 'blocked'}`}>{run.status}</span>
  </div>;
}

function PushNotificationsSection({
  capabilityEnabled,
  adapter,
}: {
  capabilityEnabled: boolean;
  adapter: DesktopAdapter | null;
}) {
  const [state, setState] = useState<PushUiState>(capabilityEnabled ? 'working' : 'capability-off');
  const [error, setError] = useState('');
  const registrationRef = useRef<ServiceWorkerRegistration | null>(null);
  const subscriptionRef = useRef<PushSubscription | null>(null);

  useEffect(() => {
    let active = true;
    setError('');
    if (!capabilityEnabled) {
      setState('capability-off');
      return () => { active = false; };
    }

    const environment = classifyPushEnvironment(buildPushEnvironmentInput(window, navigator));
    if (environment !== 'ready') {
      setState(environment);
      return () => { active = false; };
    }

    setState('working');
    void (async () => {
      try {
        const registration = await navigator.serviceWorker.ready;
        const subscription = await registration.pushManager.getSubscription();
        if (!active) return;
        registrationRef.current = registration;
        subscriptionRef.current = subscription;
        if (Notification.permission === 'denied') setState('permission-denied');
        else setState(subscription ? 'subscribed' : 'not-subscribed');
      } catch (reason) {
        if (active) {
          setError(errorMessage(reason));
          setState('error');
        }
      }
    })();

    return () => { active = false; };
  }, [adapter, capabilityEnabled]);

  const enable = async () => {
    setState('working');
    setError('');
    if (!adapter) {
      setError('The Desktop adapter is unavailable.');
      setState('error');
      return;
    }
    let createdSubscription: PushSubscription | null = null;
    const result = await runPushSubscribe({
      requestPermission: async () => Notification.permission === 'granted'
        ? 'granted'
        : Notification.requestPermission(),
      getPublicKey: () => adapter.getPushPublicKey(),
      subscribePushManager: async (keyBytes) => {
        const registration = registrationRef.current;
        if (!registration) throw new Error('The service worker is not ready on this device.');
        const applicationServerKey = new ArrayBuffer(keyBytes.byteLength);
        new Uint8Array(applicationServerKey).set(keyBytes);
        const subscription = await registration.pushManager.subscribe({
          userVisibleOnly: true,
          applicationServerKey,
        });
        createdSubscription = subscription;
        const subscriptionJson = subscription.toJSON();
        const p256dh = subscriptionJson.keys?.p256dh;
        const auth = subscriptionJson.keys?.auth;
        if (!subscription.endpoint || !p256dh || !auth) return null;
        return { endpoint: subscription.endpoint, keys: { p256dh, auth } };
      },
      sendSubscription: (subscription) => adapter.subscribePush(subscription),
    });
    if (result.outcome === 'subscribed') {
      subscriptionRef.current = createdSubscription;
      setState('subscribed');
    } else if (result.outcome === 'permission-not-granted') {
      setState(result.permission === 'denied' ? 'permission-denied' : 'not-subscribed');
    } else if (result.outcome === 'no-key') {
      setError('The bridge did not return a push key. Push is not available yet.');
      setState('error');
    } else {
      setError(result.message);
      setState('error');
    }
  };

  const disable = async () => {
    setState('working');
    setError('');
    const subscription = subscriptionRef.current;
    if (!subscription) {
      setState('not-subscribed');
      return;
    }
    const result = await runPushUnsubscribe({
      endpoint: subscription.endpoint,
      removeFromBridge: (endpoint) => {
        if (!adapter) throw new Error('The Desktop adapter is unavailable.');
        return adapter.unsubscribePush(endpoint);
      },
      localUnsubscribe: () => subscription.unsubscribe(),
    });
    if (result.outcome === 'error') {
      setError(result.message);
      setState('error');
      return;
    }
    subscriptionRef.current = null;
    setState('not-subscribed');
  };

  return <section className="panel settings-push-section" data-testid="settings-push-section">
    <div className="panel-heading"><div className="panel-title">Push notifications</div><span className="tiny mono muted">THIS DEVICE</span></div>
    <div className="panel-content">
      <p className="settings-copy">Get board activity as push notifications on this device.</p>
      {state === 'capability-off' && <div className="empty-state settings-push-disabled" data-testid="push-capability-off">
        <Bell size={18} />
        <strong>Push notifications are implemented but not yet enabled.</strong>
      </div>}
      {state === 'ios-browser-tab' && <p className="settings-guidance" data-testid="push-ios-guidance">On iPhone and iPad, push notifications only work when Mission Control is installed. Tap Share, then Add to Home Screen, and open Mission Control from the Home Screen to enable them.</p>}
      {state === 'unsupported' && <p className="settings-guidance" data-testid="push-unsupported">This browser does not support push notifications.</p>}
      {state === 'permission-denied' && <p className="settings-guidance" data-testid="push-permission-denied">Notifications are blocked for this site in your browser settings. Allow notifications there, then return here to finish subscribing.</p>}
      {state === 'not-subscribed' && <div className="push-controls">
        <span className="tiny muted" data-testid="push-not-subscribed">Not enabled on this device.</span>
        <button className="btn btn-primary" type="button" onClick={() => void enable()} data-testid="button-enable-push">Enable</button>
      </div>}
      {state === 'subscribed' && <div className="push-controls">
        <span className="status-badge status-done" data-testid="push-subscribed">Enabled on this device</span>
        <button className="btn" type="button" onClick={() => void disable()} data-testid="button-disable-push">Disable</button>
      </div>}
      {state === 'working' && <p className="tiny muted" role="status" data-testid="push-working">Checking this device…</p>}
      {state === 'error' && <div className="settings-error" role="alert" data-testid="push-error">{error}</div>}
    </div>
  </section>;
}

export function SettingsPage({
  source, onSourceChange, environments, activeEnvironmentId, onSaveEnvironment, onRemoveEnvironment,
  desktopLabel, environment, health, capabilities, desktopAdapter, refresh,
}: {
  source: DataSource;
  onSourceChange: (source: DataSource) => void;
  environments: EnvironmentEntry[];
  activeEnvironmentId: string | null;
  onSaveEnvironment: (input: { name: string; bridgeUrl: string; token: string }, id?: string) => void;
  onRemoveEnvironment: (id: string) => void;
  desktopLabel: string;
  environment: HermesEnvironment;
  health: HermesHealth;
  capabilities: HermesCapabilities;
  desktopAdapter: DesktopAdapter | null;
  refresh: () => void;
}) {
  const [formOpen, setFormOpen] = useState(environments.length === 0);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [name, setName] = useState('');
  const [bridgeUrl, setBridgeUrl] = useState('');
  const [token, setToken] = useState('');
  const [error, setError] = useState('');
  const [feedback, setFeedback] = useState('');
  const activeEnvironment = environments.find((entry) => entry.id === activeEnvironmentId) ?? null;
  const identityMismatch = source !== 'demo' && environment.identityState === 'mismatch';
  const state = identityMismatch ? 'identity-mismatch' : source === 'demo' ? 'demo' : environment.connection;

  const openAddForm = () => {
    setEditingId(null);
    setName('');
    setBridgeUrl('');
    setToken('');
    setError('');
    setFeedback('');
    setFormOpen(true);
  };
  const openEditForm = (entry: EnvironmentEntry) => {
    setEditingId(entry.id);
    setName(entry.name);
    setBridgeUrl(entry.bridgeUrl);
    setToken(entry.token);
    setError('');
    setFeedback('');
    setFormOpen(true);
  };
  const closeForm = () => {
    setFormOpen(false);
    setEditingId(null);
    setError('');
  };
  const save = (event: FormEvent) => {
    event.preventDefault();
    setError('');
    setFeedback('');
    try {
      const cleanName = name.trim();
      if (!cleanName) throw new Error('Enter a name for this environment.');
      const normalizedBridgeUrl = normalizeBaseUrl(bridgeUrl);
      const existing = editingId ? environments.find((entry) => entry.id === editingId) : undefined;
      let savedBridgeUrl = normalizedBridgeUrl;
      if (existing) {
        try {
          if (normalizeBaseUrl(existing.bridgeUrl) === normalizedBridgeUrl) savedBridgeUrl = existing.bridgeUrl;
        } catch {
          // Keep the newly validated URL if the saved endpoint is malformed.
        }
      }
      onSaveEnvironment({
        name: cleanName,
        bridgeUrl: savedBridgeUrl,
        token,
      }, editingId ?? undefined);
      setFormOpen(false);
      setEditingId(null);
      setFeedback(editingId ? `${cleanName} saved on this device.` : `${cleanName} added. Choose Use when you want to connect.`);
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Unable to save environment settings.');
    }
  };

  const remove = (entry: EnvironmentEntry) => {
    if (!window.confirm(`Remove ${entry.name} from this device? Its cached board and notification cursor will also be deleted.`)) return;
    onRemoveEnvironment(entry.id);
    if (editingId === entry.id) closeForm();
    if (environments.length === 1) {
      setEditingId(null);
      setName('');
      setBridgeUrl('');
      setToken('');
      setError('');
      setFormOpen(true);
    }
    setFeedback(`${entry.name} removed from this device.`);
  };

  const environmentIdentityState = (entry: Pick<EnvironmentEntry, 'id' | 'identity'>) => source === entry.id
    ? environment.identityState ?? 'unverified'
    : entry.identity ? 'recorded' as const : 'unverified' as const;
  const identityLabel = (entry: Pick<EnvironmentEntry, 'id' | 'identity'>) => {
    if (source !== entry.id) return entry.identity ? 'Identity recorded' : 'As configured on this device';
    const identityState = environment.identityState ?? 'unverified';
    if (identityState === 'mismatch') return 'Identity mismatch';
    if (identityState === 'verified') return 'Verified';
    return 'As configured on this device';
  };
  const connectionLabel = (entry: EnvironmentEntry) => {
    if (source === entry.id) {
      const fetchedAt = environment.fetchedAt ?? readDesktopBoardCacheFetchedAt(entry.id);
      if (environment.identityState === 'mismatch') {
        return fetchedAt ? `IDENTITY MISMATCH · NOT LIVE · LAST FETCH ${formatDate(fetchedAt)}` : 'IDENTITY MISMATCH · NOT LIVE';
      }
      if (environment.connection === 'live') return `LIVE${fetchedAt ? ` · ${formatDate(fetchedAt)}` : ''}`;
      if (environment.connection === 'cached' || fetchedAt) return `CACHED${fetchedAt ? ` · ${formatDate(fetchedAt)}` : ''}`;
      return 'NOT CHECKED YET';
    }
    const fetchedAt = readDesktopBoardCacheFetchedAt(entry.id);
    return fetchedAt ? `CACHED · ${formatDate(fetchedAt)}` : 'NOT CHECKED YET';
  };

  return (
    <div className="content">
      <PageHead eyebrow="Device configuration" title="Settings" description="Choose Demo or manage bridge environments saved only on this device." />
      <div className="settings-grid">
        <section className="panel">
          <div className="panel-heading"><div className="panel-title">Data source</div><span className="tiny mono muted">LOCAL SETTING</span></div>
          <div className="panel-content">
            <div className="source-switcher source-switcher-large" role="group" aria-label="Choose data source">
              <button type="button" className={source === 'demo' ? 'selected' : ''} onClick={() => onSourceChange('demo')} aria-pressed={source === 'demo'} data-testid="settings-source-demo">Demo</button>
              <button type="button" className={source !== 'demo' ? 'selected' : ''} onClick={() => onSourceChange('desktop')} aria-pressed={source !== 'demo'} disabled={!activeEnvironment} data-testid="settings-source-desktop">{desktopLabel}</button>
            </div>
            <p className="settings-copy">{source === 'demo'
              ? 'The local sample dataset is active. No live Hermes environment is connected.'
              : 'The selected bridge supplies board data. Available controls depend on this environment’s verified capabilities.'}</p>
            <div className={`connection-summary state-${state}`} data-testid="settings-connection-state">
              <span className="status-dot" />
              <strong>{identityMismatch ? 'IDENTITY MISMATCH · NOT LIVE' : source !== 'demo' ? state.toUpperCase() : 'DEMO MODE'}</strong>
              {source !== 'demo' && !identityMismatch && environment.fetchedAt && <span>Board fetched {formatDate(environment.fetchedAt)} UTC</span>}
              {source !== 'demo' && identityMismatch && <span>Writes are disabled until the saved identity is resolved.</span>}
              {source !== 'demo' && !identityMismatch && !environment.fetchedAt && <span>No successful board fetch yet</span>}
            </div>
            {source !== 'demo' && <div className={`settings-identity identity-${environment.identityState ?? 'unverified'}`} data-testid="settings-identity-state">
              <span>Bridge identity</span>
              <strong>{identityLabel(activeEnvironment ?? { id: source })}</strong>
            </div>}
            {source !== 'demo' && <p className="tiny muted settings-health" data-testid="settings-health-detail">{health.detail} {environment.detail}</p>}
            {source !== 'demo' && <button className="btn" type="button" onClick={refresh} data-testid="button-refresh-bridge"><RefreshCw size={13} /> Refresh bridge now</button>}
          </div>
        </section>

        <section className="panel" data-testid="environment-registry">
          <div className="panel-heading">
            <div className="panel-title">Bridge environments</div>
            <button className="btn btn-sm btn-primary" type="button" onClick={openAddForm} data-testid="button-add-environment">Add environment</button>
          </div>
          <div className="panel-content environment-list">
            {environments.length === 0
              ? <div className="empty-state environment-empty"><strong>No bridge environments yet</strong><p>Mission Control stays in Demo until you add a bridge and choose Use.</p></div>
              : environments.map((entry) => {
                const isActive = entry.id === activeEnvironmentId;
                const isSelected = source === entry.id;
                const identityState = environmentIdentityState(entry);
                return <article className={`environment-row${isActive ? ' environment-row-active' : ''}`} key={entry.id} data-testid={`environment-row-${entry.id}`}>
                  <div className="environment-row-main">
                    <div className="environment-row-title">
                      <strong>{entry.name}</strong>
                      {isActive && <span className="status-badge status-ready">ACTIVE</span>}
                    </div>
                    <div className={`environment-row-connection${identityState === 'mismatch' ? ' identity-mismatch' : ''}`} data-testid={`environment-connection-${entry.id}`}>{connectionLabel(entry)}</div>
                    <div className={`environment-row-identity identity-${identityState}`} data-testid={`environment-identity-${entry.id}`}>Identity · {identityLabel(entry)}</div>
                  </div>
                  <div className="environment-row-actions">
                    <button type="button" className="btn btn-sm" onClick={() => onSourceChange(entry.id)} disabled={isSelected} data-testid={`button-use-environment-${entry.id}`}>{isSelected ? 'Using' : 'Use'}</button>
                    <button type="button" className="btn btn-sm" onClick={() => openEditForm(entry)} data-testid={`button-edit-environment-${entry.id}`}>Edit</button>
                    <button type="button" className="btn btn-sm btn-danger" onClick={() => remove(entry)} data-testid={`button-remove-environment-${entry.id}`}>Remove</button>
                  </div>
                </article>;
              })}
            {formOpen && <form className="environment-form" onSubmit={save} data-testid="environment-form">
              <div className="environment-form-heading">
                <strong>{editingId ? 'Edit environment' : 'Add environment'}</strong>
                {editingId && <span className="tiny muted">{environments.find((entry) => entry.id === editingId)?.name}</span>}
              </div>
              <div className="field">
                <label htmlFor="environment-name">Name</label>
                <input id="environment-name" className="input" required maxLength={80} value={name} onChange={(event) => setName(event.target.value)} placeholder="e.g. Surface workstation" data-testid="input-environment-name" />
              </div>
              <div className="field">
                <label htmlFor="desktop-bridge-url">Bridge URL</label>
                <input id="desktop-bridge-url" className="input" type="url" required value={bridgeUrl} onChange={(event) => setBridgeUrl(event.target.value)} autoComplete="url" placeholder="Enter your bridge URL" data-testid="input-bridge-url" />
              </div>
              <div className="field">
                <label htmlFor="desktop-bridge-token">Bridge token</label>
                <input id="desktop-bridge-token" className="input" type="password" value={token} onChange={(event) => setToken(event.target.value)} autoComplete="off" placeholder="Enter the bridge token" data-testid="input-bridge-token" />
              </div>
              <p className="settings-copy">The URL and token are stored only in this device’s local storage. The token is sent in the <span className="mono">X-Bridge-Token</span> header, never in the URL.</p>
              <p className="settings-warning">Browser access requires the bridge to allow this app’s origin. If this app is opened over HTTPS, use an HTTPS bridge or secure tunnel.</p>
              {editingId && <p className="settings-warning" data-testid="environment-edit-consequence">Changing the URL or token clears this environment’s saved identity, verified capabilities, board cache, and notification cursor. The environment returns to read-only posture until it is verified again.</p>}
              {error && <div className="settings-error" role="alert" data-testid="settings-save-error">{error}</div>}
              <div className="dialog-actions">
                <button type="button" className="btn" onClick={closeForm}>Cancel</button>
                <button type="submit" className="btn btn-primary" data-testid="button-save-environment">{editingId ? 'Save changes' : 'Add environment'}</button>
              </div>
            </form>}
            {feedback && <div className="settings-success" role="status" data-testid="environment-feedback">{feedback}</div>}
          </div>
        </section>
      </div>
      {source !== 'demo' && <PushNotificationsSection
        capabilityEnabled={capabilities.push.subscribe}
        adapter={desktopAdapter}
      />}
      <div className="settings-secondary">
        <span>OTHER VIEW</span>
        <Link href="/office" className="btn btn-sm" data-testid="settings-office-link">Open Pixel Office placeholder <ArrowUpRight size={12} /></Link>
      </div>
    </div>
  );
}

function OfficePage({ source }: { source: DataSource }) {
  return <div className="content">
    <PageHead eyebrow={source === 'demo' ? 'Future workspace · demo' : 'Future workspace · desktop bridge'} title="Office" description="A deliberate placeholder, not a simulated live agent floor." />
    <section className="office-card" data-testid="office-phase-placeholder">
      <span className="phase">Phase 06 · Not implemented</span>
      <h2 className="office-title">The office is still a floor plan.</h2>
      <p className="office-copy">{source === 'demo' ? 'This view will eventually make agent activity spatial and glanceable. For now, the real source of truth in this demo is the Requests board and the explicit local agent roster.' : 'This view needs event-stream and presence capabilities. The current bridge integration exposes read-only board tasks only.'}</p>
      <div className="placeholder-grid">
        <div className="placeholder-block"><span>Next up</span><strong>Presence model</strong></div>
        <div className="placeholder-block"><span>Needs</span><strong>Event stream capability</strong></div>
        <div className="placeholder-block"><span>Today</span><strong>{source === 'demo' ? 'No live connection' : 'Board data only'}</strong></div>
      </div>
    </section>
  </div>;
}

function EmptyPanel({ icon, title, copy }: { icon: ReactNode; title: string; copy: string }) {
  return <div className="empty-state">{icon}<strong>{title}</strong><p>{copy}</p></div>;
}

function LoadingState({ source = 'demo' }: { source?: DataSource }) {
  return <div className="content" aria-label="Loading adapter data"><div className="eyebrow">{source === 'demo' ? 'LOCAL ADAPTER' : 'DESKTOP BRIDGE'}</div><div style={{ height: 20 }} /><div className="loading-skeleton" /><div style={{ height: 9 }} /><div className="loading-skeleton" /><div style={{ height: 9 }} /><div className="loading-skeleton" /></div>;
}

function ErrorState({ message, onRetry }: { message: string; onRetry: () => void }) {
  return <div className="content"><EmptyPanel icon={<AlertCircle size={20} />} title="Adapter data unavailable" copy={message} /><button className="btn" onClick={onRetry} style={{ marginTop: 14 }} data-testid="button-retry"><Activity size={13} /> Retry</button></div>;
}

function NotFoundPage() {
  return <div className="content"><EmptyPanel icon={<AlertCircle size={20} />} title="Page not found" copy="This Mission Control route does not exist." /><Link href="/" className="btn" style={{ marginTop: 15 }}>Back to requests</Link></div>;
}

function formatDate(value: string) {
  const date = new Date(value);
  if (!value) return 'Time unavailable';
  if (Number.isNaN(date.getTime())) return value;
  return new Intl.DateTimeFormat('en', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZone: 'UTC' }).format(date);
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : 'The bridge request failed.';
}

function findReviewRequiredReason(values: Array<string | null | undefined>): string | null {
  for (const value of values) {
    if (!value) continue;
    const match = value.match(/review-required:\s*([^\r\n]*)/i);
    if (match) return match[1]?.trim() || 'Review is required before this task resumes.';
  }
  return null;
}

function formatTime(value?: string | null) {
  return value ? formatDate(value) : 'NO FETCH';
}

export default App;
