import type {
  HermesAdapter,
  HermesAgent,
  HermesBoardEvent,
  HermesCapabilities,
  HermesComment,
  HermesEnvironment,
  HermesEnvironmentIdentity,
  HermesEnvironmentIdentityState,
  HermesHealth,
  HermesOutput,
  HermesOutputContent,
  HermesRequest,
  HermesRequestStatus,
  HermesRun,
  HermesTaskDetail,
  HermesTaskEvent,
  HermesTaskEventOptions,
  HermesTaskEventPage,
} from './hermes-types';
import type { EnvironmentEntry } from './environments';
import { classifyEnvironmentIdentity } from './environment-identity';
import {
  classifyBridgeProtocol,
  reportedBridgeProtocol,
} from './bridge-protocol';

const DESKTOP_CONFIG_KEY = 'hermes.desktop.connection.v1';
const DESKTOP_CACHE_KEY = 'hermes.desktop.board.v1';
const requestStatuses: HermesRequestStatus[] = [
  'triage',
  'todo',
  'ready',
  'running',
  'blocked',
  'review',
  'done',
  'archived',
];

export type DesktopConnectionConfig = {
  bridgeUrl: string;
  token: string;
};

export type BridgeIdentity = HermesEnvironmentIdentity;

export type DesktopAdapterOptions = {
  verifiedCapabilities?: { flags: HermesCapabilities; verifiedAt: string };
  recordedIdentity?: BridgeIdentity;
  environmentName?: string;
  onIdentityRecorded?: (identity: BridgeIdentity) => void;
};

export type DesktopCreateTaskInput = {
  title: string;
  assignee: string;
  tenant?: string;
  idempotencyKey: string;
};

export type DesktopStopEvidence = {
  terminationMethod: string;
  finalStatus: string;
};

export interface DesktopWriteAdapter {
  createTask(input: DesktopCreateTaskInput): Promise<string>;
  comment(taskId: string, text: string, author: string): Promise<void>;
  block(taskId: string, reason: string): Promise<void>;
  unblock(taskId: string): Promise<void>;
  stop(taskId: string): Promise<DesktopStopEvidence>;
  assign(taskId: string, assignee: string): Promise<void>;
  archive(taskId: string): Promise<void>;
}

type CachedBoard = {
  fetchedAt: string;
  requests: HermesRequest[];
};

export type BoardReconnectDelta = {
  completed: number;
  added: number;
  removed: number;
  statusChanged: number;
};

export function compareBoardSnapshots(
  previous: readonly HermesRequest[],
  current: readonly HermesRequest[],
): BoardReconnectDelta | null {
  const previousById = new Map(
    previous.map((request) => [request.id, request]),
  );
  const currentById = new Map(current.map((request) => [request.id, request]));
  let completed = 0;
  let statusChanged = 0;

  for (const [id, previousRequest] of previousById) {
    const currentRequest = currentById.get(id);
    if (!currentRequest || previousRequest.status === currentRequest.status)
      continue;
    if (currentRequest.status === 'done') completed += 1;
    else statusChanged += 1;
  }

  const delta = {
    completed,
    added: [...currentById.keys()].filter((id) => !previousById.has(id)).length,
    removed: [...previousById.keys()].filter((id) => !currentById.has(id))
      .length,
    statusChanged,
  };
  return Object.values(delta).some((count) => count > 0) ? delta : null;
}

type BridgeProfile = {
  name?: string;
  displayName?: string;
  role?: string;
  description?: string;
};

type BridgeTask = Record<string, unknown>;

export class BridgeHttpError extends Error {
  readonly status: number;

  constructor(status: number, detail?: string) {
    super(
      detail
        ? `The connection returned an error. Details: ${detail}`
        : 'The connection returned an error.',
    );
    this.name = 'BridgeHttpError';
    this.status = status;
  }
}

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
    const stored = JSON.parse(
      storage.getItem(DESKTOP_CONFIG_KEY) ?? 'null',
    ) as Partial<DesktopConnectionConfig> | null;
    return {
      bridgeUrl: typeof stored?.bridgeUrl === 'string' ? stored.bridgeUrl : '',
      token: typeof stored?.token === 'string' ? stored.token : '',
    };
  } catch {
    return { bridgeUrl: '', token: '' };
  }
}

export function saveDesktopConnectionConfig(
  config: DesktopConnectionConfig,
): void {
  const storage = localStorageOrNull();
  if (!storage)
    throw new Error('This device can’t save the connection settings.');
  storage.setItem(DESKTOP_CONFIG_KEY, JSON.stringify(config));
}

export function clearDesktopBoardCache(environmentId?: string): void {
  const storage = localStorageOrNull();
  if (!storage) return;
  if (environmentId !== undefined) {
    storage.removeItem(`${DESKTOP_CACHE_KEY}:${environmentId}`);
    return;
  }
  for (let index = storage.length - 1; index >= 0; index -= 1) {
    const key = storage.key(index);
    if (key?.startsWith(DESKTOP_CACHE_KEY)) storage.removeItem(key);
  }
}

export function readDesktopBoardCacheFetchedAt(
  environmentId: string,
): string | null {
  return (
    readCachedBoard('', `${DESKTOP_CACHE_KEY}:${environmentId}`)?.fetchedAt ??
    null
  );
}

export function normalizeBaseUrl(value: string): string {
  let url: URL;
  try {
    url = new URL(value.trim());
  } catch {
    throw new Error('Enter a valid connection address.');
  }
  if (!['http:', 'https:'].includes(url.protocol)) {
    throw new Error(
      'Enter a web address that starts with http:// or https://.',
    );
  }
  const isLoopbackHost = ['localhost', '127.0.0.1', '[::1]'].includes(
    url.hostname.toLowerCase(),
  );
  if (url.protocol === 'http:' && !isLoopbackHost) {
    throw new Error(
      'Use a secure address unless you’re connecting on this device.',
    );
  }
  if (url.username || url.password) {
    throw new Error(
      'Remove usernames and passwords from the connection address.',
    );
  }
  if (url.searchParams.has('token')) {
    throw new Error(
      'Enter the connection token in its field, not in the address.',
    );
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
  if (typeof value === 'string' || typeof value === 'number')
    return String(value);
  if (!isRecord(value)) return undefined;
  return (
    nonEmptyString(value.name) ??
    nonEmptyString(value.displayName) ??
    nonEmptyString(value.profileName) ??
    nonEmptyString(value.id) ??
    displayValue(value.profile)
  );
}

function readableValue(value: unknown): string | null {
  if (typeof value === 'string') return nonEmptyString(value) ?? null;
  if (typeof value === 'number' || typeof value === 'boolean')
    return String(value);
  if (value === null || value === undefined) return null;
  try {
    return JSON.stringify(value) ?? null;
  } catch {
    return null;
  }
}

function firstValue(record: Record<string, unknown>, keys: string[]): unknown {
  return keys
    .map((key) => record[key])
    .find((value) => value !== undefined && value !== null);
}

function countValue(value: unknown): number {
  if (Array.isArray(value)) return value.length;
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
    ? Math.floor(value)
    : 0;
}

function mapAgentState(value: unknown): HermesAgent['agentState'] {
  switch (nonEmptyString(value)?.toLowerCase()) {
    case 'working':
      return 'working';
    case 'blocked':
      return 'blocked';
    case 'idle':
      return 'idle';
    default:
      return undefined;
  }
}

function mapRecentAgentTask(value: unknown): HermesAgent['recentTask'] {
  if (value === null) return null;
  if (!isRecord(value)) return undefined;
  const id = nonEmptyString(value.id);
  if (!id) return undefined;
  const rawStatus = nonEmptyString(value.status)?.toLowerCase();
  const status =
    rawStatus && requestStatuses.includes(rawStatus as HermesRequestStatus)
      ? (rawStatus as HermesRequestStatus)
      : null;
  return { id, status };
}

function readIdList(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap((item) => {
    const id = displayValue(item);
    return id ? [id] : [];
  });
}

function responseArray(
  payload: unknown,
  key: string,
  label: string,
): Record<string, unknown>[] {
  if (!isRecord(payload) || payload.ok === false) {
    throw new Error(`The connection returned unreadable ${label}.`);
  }
  const values = payload[key];
  if (!Array.isArray(values) || !values.every(isRecord)) {
    throw new Error(`The connection returned an incomplete ${label} list.`);
  }
  return values;
}

function assertWriteSuccess(payload: unknown, action: string): void {
  if (isRecord(payload) && payload.ok === false) {
    throw new Error(
      nonEmptyString(payload.error) ??
        `The connection couldn’t complete ${action}.`,
    );
  }
}

function mapStopEvidence(payload: unknown): DesktopStopEvidence {
  if (!isRecord(payload))
    throw new Error('The connection didn’t confirm the stop result.');
  const evidence = isRecord(payload.evidence) ? payload.evidence : payload;
  const termination = isRecord(evidence.termination)
    ? evidence.termination
    : {};
  const task = isRecord(payload.task) ? payload.task : {};
  const terminationMethod =
    nonEmptyString(
      firstValue(evidence, [
        'termination_method',
        'terminationMethod',
        'worker_termination_method',
      ]),
    ) ?? nonEmptyString(firstValue(termination, ['method', 'name']));
  const finalStatus =
    nonEmptyString(firstValue(evidence, ['final_status', 'finalStatus'])) ??
    nonEmptyString(task.status) ??
    nonEmptyString(payload.final_status) ??
    nonEmptyString(payload.status);
  if (!terminationMethod || !finalStatus) {
    throw new Error(
      'The connection didn’t provide enough detail to confirm that work stopped.',
    );
  }
  return { terminationMethod, finalStatus };
}

function mapBridgeRun(
  run: Record<string, unknown>,
  requestId: string,
  index: number,
): HermesRun {
  const rawStatus = nonEmptyString(
    firstValue(run, ['status', 'outcome', 'state']),
  )?.toLowerCase();
  const status: HermesRun['status'] =
    rawStatus === 'queued' || rawStatus === 'pending'
      ? 'queued'
      : rawStatus === 'running' ||
          rawStatus === 'in_progress' ||
          rawStatus === 'active'
        ? 'running'
        : rawStatus === 'succeeded' ||
            rawStatus === 'success' ||
            rawStatus === 'done' ||
            rawStatus === 'completed'
          ? 'succeeded'
          : rawStatus === 'failed' || rawStatus === 'error'
            ? 'failed'
            : rawStatus === 'cancelled' || rawStatus === 'canceled'
              ? 'cancelled'
              : 'unknown';
  const startedAt =
    timestampString(
      firstValue(run, ['started_at', 'startedAt', 'created_at', 'createdAt']),
    ) ?? '';
  return {
    id:
      displayValue(firstValue(run, ['id', 'run_id'])) ??
      `${requestId}-run-${index + 1}`,
    requestId:
      displayValue(firstValue(run, ['request_id', 'task_id', 'requestId'])) ??
      requestId,
    status,
    profile: displayValue(run.profile),
    startedAt,
    finishedAt:
      timestampString(
        firstValue(run, [
          'ended_at',
          'finished_at',
          'finishedAt',
          'completed_at',
          'completedAt',
        ]),
      ) ?? null,
    summary: readableValue(run.summary),
    error: readableValue(run.error),
  };
}

function mapBridgeComment(
  comment: Record<string, unknown>,
  requestId: string,
  index: number,
): HermesComment {
  return {
    id: displayValue(comment.id) ?? `${requestId}-comment-${index + 1}`,
    author:
      displayValue(
        firstValue(comment, ['author', 'created_by', 'profile', 'user']),
      ) ?? 'Unknown',
    body:
      nonEmptyString(firstValue(comment, ['body', 'content', 'text'])) ?? '',
    createdAt:
      timestampString(
        firstValue(comment, ['created_at', 'createdAt', 'timestamp']),
      ) ?? '',
  };
}

function mapBridgeEvent(
  event: Record<string, unknown>,
  requestId: string,
  index: number,
): HermesTaskEvent {
  const payload = isRecord(event.payload) ? event.payload : {};
  const details =
    firstValue(event, [
      'message',
      'summary',
      'description',
      'body',
      'details',
    ]) ??
    firstValue(payload, [
      'message',
      'summary',
      'description',
      'text',
      'detail',
    ]) ??
    event.payload;
  return {
    id: displayValue(event.id) ?? `${requestId}-event-${index + 1}`,
    taskId:
      displayValue(firstValue(event, ['task_id', 'request_id', 'taskId'])) ??
      requestId,
    type:
      nonEmptyString(
        firstValue(event, ['event_type', 'kind', 'type', 'action']),
      ) ?? 'update',
    actor:
      displayValue(firstValue(event, ['actor', 'author', 'profile', 'user'])) ??
      displayValue(
        firstValue(payload, ['actor', 'author', 'profile', 'agent']),
      ) ??
      'System',
    message: readableValue(details) ?? 'Task activity recorded.',
    createdAt:
      timestampString(
        firstValue(event, ['created_at', 'createdAt', 'timestamp']),
      ) ?? '',
  };
}

function serializeEventPayload(value: unknown): string {
  if (typeof value === 'string') return value;
  if (typeof value !== 'object' || value === null) return '';
  try {
    return JSON.stringify(value) ?? '';
  } catch {
    return '';
  }
}

function mapBridgeTaskDetail(payload: unknown): HermesTaskDetail {
  if (!isRecord(payload) || payload.ok === false || !isRecord(payload.task)) {
    throw new Error('The connection returned unreadable task details.');
  }
  const task = payload.task;
  const request = mapBridgeTask(task);
  const result = readableValue(
    firstValue(task, ['result', 'result_text', 'output', 'output_text']),
  );
  const failureInfo = readableValue(
    firstValue(task, [
      'last_failure_error',
      'failure_info',
      'failure_reason',
      'error_message',
      'error',
    ]),
  );
  const blockReason = readableValue(
    firstValue(task, ['block_reason', 'blocked_reason', 'block_kind']),
  );
  const taskFieldLabels: Array<[string, string]> = [
    ['priority', 'Priority'],
    ['created_by', 'Created by'],
    ['workspace_kind', 'Workspace type'],
    ['branch_name', 'Branch'],
    ['current_step_key', 'Current step'],
    ['block_kind', 'Block type'],
    ['consecutive_failures', 'Consecutive failures'],
  ];
  const taskFields = taskFieldLabels.flatMap(([key, label]) => {
    const value = readableValue(task[key]);
    return value ? [{ label, value }] : [];
  });
  return {
    request,
    parents: readIdList(payload.parents),
    children: readIdList(payload.children),
    result,
    failureInfo,
    blockReason,
    taskFields,
    commentCount: countValue(payload.comment_count),
    runCount: countValue(payload.run_count),
  };
}

function collectTasks(payload: unknown): BridgeTask[] {
  if (Array.isArray(payload)) {
    if (!payload.every(isRecord))
      throw new Error('The work board contains a task the app couldn’t read.');
    return payload as BridgeTask[];
  }
  if (!isRecord(payload))
    throw new Error('The connection didn’t return a readable work board.');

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
      if (!isRecord(column))
        throw new Error(
          'The work board contains a section the app couldn’t read.',
        );
      const status =
        nonEmptyString(column.status) ?? nonEmptyString(column.name);
      const items = Array.isArray(column.tasks)
        ? column.tasks
        : Array.isArray(column.items)
          ? column.items
          : [];
      if (!items.every(isRecord))
        throw new Error(
          'The work board contains a task the app couldn’t read.',
        );
      return (items as BridgeTask[]).map((task) => ({
        ...task,
        status: task.status ?? status,
      }));
    });
  }
  if (isRecord(payload.columns)) {
    return Object.entries(payload.columns).flatMap(([status, items]) => {
      if (!Array.isArray(items) || !items.every(isRecord))
        throw new Error(
          'The work board contains a status the app couldn’t read.',
        );
      return (items as BridgeTask[]).map((task) => ({
        ...task,
        status: task.status ?? status,
      }));
    });
  }
  throw new Error('The connection didn’t return a task list.');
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
  const assigneeValue =
    task.assignee ?? task.profile ?? task.assignedTo ?? task.agent;
  const profile = profileFor(task);
  const assignee =
    displayValue(assigneeValue) ??
    nonEmptyString(profile.name) ??
    nonEmptyString(profile.displayName) ??
    'unassigned';
  const status = nonEmptyString(task.status)?.toLowerCase() as
    HermesRequestStatus | undefined;
  if (!status || !requestStatuses.includes(status)) {
    throw new Error(
      'This task has a status Mission Control doesn’t recognize.',
    );
  }
  const id = displayValue(task.id);
  const title = nonEmptyString(task.title);
  if (!id || !title) throw new Error('A task is missing its name or ID.');
  const tenantValue = task.tenant;
  const tenant = displayValue(tenantValue) ?? 'default';
  const timestamps = isRecord(task.timestamps) ? task.timestamps : {};
  const createdAt =
    timestampString(task.createdAt) ??
    timestampString(task.created_at) ??
    timestampString(task.timestamp) ??
    timestampString(timestamps.createdAt) ??
    timestampString(timestamps.created_at) ??
    timestampString(timestamps.created) ??
    timestampString(task.updatedAt) ??
    timestampString(task.updated_at) ??
    timestampString(timestamps.updatedAt) ??
    timestampString(timestamps.updated_at) ??
    '';
  const body =
    nonEmptyString(task.body) ??
    nonEmptyString(task.description) ??
    nonEmptyString(task.details) ??
    '';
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

function readCachedBoard(
  baseUrl: string,
  cacheKey = cacheKeyFor(baseUrl),
): CachedBoard | null {
  const storage = localStorageOrNull();
  if (!storage) return null;
  try {
    const value = JSON.parse(
      storage.getItem(cacheKey) ?? 'null',
    ) as Partial<CachedBoard> | null;
    if (
      !value ||
      typeof value.fetchedAt !== 'string' ||
      !Array.isArray(value.requests) ||
      !value.requests.every(
        (request) =>
          isRecord(request) &&
          typeof request.id === 'string' &&
          typeof request.title === 'string' &&
          requestStatuses.includes(request.status as HermesRequestStatus),
      )
    )
      return null;
    return value as CachedBoard;
  } catch {
    return null;
  }
}

const capabilities: HermesCapabilities = {
  requests: {
    read: true,
    create: true,
    comment: true,
    reassign: true,
    block: true,
    unblock: true,
    complete: false,
    archive: true,
  },
  agents: { list: true, status: true, activity: true },
  execution: { history: true, cancel: false, stop: true, events: true },
  outputs: { list: true, preview: true, approve: false },
  push: { subscribe: true },
};

function capabilitiesForEnvironment(
  verifiedFlags: HermesCapabilities | undefined,
  usesEnvironmentPosture: boolean,
  identityState: HermesEnvironmentIdentityState,
): HermesCapabilities {
  const effective = structuredClone(capabilities);
  if (usesEnvironmentPosture) {
    if (verifiedFlags) {
      effective.requests = {
        read: capabilities.requests.read && verifiedFlags.requests.read,
        create: capabilities.requests.create && verifiedFlags.requests.create,
        comment:
          capabilities.requests.comment && verifiedFlags.requests.comment,
        reassign:
          capabilities.requests.reassign && verifiedFlags.requests.reassign,
        block: capabilities.requests.block && verifiedFlags.requests.block,
        unblock:
          capabilities.requests.unblock && verifiedFlags.requests.unblock,
        complete:
          capabilities.requests.complete && verifiedFlags.requests.complete,
        archive:
          capabilities.requests.archive && verifiedFlags.requests.archive,
      };
      effective.agents = {
        list: capabilities.agents.list && verifiedFlags.agents.list,
        status: capabilities.agents.status && verifiedFlags.agents.status,
        activity: capabilities.agents.activity && verifiedFlags.agents.activity,
      };
      effective.execution = {
        history:
          capabilities.execution.history && verifiedFlags.execution.history,
        cancel: capabilities.execution.cancel && verifiedFlags.execution.cancel,
        stop: capabilities.execution.stop && verifiedFlags.execution.stop,
        events: capabilities.execution.events && verifiedFlags.execution.events,
      };
      effective.outputs = {
        list: capabilities.outputs.list && verifiedFlags.outputs.list,
        preview: capabilities.outputs.preview && verifiedFlags.outputs.preview,
        approve: capabilities.outputs.approve && verifiedFlags.outputs.approve,
      };
    } else {
      effective.requests = {
        read: capabilities.requests.read,
        create: false,
        comment: false,
        reassign: false,
        block: false,
        unblock: false,
        complete: false,
        archive: false,
      };
      effective.agents = { ...capabilities.agents };
      effective.execution = {
        history: capabilities.execution.history,
        cancel: false,
        stop: false,
        events: capabilities.execution.events,
      };
      effective.outputs = { list: false, preview: false, approve: false };
    }
  }

  effective.push = usesEnvironmentPosture
    ? {
        subscribe: Boolean(
          verifiedFlags?.push.subscribe && capabilities.push.subscribe,
        ),
      }
    : { ...capabilities.push };
  if (identityState === 'mismatch') {
    effective.requests = {
      ...effective.requests,
      create: false,
      comment: false,
      reassign: false,
      block: false,
      unblock: false,
      archive: false,
    };
    effective.execution = { ...effective.execution, stop: false };
    effective.outputs = { ...effective.outputs, list: false, preview: false };
    effective.push = { subscribe: false };
  }
  return effective;
}

function bridgeIdentityFromHealth(payload: unknown): BridgeIdentity | null {
  if (!isRecord(payload) || !isRecord(payload.environment)) return null;
  const environment = payload.environment;
  if (
    typeof environment.id !== 'string' ||
    typeof environment.name !== 'string'
  )
    return null;
  return {
    id: environment.id,
    name: environment.name,
    ...(typeof environment.role === 'string' ? { role: environment.role } : {}),
  };
}

export class DesktopAdapter implements HermesAdapter, DesktopWriteAdapter {
  private readonly config: DesktopConnectionConfig;
  private readonly baseUrl: string;
  private readonly configurationError: string | null;
  private readonly boardCacheKey: string;
  private readonly environmentName: string;
  private readonly verifiedCapabilities?: HermesCapabilities;
  private readonly usesEnvironmentPosture: boolean;
  private recordedIdentity?: BridgeIdentity;
  private readonly onIdentityRecorded?: (identity: BridgeIdentity) => void;
  private bridgeIdentity: BridgeIdentity | null = null;
  private identityState: HermesEnvironmentIdentityState = 'unverified';
  private requests: HermesRequest[] = [];
  private agentProfiles = new Map<string, BridgeProfile>();
  private connection: HermesEnvironment['connection'] = 'offline';
  private fetchedAt: string | null = null;
  private boardError = 'No bridge board data has been loaded.';
  private cachedFallbackSnapshot: HermesRequest[] | null = null;
  private reconnectDelta: BoardReconnectDelta | null = null;
  private health: HermesHealth = {
    state: 'offline',
    checkedAt: new Date().toISOString(),
    detail: 'This connection hasn’t been checked.',
    simulated: false,
  };

  constructor(
    config: DesktopConnectionConfig,
    environmentId?: string,
    options?: DesktopAdapterOptions,
  ) {
    this.config = config;
    this.environmentName = options?.environmentName || 'Desktop';
    this.verifiedCapabilities = options?.verifiedCapabilities?.flags;
    this.usesEnvironmentPosture =
      environmentId !== undefined || options !== undefined;
    this.recordedIdentity = options?.recordedIdentity;
    this.onIdentityRecorded = options?.onIdentityRecorded;
    try {
      this.baseUrl = normalizeBaseUrl(config.bridgeUrl);
      this.configurationError = null;
    } catch (error) {
      this.baseUrl = '';
      this.configurationError = errorMessage(error);
      this.boardError = this.configurationError;
    }
    this.boardCacheKey =
      environmentId === undefined
        ? cacheKeyFor(this.baseUrl)
        : `${DESKTOP_CACHE_KEY}:${environmentId}`;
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
    const connectionDetail =
      this.connection === 'live'
        ? 'Task data was updated from this connection.'
        : this.connection === 'cached'
          ? `Showing the last successful board fetch. Refresh failed: ${this.boardError}`
          : `No cached board is available. Refresh failed: ${this.boardError}`;
    const identityDetail =
      this.identityState === 'mismatch'
        ? 'Connection details don’t match what was saved; controls are off.'
        : this.identityState === 'unverified'
          ? 'Connection details are saved on this device.'
          : `Connection details match what was saved${this.bridgeIdentity?.name ? `: ${this.bridgeIdentity.name}` : ''}.`;
    return {
      deployment: 'desktop',
      gateway:
        this.health.state === 'healthy'
          ? 'running'
          : this.health.state === 'offline'
            ? 'stopped'
            : 'unknown',
      dispatcher: 'unknown',
      connection: this.connection,
      isLive: this.connection === 'live',
      fetchedAt: this.fetchedAt,
      detail: `${connectionDetail} ${identityDetail}`,
      identityState: this.identityState,
      bridgeIdentity: this.bridgeIdentity ? { ...this.bridgeIdentity } : null,
      environmentName: this.environmentName,
    };
  }

  async getCapabilities(): Promise<HermesCapabilities> {
    return capabilitiesForEnvironment(
      this.verifiedCapabilities,
      this.usesEnvironmentPosture,
      this.identityState,
    );
  }

  getReconnectDelta(): BoardReconnectDelta | null {
    return this.reconnectDelta ? { ...this.reconnectDelta } : null;
  }

  dismissReconnectDelta(): void {
    this.reconnectDelta = null;
  }

  async getPushPublicKey(): Promise<string | null> {
    let payload: unknown;
    try {
      payload = await this.fetchPushKeyPayload();
    } catch (error) {
      if (error instanceof BridgeHttpError && error.status === 503) return null;
      throw error;
    }
    if (typeof payload === 'string') return nonEmptyString(payload) ?? null;
    if (!isRecord(payload)) return null;
    return (
      nonEmptyString(payload.vapid_public_key) ??
      nonEmptyString(payload.publicKey) ??
      nonEmptyString(payload.key) ??
      null
    );
  }

  async subscribePush(subscription: {
    endpoint: string;
    keys: { p256dh: string; auth: string };
  }): Promise<void> {
    const payload = await this.postJson('/api/push/subscribe', {
      endpoint: subscription.endpoint,
      keys: { p256dh: subscription.keys.p256dh, auth: subscription.keys.auth },
    });
    assertWriteSuccess(payload, 'push subscription');
  }

  async unsubscribePush(endpoint: string): Promise<void> {
    const payload = await this.postJson('/api/push/unsubscribe', { endpoint });
    assertWriteSuccess(payload, 'push unsubscription');
  }

  async getHealth(): Promise<HermesHealth> {
    const checkedAt = new Date().toISOString();
    try {
      const payload = await this.fetchJson('/api/health', false);
      this.updateBridgeIdentity(payload);
      const statusText = isRecord(payload)
        ? nonEmptyString(payload.status)
        : undefined;
      const status = statusText?.toLowerCase();
      const responseOk = isRecord(payload)
        ? payload.ok !== false &&
          !['error', 'failed', 'offline', 'stopped', 'unhealthy'].includes(
            status ?? '',
          )
        : true;
      const state = responseOk ? 'healthy' : 'degraded';
      this.health = {
        state,
        checkedAt,
        detail: responseOk
          ? `Connection check responded${statusText ? ` (${statusText})` : ''}.`
          : `Connection check reported ${statusText ?? 'unavailable'}.`,
        simulated: false,
        // Only an answered check says anything about the version; a failed
        // one (below) leaves it out rather than repeating an old answer.
        protocol: classifyBridgeProtocol(reportedBridgeProtocol(payload)),
      };
    } catch (error) {
      this.recomputeIdentityState();
      this.health = {
        state: this.connection === 'live' ? 'degraded' : 'offline',
        checkedAt,
        detail: `Health check failed: ${errorMessage(error)}`,
        simulated: false,
      };
    }
    return structuredClone(this.health);
  }

  private updateBridgeIdentity(payload: unknown): void {
    this.bridgeIdentity = bridgeIdentityFromHealth(payload);
    this.recomputeIdentityState();
  }

  private recomputeIdentityState(): void {
    const identity = this.bridgeIdentity;
    this.identityState = classifyEnvironmentIdentity(
      this.recordedIdentity,
      identity,
    );
    if (identity && !this.recordedIdentity) {
      this.recordedIdentity = { ...identity };
      try {
        this.onIdentityRecorded?.({ ...identity });
      } catch {
        // Identity recording must not turn a valid health response into a health failure.
      }
    }
  }

  async listRequests(): Promise<HermesRequest[]> {
    try {
      const payload = await this.fetchJson('/api/board', true);
      this.agentProfiles.clear();
      const freshRequests = collectTasks(payload).map((task) => {
        const request = mapBridgeTask(task);
        this.agentProfiles.set(request.assignee, profileFor(task));
        return request;
      });
      this.reconnectDelta = this.cachedFallbackSnapshot
        ? compareBoardSnapshots(this.cachedFallbackSnapshot, freshRequests)
        : null;
      this.cachedFallbackSnapshot = null;
      this.requests = freshRequests;
      this.connection = 'live';
      this.fetchedAt = new Date().toISOString();
      this.boardError = '';
      try {
        localStorageOrNull()?.setItem(
          this.boardCacheKey,
          JSON.stringify({
            fetchedAt: this.fetchedAt,
            requests: this.requests,
          } satisfies CachedBoard),
        );
      } catch {
        // A successful live response remains usable even if local caching is unavailable.
      }
      return structuredClone(this.requests);
    } catch (error) {
      this.boardError = errorMessage(error);
      const cached = readCachedBoard(this.baseUrl, this.boardCacheKey);
      if (cached) {
        this.requests = cached.requests;
        this.fetchedAt = cached.fetchedAt;
        this.connection = 'cached';
        this.cachedFallbackSnapshot ??= structuredClone(cached.requests);
      } else {
        this.requests = [];
        this.fetchedAt = null;
        this.connection = 'offline';
        this.cachedFallbackSnapshot = null;
      }
      return structuredClone(this.requests);
    }
  }

  async getRequest(id: string): Promise<HermesRequest | null> {
    if (!this.fetchedAt && this.connection === 'offline')
      await this.listRequests();
    return structuredClone(
      this.requests.find((request) => request.id === id) ?? null,
    );
  }

  async getTaskDetail(id: string): Promise<HermesTaskDetail | null> {
    try {
      const payload = await this.fetchJson(
        `/api/task/${encodeURIComponent(id)}`,
        true,
      );
      return structuredClone(mapBridgeTaskDetail(payload));
    } catch (error) {
      if (error instanceof BridgeHttpError && error.status === 404) return null;
      throw error;
    }
  }

  async listAgents(): Promise<HermesAgent[]> {
    const payload = await this.fetchJson('/api/agents', true);
    return responseArray(payload, 'agents', '/api/agents').map((agent) => {
      const profile = isRecord(agent.profile) ? agent.profile : {};
      const name =
        displayValue(agent.profile) ?? nonEmptyString(agent.name) ?? 'unknown';
      const runningRequest = this.requests.find(
        (request) => request.assignee === name && request.status === 'running',
      );
      const agentState = mapAgentState(agent.state);
      const recentTask = mapRecentAgentTask(agent.recent_task);
      const idleSince =
        agentState === 'idle' && agent.idle_since !== undefined
          ? (timestampString(agent.idle_since) ?? null)
          : undefined;
      return {
        name,
        role:
          nonEmptyString(profile.role) ??
          nonEmptyString(profile.title) ??
          'Agent',
        description:
          nonEmptyString(profile.description) ??
          'Profile provided by your agent connection.',
        availability: runningRequest ? 'busy' : 'available',
        currentRequestId: runningRequest?.id ?? null,
        ...(agentState ? { agentState } : {}),
        ...(recentTask !== undefined ? { recentTask } : {}),
        ...(idleSince !== undefined ? { idleSince } : {}),
        runCount: countValue(agent.runs),
        doneCount: countValue(agent.done),
        failedCount: countValue(agent.failed),
        lastActive: timestampString(agent.last_active) ?? null,
      };
    });
  }

  async listRuns(requestId: string): Promise<HermesRun[]> {
    const payload = await this.fetchJson(
      `/api/task/${encodeURIComponent(requestId)}/runs`,
      true,
    );
    return responseArray(payload, 'runs', '/api/task/:id/runs').map(
      (run, index) => mapBridgeRun(run, requestId, index),
    );
  }

  async listTaskEvents(
    requestId: string,
    options: HermesTaskEventOptions = {},
  ): Promise<HermesTaskEventPage> {
    const query = new URLSearchParams();
    const requestedLimit = options.limit;
    const limit =
      typeof requestedLimit === 'number' && Number.isFinite(requestedLimit)
        ? Math.max(1, Math.min(200, Math.floor(requestedLimit)))
        : 50;
    query.set('limit', String(limit));
    if (options.before) query.set('before', options.before);
    const payload = await this.fetchJson(
      `/api/task/${encodeURIComponent(requestId)}/events?${query.toString()}`,
      true,
    );
    return {
      events: responseArray(payload, 'events', '/api/task/:id/events').map(
        (event, index) => mapBridgeEvent(event, requestId, index),
      ),
      nextBefore: isRecord(payload)
        ? (displayValue(payload.next_before) ?? null)
        : null,
    };
  }

  async listBoardEvents(
    options: { limit?: number; before?: string } = {},
  ): Promise<{
    events: HermesBoardEvent[];
    nextBefore: string | null;
  }> {
    const query = new URLSearchParams();
    const requestedLimit = options.limit;
    const limit =
      typeof requestedLimit === 'number' && Number.isFinite(requestedLimit)
        ? Math.max(1, Math.min(200, Math.floor(requestedLimit)))
        : 50;
    query.set('limit', String(limit));
    if (options.before) query.set('before', options.before);
    const payload = await this.fetchJson(
      `/api/events?${query.toString()}`,
      true,
    );
    if (!isRecord(payload) || payload.ok !== true) {
      throw new Error('The connection returned unreadable activity.');
    }
    const events = responseArray(payload, 'events', '/api/events').map(
      (event, index) => {
        const taskId =
          displayValue(
            firstValue(event, ['task_id', 'request_id', 'taskId']),
          ) ?? 'unknown';
        const mapped = mapBridgeEvent(event, taskId, index);
        return {
          ...mapped,
          taskTitle:
            typeof event.task_title === 'string'
              ? event.task_title
              : mapped.taskId,
          taskStatus:
            typeof event.task_status === 'string' ? event.task_status : '',
          payloadText: serializeEventPayload(event.payload),
        };
      },
    );
    const cursor = payload.next_before;
    if (
      cursor !== null &&
      typeof cursor !== 'number' &&
      typeof cursor !== 'string'
    ) {
      throw new Error('More activity couldn’t be loaded.');
    }
    return {
      events,
      nextBefore: cursor === null ? null : String(cursor),
    };
  }

  async listTaskComments(requestId: string): Promise<HermesComment[]> {
    const payload = await this.fetchJson(
      `/api/task/${encodeURIComponent(requestId)}/comments`,
      true,
    );
    return responseArray(payload, 'comments', '/api/task/:id/comments').map(
      (comment, index) => mapBridgeComment(comment, requestId, index),
    );
  }

  async createTask(input: DesktopCreateTaskInput): Promise<string> {
    const title = input.title.trim();
    const assignee = input.assignee.trim();
    const idempotencyKey = input.idempotencyKey.trim();
    if (!title) throw new Error('A task title is required.');
    if (!assignee) throw new Error('Choose an agent for this task.');
    if (!idempotencyKey) throw new Error('This task couldn’t be sent safely.');
    const payload = await this.postJson('/api/tasks', {
      title,
      assignee,
      ...(input.tenant?.trim() ? { tenant: input.tenant.trim() } : {}),
      idempotency_key: idempotencyKey,
    });
    assertWriteSuccess(payload, 'task creation');
    const task =
      isRecord(payload) && isRecord(payload.task) ? payload.task : {};
    const id = isRecord(payload)
      ? (displayValue(payload.task_id) ??
        displayValue(payload.id) ??
        displayValue(task.id))
      : undefined;
    if (!id)
      throw new Error('The connection didn’t confirm that the task was added.');
    return id;
  }

  async comment(taskId: string, text: string, author: string): Promise<void> {
    if (!text.trim()) throw new Error('A comment is required.');
    if (!author.trim()) throw new Error('A name is needed for this comment.');
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/comment`,
      {
        text: text.trim(),
        author: author.trim(),
      },
    );
    assertWriteSuccess(payload, 'comment');
  }

  async block(taskId: string, reason: string): Promise<void> {
    if (!reason.trim()) throw new Error('A hold reason is required.');
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/block`,
      { reason: reason.trim() },
    );
    assertWriteSuccess(payload, 'hold');
  }

  async unblock(taskId: string): Promise<void> {
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/unblock`,
    );
    assertWriteSuccess(payload, 'unblock');
  }

  async stop(taskId: string): Promise<DesktopStopEvidence> {
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/stop`,
    );
    assertWriteSuccess(payload, 'stop');
    return mapStopEvidence(payload);
  }

  async assign(taskId: string, assignee: string): Promise<void> {
    if (!assignee.trim()) throw new Error('An assignee is required.');
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/assign`,
      { assignee: assignee.trim() },
    );
    assertWriteSuccess(payload, 'assignment');
  }

  async archive(taskId: string): Promise<void> {
    const payload = await this.postJson(
      `/api/tasks/${encodeURIComponent(taskId)}/archive`,
    );
    assertWriteSuccess(payload, 'archive');
  }

  async listOutputs(): Promise<HermesOutput[]> {
    const items: Record<string, unknown>[] = [];
    const runCache = new Map<string, Promise<HermesRun[]>>();
    let before: string | null = null;

    for (let page = 0; page < 10; page += 1) {
      const query = new URLSearchParams({ limit: '100' });
      if (before !== null) query.set('before', before);
      const payload = await this.fetchJson(
        `/api/outputs?${query.toString()}`,
        true,
      );
      if (!isRecord(payload) || payload.ok !== true) {
        throw new Error('The connection returned unreadable document data.');
      }
      items.push(...responseArray(payload, 'outputs', '/api/outputs'));
      if (payload.next_before === null) {
        return this.mapBridgeOutputItems(items, runCache);
      }
      if (typeof payload.next_before !== 'string') {
        throw new Error('More documents couldn’t be loaded.');
      }
      before = payload.next_before;
    }

    throw new Error('There are too many documents to load at once.');
  }

  async listTaskOutputs(requestId: string): Promise<HermesOutput[] | null> {
    try {
      const payload = await this.fetchJson(
        `/api/task/${encodeURIComponent(requestId)}/outputs`,
        true,
      );
      if (!isRecord(payload) || payload.ok !== true) {
        throw new Error(
          'The connection returned unreadable documents for this task.',
        );
      }
      const items = responseArray(payload, 'outputs', '/api/task/:id/outputs');
      return this.mapBridgeOutputItems(
        items,
        new Map<string, Promise<HermesRun[]>>(),
      );
    } catch (error) {
      if (error instanceof BridgeHttpError && error.status === 404) return null;
      throw error;
    }
  }

  async getOutputContent(
    requestId: string,
    outputId: string,
  ): Promise<HermesOutputContent> {
    try {
      const payload = await this.fetchJson(
        `/api/task/${encodeURIComponent(requestId)}/outputs/${encodeURIComponent(outputId)}`,
        true,
      );
      if (!isRecord(payload) || payload.ok !== true) {
        throw new Error('The connection returned unreadable document text.');
      }
      if (
        (payload.content !== null && typeof payload.content !== 'string') ||
        (payload.preview !== null && typeof payload.preview !== 'string') ||
        typeof payload.truncated !== 'boolean' ||
        typeof payload.preview_truncated !== 'boolean' ||
        typeof payload.metadata_only !== 'boolean'
      ) {
        throw new Error('The connection returned unreadable document text.');
      }
      return {
        content: payload.content,
        preview: payload.preview,
        truncated: payload.truncated,
        previewTruncated: payload.preview_truncated,
        metadataOnly: payload.metadata_only,
        missing: false,
      };
    } catch (error) {
      if (error instanceof BridgeHttpError && error.status === 410) {
        return {
          content: null,
          preview: null,
          truncated: false,
          previewTruncated: false,
          metadataOnly: false,
          missing: true,
        };
      }
      throw error;
    }
  }

  private async mapBridgeOutputItems(
    items: Record<string, unknown>[],
    runCache: Map<string, Promise<HermesRun[]>>,
  ): Promise<HermesOutput[]> {
    return Promise.all(
      items.map(async (item) => {
        const id = nonEmptyString(item.id);
        const requestId = nonEmptyString(item.task_id);
        const title = nonEmptyString(item.title);
        const kind = item.kind;
        const contentType = nonEmptyString(item.content_type);
        const createdAt = timestampString(item.created_at);
        const runId = item.run_id;
        const size = item.size;
        if (
          !id ||
          !requestId ||
          !title ||
          (kind !== 'file' &&
            kind !== 'text' &&
            kind !== 'log' &&
            kind !== 'attachment') ||
          !contentType ||
          !createdAt ||
          typeof item.available !== 'boolean' ||
          (runId !== null &&
            (typeof runId !== 'number' || !Number.isFinite(runId))) ||
          (size !== null &&
            (typeof size !== 'number' || !Number.isFinite(size)))
        ) {
          throw new Error(
            'The connection returned a document the app couldn’t read.',
          );
        }

        const parentRequest = this.requests.find(
          (request) => request.id === requestId,
        );
        let producingAgent: string | undefined;
        if (runId !== null) {
          let runsPromise = runCache.get(requestId);
          if (!runsPromise) {
            runsPromise = this.listRuns(requestId);
            runCache.set(requestId, runsPromise);
          }
          const run = (await runsPromise).find(
            (candidate) => candidate.id === String(runId),
          );
          producingAgent = run?.profile;
        }

        return {
          id,
          title,
          producingAgent:
            producingAgent ?? parentRequest?.assignee ?? 'Unknown',
          requestId,
          status: parentRequest?.status === 'done' ? 'ready' : 'draft',
          preview: '',
          available: item.available,
          kind,
          contentType,
          size,
          createdAt,
        };
      }),
    );
  }

  private async postJson(
    path: string,
    body?: Record<string, unknown>,
  ): Promise<unknown> {
    return this.fetchJson(path, true, {
      method: 'POST',
      headers: body ? { 'Content-Type': 'application/json' } : undefined,
      body: body ? JSON.stringify(body) : undefined,
    });
  }

  private async fetchPushKeyPayload(): Promise<unknown> {
    if (this.configurationError) throw new Error(this.configurationError);
    const headers = new Headers({ Accept: 'application/json, text/plain' });
    if (this.config.token.trim())
      headers.set('X-Bridge-Token', this.config.token.trim());
    const controller = new AbortController();
    const timeout = window.setTimeout(() => controller.abort(), 8000);
    try {
      const response = await fetch(
        new URL('api/push/key', `${this.baseUrl}/`),
        {
          method: 'GET',
          headers,
          cache: 'no-store',
          credentials: 'omit',
          redirect: 'error',
          signal: controller.signal,
        },
      );
      const text = await response.text();
      let payload: unknown = null;
      if (text.trim()) {
        try {
          payload = JSON.parse(text) as unknown;
        } catch {
          payload = text;
        }
      }
      if (!response.ok) {
        const detail = isRecord(payload)
          ? nonEmptyString(payload.error)
          : nonEmptyString(payload);
        throw new BridgeHttpError(response.status, detail);
      }
      return payload;
    } finally {
      window.clearTimeout(timeout);
    }
  }

  private async fetchJson(
    path: string,
    authenticated: boolean,
    init: RequestInit = {},
  ): Promise<unknown> {
    if (this.configurationError) throw new Error(this.configurationError);
    const headers = new Headers(init.headers);
    headers.set('Accept', 'application/json');
    if (authenticated && this.config.token.trim()) {
      headers.set('X-Bridge-Token', this.config.token.trim());
    }
    const controller = new AbortController();
    const timeout = window.setTimeout(() => controller.abort(), 8000);
    try {
      const response = await fetch(
        new URL(path.replace(/^\//, ''), `${this.baseUrl}/`),
        {
          ...init,
          method: init.method ?? 'GET',
          headers,
          cache: 'no-store',
          credentials: 'omit',
          redirect: 'error',
          signal: controller.signal,
        },
      );
      let payload: unknown;
      try {
        payload = (await response.json()) as unknown;
      } catch (error) {
        if (!response.ok) throw new BridgeHttpError(response.status);
        throw error;
      }
      if (!response.ok) {
        const detail = isRecord(payload)
          ? nonEmptyString(payload.error)
          : undefined;
        throw new BridgeHttpError(response.status, detail);
      }
      return payload;
    } finally {
      window.clearTimeout(timeout);
    }
  }

  getConnectionDetail(): string {
    if (this.connection === 'cached')
      return `Refresh failed: ${this.boardError}`;
    if (this.connection === 'offline')
      return `No board data available: ${this.boardError}`;
    return 'Task data was updated from this connection.';
  }
}

export function createEnvironmentAdapter(
  entry: EnvironmentEntry,
  callbacks: { onIdentityRecorded: (identity: BridgeIdentity) => void },
): DesktopAdapter {
  return new DesktopAdapter(
    { bridgeUrl: entry.bridgeUrl, token: entry.token },
    entry.id,
    {
      verifiedCapabilities: entry.verifiedCapabilities,
      recordedIdentity: entry.identity,
      environmentName: entry.name,
      onIdentityRecorded: callbacks.onIdentityRecorded,
    },
  );
}

function errorMessage(error: unknown): string {
  if (error instanceof DOMException && error.name === 'AbortError')
    return 'The connection took too long to respond.';
  if (error instanceof TypeError)
    return 'Couldn’t reach the connection. Check the address and browser access settings.';
  return error instanceof Error
    ? error.message
    : 'The connection failed for an unknown reason.';
}
