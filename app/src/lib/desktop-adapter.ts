import type {
  HermesAdapter,
  HermesAgent,
  HermesCapabilities,
  HermesEnvironment,
  HermesHealth,
  HermesOutput,
  HermesRequest,
  HermesRequestStatus,
  HermesRun,
} from './hermes-types';

const DESKTOP_CONFIG_KEY = 'hermes.desktop.connection.v1';
const DESKTOP_CACHE_KEY = 'hermes.desktop.board.v1';
const requestStatuses: HermesRequestStatus[] = [
  'triage', 'todo', 'ready', 'running', 'blocked', 'review', 'done', 'archived',
];

export type DesktopConnectionConfig = {
  bridgeUrl: string;
  token: string;
};

type CachedBoard = {
  fetchedAt: string;
  requests: HermesRequest[];
};

type BridgeProfile = {
  name?: string;
  displayName?: string;
  role?: string;
  description?: string;
};

type BridgeTask = Record<string, unknown>;

function localStorageOrNull(): Storage | null {
  try {
    return window.localStorage;
  } catch {
    return null;
  }
}

export function loadDesktopConnectionConfig(): DesktopConnectionConfig {
  const storage = localStorageOrNull();
  if (!storage) return { bridgeUrl: '', token: '' };
  try {
    const stored = JSON.parse(storage.getItem(DESKTOP_CONFIG_KEY) ?? 'null') as Partial<DesktopConnectionConfig> | null;
    return {
      bridgeUrl: typeof stored?.bridgeUrl === 'string' ? stored.bridgeUrl : '',
      token: typeof stored?.token === 'string' ? stored.token : '',
    };
  } catch {
    return { bridgeUrl: '', token: '' };
  }
}

export function saveDesktopConnectionConfig(config: DesktopConnectionConfig): void {
  const storage = localStorageOrNull();
  if (!storage) throw new Error('Device storage is unavailable. Connection settings were not saved.');
  storage.setItem(DESKTOP_CONFIG_KEY, JSON.stringify(config));
}

export function clearDesktopBoardCache(): void {
  const storage = localStorageOrNull();
  if (!storage) return;
  for (let index = storage.length - 1; index >= 0; index -= 1) {
    const key = storage.key(index);
    if (key?.startsWith(DESKTOP_CACHE_KEY)) storage.removeItem(key);
  }
}

function normalizeBaseUrl(value: string): string {
  const url = new URL(value.trim());
  if (!['http:', 'https:'].includes(url.protocol)) {
    throw new Error('Bridge URL must use http or https.');
  }
  const isLoopbackHost = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname.toLowerCase());
  if (url.protocol === 'http:' && !isLoopbackHost) {
    throw new Error('Bridge URL must use HTTPS unless the host is localhost, 127.0.0.1, or ::1.');
  }
  if (url.username || url.password) {
    throw new Error('Do not put credentials in the Bridge URL.');
  }
  if (url.searchParams.has('token')) {
    throw new Error('Do not put the bridge token in the URL. Use the token field.');
  }
  url.hash = '';
  url.search = '';
  return url.toString().replace(/\/+$/, '');
}

function cacheKeyFor(baseUrl: string): string {
  return `${DESKTOP_CACHE_KEY}:${encodeURIComponent(baseUrl)}`;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function nonEmptyString(value: unknown): string | undefined {
  return typeof value === 'string' && value.trim() ? value.trim() : undefined;
}

function timestampString(value: unknown): string | undefined {
  const text = nonEmptyString(value);
  if (text) return text;
  if (typeof value !== 'number' || !Number.isFinite(value)) return undefined;
  const milliseconds = value < 10_000_000_000 ? value * 1000 : value;
  const date = new Date(milliseconds);
  return Number.isNaN(date.getTime()) ? undefined : date.toISOString();
}

function displayValue(value: unknown): string | undefined {
  if (typeof value === 'string' || typeof value === 'number') return String(value);
  if (!isRecord(value)) return undefined;
  return nonEmptyString(value.name)
    ?? nonEmptyString(value.displayName)
    ?? nonEmptyString(value.profileName)
    ?? nonEmptyString(value.id)
    ?? displayValue(value.profile);
}

function collectTasks(payload: unknown): BridgeTask[] {
  if (Array.isArray(payload)) {
    if (!payload.every(isRecord)) throw new Error('Bridge board contains an invalid task entry.');
    return payload as BridgeTask[];
  }
  if (!isRecord(payload)) throw new Error('Bridge board response is not an object or task list.');

  for (const key of ['tasks', 'items']) {
    if (Array.isArray(payload[key])) return collectTasks(payload[key]);
  }
  for (const key of ['data', 'board', 'result']) {
    if (payload[key] !== undefined) {
      try {
        return collectTasks(payload[key]);
      } catch {
        // Try the next documented envelope key before reporting an unsupported shape.
      }
    }
  }
  if (Array.isArray(payload.columns)) {
    return payload.columns.flatMap((column) => {
      if (!isRecord(column)) throw new Error('Bridge board contains an invalid column.');
      const status = nonEmptyString(column.status) ?? nonEmptyString(column.name);
      const items = Array.isArray(column.tasks) ? column.tasks : Array.isArray(column.items) ? column.items : [];
      if (!items.every(isRecord)) throw new Error('Bridge board contains an invalid task entry.');
      return (items as BridgeTask[]).map((task) => ({ ...task, status: task.status ?? status }));
    });
  }
  if (isRecord(payload.columns)) {
    return Object.entries(payload.columns).flatMap(([status, items]) => {
      if (!Array.isArray(items) || !items.every(isRecord)) throw new Error('Bridge board contains an invalid status column.');
      return (items as BridgeTask[]).map((task) => ({ ...task, status: task.status ?? status }));
    });
  }
  throw new Error('Bridge /api/board response did not contain a task list.');
}

function profileFor(task: BridgeTask): BridgeProfile {
  const direct = isRecord(task.profile) ? task.profile : {};
  const assignee = isRecord(task.assignee) ? task.assignee : {};
  const nestedProfile = isRecord(assignee.profile) ? assignee.profile : {};
  const merged = { ...direct, ...assignee, ...nestedProfile };
  return {
    name: nonEmptyString(merged.name) ?? nonEmptyString(merged.displayName),
    displayName: nonEmptyString(merged.displayName),
    role: nonEmptyString(merged.role) ?? nonEmptyString(merged.title),
    description: nonEmptyString(merged.description),
  };
}

function mapBridgeTask(task: BridgeTask): HermesRequest {
  const assigneeValue = task.assignee ?? task.profile ?? task.assignedTo ?? task.agent;
  const profile = profileFor(task);
  const assignee = displayValue(assigneeValue)
    ?? nonEmptyString(profile.name)
    ?? nonEmptyString(profile.displayName)
    ?? 'unassigned';
  const status = nonEmptyString(task.status)?.toLowerCase() as HermesRequestStatus | undefined;
  if (!status || !requestStatuses.includes(status)) {
    throw new Error(`Bridge task "${displayValue(task.id) ?? 'unknown'}" has an unsupported status.`);
  }
  const id = displayValue(task.id);
  const title = nonEmptyString(task.title);
  if (!id || !title) throw new Error('Bridge task is missing its id or title.');
  const tenantValue = task.tenant;
  const tenant = displayValue(tenantValue) ?? 'default';
  const timestamps = isRecord(task.timestamps) ? task.timestamps : {};
  const createdAt = timestampString(task.createdAt)
    ?? timestampString(task.created_at)
    ?? timestampString(task.timestamp)
    ?? timestampString(timestamps.createdAt)
    ?? timestampString(timestamps.created_at)
    ?? timestampString(timestamps.created)
    ?? timestampString(task.updatedAt)
    ?? timestampString(task.updated_at)
    ?? timestampString(timestamps.updatedAt)
    ?? timestampString(timestamps.updated_at)
    ?? '';
  const body = nonEmptyString(task.body)
    ?? nonEmptyString(task.description)
    ?? nonEmptyString(task.details)
    ?? '';
  return {
    id,
    title,
    body,
    status,
    assignee,
    tenant,
    comments: [],
    runs: [],
    attachments: [],
    createdAt,
  };
}

function readCachedBoard(baseUrl: string): CachedBoard | null {
  const storage = localStorageOrNull();
  if (!storage) return null;
  try {
    const value = JSON.parse(storage.getItem(cacheKeyFor(baseUrl)) ?? 'null') as Partial<CachedBoard> | null;
    if (
      !value
      || typeof value.fetchedAt !== 'string'
      || !Array.isArray(value.requests)
      || !value.requests.every((request) => isRecord(request)
        && typeof request.id === 'string'
        && typeof request.title === 'string'
        && requestStatuses.includes(request.status as HermesRequestStatus))
    ) return null;
    return value as CachedBoard;
  } catch {
    return null;
  }
}

const capabilities: HermesCapabilities = {
  requests: { read: true, create: false, comment: false, reassign: false, block: false, complete: false },
  agents: { list: true, status: true, activity: true },
  execution: { history: false, cancel: false, events: false },
  outputs: { list: false, preview: false, approve: false },
};

export class DesktopAdapter implements HermesAdapter {
  private readonly config: DesktopConnectionConfig;
  private readonly baseUrl: string;
  private readonly configurationError: string | null;
  private requests: HermesRequest[] = [];
  private agentProfiles = new Map<string, BridgeProfile>();
  private connection: HermesEnvironment['connection'] = 'offline';
  private fetchedAt: string | null = null;
  private boardError = 'No bridge board data has been loaded.';
  private health: HermesHealth = {
    state: 'offline',
    checkedAt: new Date().toISOString(),
    detail: 'Bridge has not been checked.',
    simulated: false,
  };

  constructor(config: DesktopConnectionConfig) {
    this.config = config;
    try {
      this.baseUrl = normalizeBaseUrl(config.bridgeUrl);
      this.configurationError = null;
    } catch (error) {
      this.baseUrl = '';
      this.configurationError = errorMessage(error);
      this.boardError = this.configurationError;
    }
  }

  async connect(): Promise<void> {
    // The connection is established by the first board read; no write or dispatch endpoint is called.
  }

  async disconnect(): Promise<void> {
    this.requests = [];
    this.connection = 'offline';
    this.fetchedAt = null;
  }

  async getEnvironment(): Promise<HermesEnvironment> {
    return {
      deployment: 'desktop',
      gateway: this.health.state === 'healthy' ? 'running' : this.health.state === 'offline' ? 'stopped' : 'unknown',
      dispatcher: 'unknown',
      connection: this.connection,
      isLive: this.connection === 'live',
      fetchedAt: this.fetchedAt,
      detail: this.connection === 'live'
        ? 'The board was fetched successfully from the Desktop bridge.'
        : this.connection === 'cached'
          ? `Showing the last successful board fetch. Refresh failed: ${this.boardError}`
          : `No cached board is available. Refresh failed: ${this.boardError}`,
    };
  }

  async getCapabilities(): Promise<HermesCapabilities> {
    return structuredClone(capabilities);
  }

  async getHealth(): Promise<HermesHealth> {
    const checkedAt = new Date().toISOString();
    try {
      const payload = await this.fetchJson('/api/health', false);
      const statusText = isRecord(payload) ? nonEmptyString(payload.status) : undefined;
      const status = statusText?.toLowerCase();
      const responseOk = isRecord(payload)
        ? payload.ok !== false && !['error', 'failed', 'offline', 'stopped', 'unhealthy'].includes(status ?? '')
        : true;
      const state = responseOk ? 'healthy' : 'degraded';
      this.health = {
        state,
        checkedAt,
        detail: responseOk
          ? `Bridge health endpoint responded${statusText ? ` (${statusText})` : ''}.`
          : `Bridge health endpoint reported ${statusText ?? 'unhealthy'}.`,
        simulated: false,
      };
    } catch (error) {
      this.health = {
        state: this.connection === 'live' ? 'degraded' : 'offline',
        checkedAt,
        detail: `Health check failed: ${errorMessage(error)}`,
        simulated: false,
      };
    }
    return structuredClone(this.health);
  }

  async listRequests(): Promise<HermesRequest[]> {
    try {
      const payload = await this.fetchJson('/api/board', true);
      this.agentProfiles.clear();
      this.requests = collectTasks(payload).map((task) => {
        const request = mapBridgeTask(task);
        this.agentProfiles.set(request.assignee, profileFor(task));
        return request;
      });
      this.connection = 'live';
      this.fetchedAt = new Date().toISOString();
      this.boardError = '';
      try {
        localStorageOrNull()?.setItem(cacheKeyFor(this.baseUrl), JSON.stringify({
          fetchedAt: this.fetchedAt,
          requests: this.requests,
        } satisfies CachedBoard));
      } catch {
        // A successful live response remains usable even if local caching is unavailable.
      }
      return structuredClone(this.requests);
    } catch (error) {
      this.boardError = errorMessage(error);
      const cached = readCachedBoard(this.baseUrl);
      if (cached) {
        this.requests = cached.requests;
        this.fetchedAt = cached.fetchedAt;
        this.connection = 'cached';
      } else {
        this.requests = [];
        this.fetchedAt = null;
        this.connection = 'offline';
      }
      return structuredClone(this.requests);
    }
  }

  async getRequest(id: string): Promise<HermesRequest | null> {
    if (!this.fetchedAt && this.connection === 'offline') await this.listRequests();
    return structuredClone(this.requests.find((request) => request.id === id) ?? null);
  }

  async listAgents(): Promise<HermesAgent[]> {
    const byName = new Map<string, HermesAgent>();
    for (const request of this.requests) {
      const rawProfile = request as HermesRequest & { role?: string; description?: string };
      const profile = this.agentProfiles.get(request.assignee);
      const current = byName.get(request.assignee);
      const isRunning = request.status === 'running';
      if (!current) {
        byName.set(request.assignee, {
          name: request.assignee,
          role: profile?.role ?? rawProfile.role ?? 'Bridge assignee',
          description: profile?.description ?? rawProfile.description ?? 'Profile and availability are inferred from current board tasks.',
          availability: isRunning ? 'busy' : 'available',
          currentRequestId: isRunning ? request.id : null,
        });
      } else if (isRunning && !current.currentRequestId) {
        current.availability = 'busy';
        current.currentRequestId = request.id;
      }
    }
    return [...byName.values()];
  }

  async listRuns(_requestId: string): Promise<HermesRun[]> {
    return [];
  }

  async listOutputs(): Promise<HermesOutput[]> {
    return [];
  }

  private async fetchJson(path: string, authenticated: boolean): Promise<unknown> {
    if (this.configurationError) throw new Error(this.configurationError);
    const headers = new Headers({ Accept: 'application/json' });
    if (authenticated && this.config.token.trim()) {
      headers.set('X-Bridge-Token', this.config.token.trim());
    }
    const controller = new AbortController();
    const timeout = window.setTimeout(() => controller.abort(), 8000);
    try {
      const response = await fetch(new URL(path.replace(/^\//, ''), `${this.baseUrl}/`), {
        method: 'GET',
        headers,
        cache: 'no-store',
        credentials: 'omit',
        redirect: 'error',
        signal: controller.signal,
      });
      if (!response.ok) throw new Error(`Bridge returned HTTP ${response.status}.`);
      return await response.json() as unknown;
    } finally {
      window.clearTimeout(timeout);
    }
  }

  getConnectionDetail(): string {
    if (this.connection === 'cached') return `Refresh failed: ${this.boardError}`;
    if (this.connection === 'offline') return `No board data available: ${this.boardError}`;
    return 'Board data was fetched from the Desktop bridge.';
  }
}

function errorMessage(error: unknown): string {
  if (error instanceof DOMException && error.name === 'AbortError') return 'request timed out.';
  if (error instanceof TypeError) return 'bridge is unreachable or browser access was blocked.';
  return error instanceof Error ? error.message : 'unknown bridge error.';
}
