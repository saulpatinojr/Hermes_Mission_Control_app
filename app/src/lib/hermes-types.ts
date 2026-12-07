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
  status: 'queued' | 'running' | 'succeeded' | 'failed' | 'cancelled';
  startedAt: string;
  finishedAt: string | null;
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
};

export type HermesOutput = {
  id: string;
  title: string;
  producingAgent: string;
  requestId: string;
  status: 'draft' | 'ready' | 'approved';
  preview: string;
};

export type HermesCapabilities = {
  requests: {
    read: boolean;
    create: boolean;
    comment: boolean;
    reassign: boolean;
    block: boolean;
    complete: boolean;
  };
  agents: {
    list: boolean;
    status: boolean;
    activity: boolean;
  };
  execution: {
    history: boolean;
    cancel: boolean;
    events: boolean;
  };
  outputs: {
    list: boolean;
    preview: boolean;
    approve: boolean;
  };
};

export type HermesEnvironment = {
  deployment: string;
  gateway: 'running' | 'stopped' | 'unknown';
  dispatcher: 'active' | 'idle' | 'unknown';
  connection: 'simulated' | 'live' | 'cached' | 'offline';
  isLive: boolean;
  fetchedAt?: string | null;
  detail?: string;
};

export type HermesHealth = {
  state: 'healthy' | 'degraded' | 'offline';
  checkedAt: string;
  detail: string;
  simulated: boolean;
};

export interface HermesAdapter {
  connect(): Promise<void>;
  disconnect(): Promise<void>;
  getEnvironment(): Promise<HermesEnvironment>;
  getCapabilities(): Promise<HermesCapabilities>;
  getHealth(): Promise<HermesHealth>;
  listRequests(): Promise<HermesRequest[]>;
  getRequest(id: string): Promise<HermesRequest | null>;
  listAgents(): Promise<HermesAgent[]>;
  listRuns(requestId: string): Promise<HermesRun[]>;
  listOutputs(): Promise<HermesOutput[]>;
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
