import type { BridgeProtocolStatus } from './bridge-protocol';
export type HermesRequestStatus =
  | 'triage'
  | 'todo'
  | 'ready'
  | 'running'
  | 'blocked'
  | 'review'
  | 'done'
  | 'archived';

export type HermesComment = {
  id: string;
  author: string;
  body: string;
  createdAt: string;
};

export type HermesAttachment = {
  id: string;
  name: string;
  kind: 'document' | 'image' | 'link';
  sizeLabel?: string;
};

export type HermesRun = {
  id: string;
  requestId: string;
  status:
    'queued' | 'running' | 'succeeded' | 'failed' | 'cancelled' | 'unknown';
  profile?: string;
  startedAt: string;
  finishedAt: string | null;
  summary?: string | null;
  error?: string | null;
};

export type HermesRequest = {
  id: string;
  title: string;
  body: string;
  status: HermesRequestStatus;
  assignee: string;
  tenant: string;
  comments: HermesComment[];
  runs: HermesRun[];
  attachments: HermesAttachment[];
  createdAt: string;
};

export type HermesAgent = {
  name: string;
  role: string;
  description: string;
  availability: 'available' | 'busy' | 'offline';
  currentRequestId: string | null;
  agentState?: 'working' | 'blocked' | 'idle';
  recentTask?: { id: string; status: HermesRequestStatus | null } | null;
  idleSince?: string | null;
  runCount?: number;
  doneCount?: number;
  failedCount?: number;
  lastActive?: string | null;
};

export type HermesTaskDetail = {
  request: HermesRequest;
  parents: string[];
  children: string[];
  result: string | null;
  failureInfo: string | null;
  blockReason: string | null;
  taskFields: Array<{ label: string; value: string }>;
  commentCount: number;
  runCount: number;
};

export type HermesTaskEvent = {
  id: string;
  taskId: string;
  type: string;
  actor: string;
  message: string;
  createdAt: string;
};

export type HermesBoardEvent = HermesTaskEvent & {
  taskTitle: string;
  taskStatus: string;
  payloadText: string;
};

export type HermesNotification = {
  id: string;
  eventId: number;
  taskId: string;
  taskTitle: string;
  class: 'completed' | 'failed' | 'blocked' | 'approval-required';
  message: string;
  createdAt: string;
};

export type HermesTaskEventPage = {
  events: HermesTaskEvent[];
  nextBefore: string | null;
};

export type HermesTaskEventOptions = {
  limit?: number;
  before?: string;
};

export type HermesOutput = {
  id: string;
  title: string;
  producingAgent: string;
  requestId: string;
  status: 'draft' | 'ready' | 'approved';
  preview: string;
  available: boolean;
  kind: 'file' | 'text' | 'log' | 'attachment';
  contentType: string;
  size: number | null;
  createdAt: string;
};

export type HermesOutputContent = {
  content: string | null;
  preview: string | null;
  truncated: boolean;
  previewTruncated: boolean;
  metadataOnly: boolean;
  missing: boolean;
};

export type HermesCapabilities = {
  requests: {
    read: boolean;
    create: boolean;
    comment: boolean;
    reassign: boolean;
    block: boolean;
    unblock: boolean;
    complete: boolean;
    archive: boolean;
  };
  agents: {
    list: boolean;
    status: boolean;
    activity: boolean;
  };
  execution: {
    history: boolean;
    cancel: boolean;
    stop: boolean;
    events: boolean;
  };
  outputs: {
    list: boolean;
    preview: boolean;
    approve: boolean;
  };
  push: {
    subscribe: boolean;
  };
};

export type HermesEnvironmentIdentity = {
  id: string;
  name: string;
  role?: string;
};
export type HermesEnvironmentIdentityState =
  'verified' | 'mismatch' | 'unverified';

export type HermesEnvironment = {
  deployment: string;
  gateway: 'running' | 'stopped' | 'unknown';
  dispatcher: 'active' | 'idle' | 'unknown';
  connection: 'simulated' | 'live' | 'cached' | 'offline';
  isLive: boolean;
  fetchedAt?: string | null;
  detail?: string;
  identityState?: HermesEnvironmentIdentityState;
  bridgeIdentity?: HermesEnvironmentIdentity | null;
  environmentName?: string;
};

export type HermesHealth = {
  state: 'healthy' | 'degraded' | 'offline';
  checkedAt: string;
  detail: string;
  simulated: boolean;
  /**
   * How the connection's contract version compares with the one this app was
   * built for. Absent for sample data and when the last check got no answer.
   */
  protocol?: BridgeProtocolStatus;
};

export interface HermesAdapter {
  connect(): Promise<void>;
  disconnect(): Promise<void>;
  getEnvironment(): Promise<HermesEnvironment>;
  getCapabilities(): Promise<HermesCapabilities>;
  getHealth(): Promise<HermesHealth>;
  listRequests(): Promise<HermesRequest[]>;
  getRequest(id: string): Promise<HermesRequest | null>;
  getTaskDetail(id: string): Promise<HermesTaskDetail | null>;
  listAgents(): Promise<HermesAgent[]>;
  listRuns(requestId: string): Promise<HermesRun[]>;
  listTaskEvents(
    requestId: string,
    options?: HermesTaskEventOptions,
  ): Promise<HermesTaskEventPage>;
  listTaskComments(requestId: string): Promise<HermesComment[]>;
  listOutputs(): Promise<HermesOutput[]>;
  getPushPublicKey(): Promise<string | null>;
  subscribePush(subscription: {
    endpoint: string;
    keys: { p256dh: string; auth: string };
  }): Promise<void>;
  unsubscribePush(endpoint: string): Promise<void>;
}

/** Mutations intentionally live outside the read-only HermesAdapter contract. */
export interface HermesDemoActions {
  createRequest(input: { title: string; body: string }): Promise<HermesRequest>;
  addComment(requestId: string, body: string): Promise<void>;
  reassignRequest(requestId: string, agentName: string): Promise<void>;
  blockRequest(requestId: string): Promise<void>;
  unblockRequest(requestId: string): Promise<void>;
  completeRequest(requestId: string): Promise<void>;
}
