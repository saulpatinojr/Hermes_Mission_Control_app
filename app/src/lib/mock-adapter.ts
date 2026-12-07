import type {
  HermesAdapter,
  HermesAgent,
  HermesCapabilities,
  HermesComment,
  HermesDemoActions,
  HermesEnvironment,
  HermesHealth,
  HermesOutput,
  HermesRequest,
  HermesRun,
} from './hermes-types';

const now = '2025-02-18T14:30:00.000Z';

const capabilities: HermesCapabilities = {
  requests: { read: true, create: true, comment: true, reassign: true, block: true, complete: true },
  agents: { list: true, status: true, activity: true },
  execution: { history: true, cancel: false, events: false },
  outputs: { list: true, preview: true, approve: false },
};

const agents: HermesAgent[] = [
  { name: 'strategist', role: 'Content strategy', description: 'Finds the sharpest angle, audience tension, and editorial shape for each assignment.', availability: 'available', currentRequestId: null },
  { name: 'writer', role: 'Long-form writer', description: 'Turns a clear brief into useful, distinctly voiced editorial copy.', availability: 'available', currentRequestId: null },
  { name: 'editor', role: 'Editorial review', description: 'Checks structure, accuracy, tone, and readiness before work moves forward.', availability: 'busy', currentRequestId: 'req-editor' },
  { name: 'social', role: 'Social adaptation', description: 'Translates approved stories into concise channel-native companion copy.', availability: 'available', currentRequestId: null },
  { name: 'default', role: 'General operator', description: 'Handles unclassified tasks and keeps the queue moving when a specialist is not required.', availability: 'available', currentRequestId: null },
];

const requests: HermesRequest[] = [
  {
    id: 'req-root', title: 'Build a practical guide to calmer team handoffs',
    body: 'Create one useful content package for teams that lose context between asynchronous shifts. Keep the advice concrete: what to leave in a handoff, how to flag uncertainty, and what the next person should do first. The package includes a strategy, a lead article, editorial review, a social adaptation, and a short internal summary.',
    status: 'todo', assignee: 'default', tenant: 'content-pipeline', createdAt: '2025-02-18T09:12:00.000Z',
    comments: [{ id: 'c-root-1', author: 'Mara Chen', body: 'Keep the examples grounded in real work queues, not generic productivity advice.', createdAt: '2025-02-18T09:28:00.000Z' }],
    runs: [], attachments: [{ id: 'att-root-1', name: 'handoff-interview-notes.md', kind: 'document', sizeLabel: '18 KB' }],
  },
  {
    id: 'req-strategy', title: 'Set the editorial angle and evidence plan',
    body: 'Define the reader, central tension, and evidence checklist for the handoff guide. Deliver a concise angle that gives the writer a clear way into the story.',
    status: 'done', assignee: 'strategist', tenant: 'content-pipeline', createdAt: '2025-02-18T09:20:00.000Z',
    comments: [{ id: 'c-strategy-1', author: 'strategist', body: 'Angle: a handoff is a small promise to the next person. Lead with context, confidence, and the first useful action.', createdAt: '2025-02-18T10:04:00.000Z' }],
    runs: [{ id: 'run-strategy-1', requestId: 'req-strategy', status: 'succeeded', startedAt: '2025-02-18T09:40:00.000Z', finishedAt: '2025-02-18T10:04:00.000Z' }],
    attachments: [],
  },
  {
    id: 'req-writer', title: 'Draft the guide: leave the next person a runway',
    body: 'Write the lead article using the approved angle. Include a lightweight handoff template and specific examples for work that is still uncertain.',
    status: 'done', assignee: 'writer', tenant: 'content-pipeline', createdAt: '2025-02-18T10:05:00.000Z',
    comments: [{ id: 'c-writer-1', author: 'writer', body: 'Draft is ready for editorial. The template ends with a named next action rather than a vague status update.', createdAt: '2025-02-18T11:42:00.000Z' }],
    runs: [{ id: 'run-writer-1', requestId: 'req-writer', status: 'succeeded', startedAt: '2025-02-18T10:19:00.000Z', finishedAt: '2025-02-18T11:42:00.000Z' }],
    attachments: [{ id: 'att-writer-1', name: 'handoff-runway-draft.md', kind: 'document', sizeLabel: '6 KB' }],
  },
  {
    id: 'req-editor', title: 'Review the draft, then post the approved article',
    body: 'Review the handoff article for clarity, useful specificity, and unsupported claims. Leave any edits as comments. Once the draft is approved, prepare the final editorial package for the owner to post manually.',
    status: 'running', assignee: 'editor', tenant: 'content-pipeline', createdAt: '2025-02-18T11:48:00.000Z',
    comments: [{ id: 'c-editor-1', author: 'Mara Chen', body: 'Please check that the sample handoff works for a blocked item as well as a routine one.', createdAt: '2025-02-18T12:02:00.000Z' }],
    runs: [{ id: 'run-editor-1', requestId: 'req-editor', status: 'running', startedAt: '2025-02-18T12:11:00.000Z', finishedAt: null }],
    attachments: [{ id: 'att-editor-1', name: 'editorial-checklist.txt', kind: 'document', sizeLabel: '2 KB' }],
  },
  {
    id: 'req-social', title: 'Adapt the guide into a social thread',
    body: 'After editorial review, create a short social thread that makes the handoff template easy to remember. No publishing; return copy for a person to review and post.',
    status: 'todo', assignee: 'social', tenant: 'content-pipeline', createdAt: '2025-02-18T11:55:00.000Z',
    comments: [], runs: [], attachments: [],
  },
  {
    id: 'req-summary', title: 'Write a five-line internal summary',
    body: 'Summarize the article, its intended reader, and the most useful behavior change for the team. Keep it short enough for an internal update.',
    status: 'todo', assignee: 'default', tenant: 'content-pipeline', createdAt: '2025-02-18T12:01:00.000Z',
    comments: [], runs: [], attachments: [],
  },
  {
    id: 'req-blocked', title: 'Verify the customer quote permissions',
    body: 'The draft references a customer quote from an interview. Confirm that the quote can be used and identify the approved attribution. Work is paused until the owner confirms permissions.',
    status: 'blocked', assignee: 'default', tenant: 'editorial-ops', createdAt: '2025-02-17T16:20:00.000Z',
    comments: [{ id: 'c-blocked-1', author: 'Mara Chen', body: 'Waiting on the interview owner. Do not include the quote until confirmed.', createdAt: '2025-02-18T08:15:00.000Z' }],
    runs: [{ id: 'run-blocked-1', requestId: 'req-blocked', status: 'failed', startedAt: '2025-02-17T16:40:00.000Z', finishedAt: '2025-02-17T16:42:00.000Z' }],
    attachments: [{ id: 'att-blocked-1', name: 'quote-context.txt', kind: 'document', sizeLabel: '1 KB' }],
  },
  {
    id: 'req-triage', title: 'Explore a monthly field-notes series',
    body: 'Collect the initial idea, identify what would make this series distinct, and suggest a small first installment to test the format.',
    status: 'triage', assignee: 'default', tenant: 'editorial-ops', createdAt: '2025-02-18T13:04:00.000Z',
    comments: [], runs: [], attachments: [],
  },
];

const outputs: HermesOutput[] = [
  {
    id: 'out-runway', title: 'Leave the next person a runway', producingAgent: 'writer', requestId: 'req-writer', status: 'draft',
    preview: 'A good handoff does more than announce that work moved. It gives the next person a runway: enough context to understand what changed, enough confidence to know what is solid, and one clear first step.\\n\\nTry this: “The signup review is ready. I checked the mobile flow and the copy is final. The open question is pricing language; please confirm with Jo before sending the test.”',
  },
  {
    id: 'out-field-notes', title: 'A field note on work that waits', producingAgent: 'default', requestId: 'req-triage', status: 'draft',
    preview: 'When work has to wait, make the wait legible. Name what is blocked, who or what can unblock it, and the last safe thing someone can do in the meantime. A queue becomes easier to trust when “waiting” is a real state with a next move.',
  },
];

export class MockAdapter implements HermesAdapter, HermesDemoActions {
  private connected = false;

  async connect(): Promise<void> { this.connected = true; }
  async disconnect(): Promise<void> { this.connected = false; }
  async getEnvironment(): Promise<HermesEnvironment> {
    return { deployment: 'desktop', gateway: 'running', dispatcher: 'active', connection: this.connected ? 'cached' : 'offline', isLive: false };
  }
  async getCapabilities(): Promise<HermesCapabilities> { return structuredClone(capabilities); }
  async getHealth(): Promise<HermesHealth> {
    return { state: this.connected ? 'healthy' : 'offline', checkedAt: now, detail: 'MockAdapter only · no network or Hermes connection', simulated: true };
  }
  async listRequests(): Promise<HermesRequest[]> { return structuredClone(requests); }
  async getRequest(id: string): Promise<HermesRequest | null> { return structuredClone(requests.find((request) => request.id === id) ?? null); }
  async listAgents(): Promise<HermesAgent[]> { return structuredClone(agents); }
  async listRuns(requestId: string): Promise<HermesRun[]> {
    return structuredClone(requests.find((request) => request.id === requestId)?.runs ?? []);
  }
  async listOutputs(): Promise<HermesOutput[]> { return structuredClone(outputs); }

  async createRequest(input: { title: string; body: string }): Promise<HermesRequest> {
    const request: HermesRequest = {
      id: `req-${Date.now().toString(36)}`, title: input.title.trim(), body: input.body.trim(), status: 'triage',
      assignee: 'default', tenant: 'editorial-ops', comments: [], runs: [], attachments: [], createdAt: new Date().toISOString(),
    };
    requests.unshift(request);
    return structuredClone(request);
  }
  async addComment(requestId: string, body: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (!request) throw new Error('Request not found in demo data.');
    const comment: HermesComment = { id: `comment-${Date.now().toString(36)}`, author: 'Mara Chen', body: body.trim(), createdAt: new Date().toISOString() };
    request.comments.push(comment);
  }
  async reassignRequest(requestId: string, agentName: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (!request) throw new Error('Request not found in demo data.');
    request.assignee = agentName;
    agents.forEach((agent) => {
      if (agent.currentRequestId === requestId) { agent.currentRequestId = null; agent.availability = 'available'; }
      if (agent.name === agentName && request.status === 'running') { agent.currentRequestId = requestId; agent.availability = 'busy'; }
    });
  }
  async blockRequest(requestId: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (request) request.status = 'blocked';
  }
  async unblockRequest(requestId: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (request) request.status = 'todo';
  }
  async completeRequest(requestId: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (request) request.status = 'done';
  }
}

export class DesktopAdapter implements HermesAdapter {
  private notImplemented(): never {
    throw new Error('DesktopAdapter is not implemented. Use MockAdapter for the local demo.');
  }
  async connect(): Promise<void> { this.notImplemented(); }
  async disconnect(): Promise<void> { this.notImplemented(); }
  async getEnvironment(): Promise<HermesEnvironment> { return this.notImplemented(); }
  async getCapabilities(): Promise<HermesCapabilities> { return this.notImplemented(); }
  async getHealth(): Promise<HermesHealth> { return this.notImplemented(); }
  async listRequests(): Promise<HermesRequest[]> { return this.notImplemented(); }
  async getRequest(_id: string): Promise<HermesRequest | null> { return this.notImplemented(); }
  async listAgents(): Promise<HermesAgent[]> { return this.notImplemented(); }
  async listRuns(_requestId: string): Promise<HermesRun[]> { return this.notImplemented(); }
  async listOutputs(): Promise<HermesOutput[]> { return this.notImplemented(); }
}
