import type {
  HermesAdapter,
  HermesAgent,
  HermesBoardEvent,
  HermesCapabilities,
  HermesComment,
  HermesDemoActions,
  HermesEnvironment,
  HermesHealth,
  HermesOutput,
  HermesOutputContent,
  HermesRequest,
  HermesRun,
  HermesTaskDetail,
  HermesTaskEvent,
  HermesTaskEventOptions,
  HermesTaskEventPage,
} from './hermes-types';
import { taskStatusLabel } from './plain-language';

const now = '2025-02-18T14:30:00.000Z';

const capabilities: HermesCapabilities = {
  requests: {
    read: true,
    create: true,
    comment: true,
    reassign: true,
    block: true,
    unblock: true,
    complete: true,
    archive: false,
  },
  agents: { list: true, status: true, activity: true },
  execution: { history: true, cancel: false, stop: false, events: true },
  outputs: { list: true, preview: true, approve: false },
  push: { subscribe: false },
};

const agents: HermesAgent[] = [
  {
    name: 'strategist',
    role: 'Content planner',
    description:
      'Plans the main idea, audience, and evidence for each assignment.',
    availability: 'available',
    currentRequestId: null,
  },
  {
    name: 'writer',
    role: 'Writer',
    description: 'Turns a clear task into useful writing.',
    availability: 'available',
    currentRequestId: null,
  },
  {
    name: 'editor',
    role: 'Editor',
    description:
      'Checks clarity, accuracy, and tone before work moves forward.',
    availability: 'busy',
    currentRequestId: 'req-editor',
  },
  {
    name: 'social',
    role: 'Social writer',
    description: 'Adapts approved stories for social channels.',
    availability: 'available',
    currentRequestId: null,
  },
  {
    name: 'default',
    role: 'General agent',
    description: 'Handles tasks that don’t need a specialist.',
    availability: 'available',
    currentRequestId: null,
  },
];

const requests: HermesRequest[] = [
  {
    id: 'req-root',
    title: 'Build a practical guide to calmer team handoffs',
    body: 'Create one useful content package for teams that lose context between asynchronous shifts. Keep the advice concrete: what to leave in a handoff, how to flag uncertainty, and what the next person should do first. The package includes a strategy, a lead article, editorial review, a social adaptation, and a short internal summary.',
    status: 'todo',
    assignee: 'default',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T09:12:00.000Z',
    comments: [
      {
        id: 'c-root-1',
        author: 'Mara Chen',
        body: 'Keep the examples grounded in real work queues, not generic productivity advice.',
        createdAt: '2025-02-18T09:28:00.000Z',
      },
    ],
    runs: [],
    attachments: [
      {
        id: 'att-root-1',
        name: 'handoff-interview-notes.md',
        kind: 'document',
        sizeLabel: '18 KB',
      },
    ],
  },
  {
    id: 'req-strategy',
    title: 'Set the editorial angle and evidence plan',
    body: 'Define the reader, central tension, and evidence checklist for the handoff guide. Deliver a concise angle that gives the writer a clear way into the story.',
    status: 'done',
    assignee: 'strategist',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T09:20:00.000Z',
    comments: [
      {
        id: 'c-strategy-1',
        author: 'strategist',
        body: 'Angle: a handoff is a small promise to the next person. Lead with context, confidence, and the first useful action.',
        createdAt: '2025-02-18T10:04:00.000Z',
      },
    ],
    runs: [
      {
        id: 'run-strategy-1',
        requestId: 'req-strategy',
        status: 'succeeded',
        startedAt: '2025-02-18T09:40:00.000Z',
        finishedAt: '2025-02-18T10:04:00.000Z',
      },
    ],
    attachments: [],
  },
  {
    id: 'req-writer',
    title: 'Draft the guide: leave the next person a runway',
    body: 'Write the lead article using the approved angle. Include a lightweight handoff template and specific examples for work that is still uncertain.',
    status: 'done',
    assignee: 'writer',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T10:05:00.000Z',
    comments: [
      {
        id: 'c-writer-1',
        author: 'writer',
        body: 'Draft is ready for editorial. The template ends with a named next action rather than a vague status update.',
        createdAt: '2025-02-18T11:42:00.000Z',
      },
    ],
    runs: [
      {
        id: 'run-writer-1',
        requestId: 'req-writer',
        status: 'succeeded',
        startedAt: '2025-02-18T10:19:00.000Z',
        finishedAt: '2025-02-18T11:42:00.000Z',
      },
    ],
    attachments: [
      {
        id: 'att-writer-1',
        name: 'handoff-runway-draft.md',
        kind: 'document',
        sizeLabel: '6 KB',
      },
    ],
  },
  {
    id: 'req-editor',
    title: 'Review the draft, then post the approved article',
    body: 'Review the handoff article for clarity, useful specificity, and unsupported claims. Leave any edits as comments. Once the draft is approved, prepare the final editorial package for the owner to post manually.',
    status: 'running',
    assignee: 'editor',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T11:48:00.000Z',
    comments: [
      {
        id: 'c-editor-1',
        author: 'Mara Chen',
        body: 'Please check that the sample handoff works for a blocked item as well as a routine one.',
        createdAt: '2025-02-18T12:02:00.000Z',
      },
    ],
    runs: [
      {
        id: 'run-editor-1',
        requestId: 'req-editor',
        status: 'running',
        startedAt: '2025-02-18T12:11:00.000Z',
        finishedAt: null,
      },
    ],
    attachments: [
      {
        id: 'att-editor-1',
        name: 'editorial-checklist.txt',
        kind: 'document',
        sizeLabel: '2 KB',
      },
    ],
  },
  {
    id: 'req-social',
    title: 'Adapt the guide into a social thread',
    body: 'After editorial review, create a short social thread that makes the handoff template easy to remember. No publishing; return copy for a person to review and post.',
    status: 'todo',
    assignee: 'social',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T11:55:00.000Z',
    comments: [],
    runs: [],
    attachments: [],
  },
  {
    id: 'req-summary',
    title: 'Write a five-line internal summary',
    body: 'Summarize the article, its intended reader, and the most useful behavior change for the team. Keep it short enough for an internal update.',
    status: 'todo',
    assignee: 'default',
    tenant: 'content-pipeline',
    createdAt: '2025-02-18T12:01:00.000Z',
    comments: [],
    runs: [],
    attachments: [],
  },
  {
    id: 'req-blocked',
    title: 'Verify the customer quote permissions',
    body: 'The draft references a customer quote from an interview. Confirm that the quote can be used and identify the approved attribution. Work is paused until the owner confirms permissions.',
    status: 'blocked',
    assignee: 'default',
    tenant: 'editorial-ops',
    createdAt: '2025-02-17T16:20:00.000Z',
    comments: [
      {
        id: 'c-blocked-1',
        author: 'Mara Chen',
        body: 'Waiting on the interview owner. Do not include the quote until confirmed.',
        createdAt: '2025-02-18T08:15:00.000Z',
      },
    ],
    runs: [
      {
        id: 'run-blocked-1',
        requestId: 'req-blocked',
        status: 'failed',
        startedAt: '2025-02-17T16:40:00.000Z',
        finishedAt: '2025-02-17T16:42:00.000Z',
      },
    ],
    attachments: [
      {
        id: 'att-blocked-1',
        name: 'quote-context.txt',
        kind: 'document',
        sizeLabel: '1 KB',
      },
    ],
  },
  {
    id: 'req-triage',
    title: 'Explore a monthly field-notes series',
    body: 'Collect the initial idea, identify what would make this series distinct, and suggest a small first installment to test the format.',
    status: 'triage',
    assignee: 'default',
    tenant: 'editorial-ops',
    createdAt: '2025-02-18T13:04:00.000Z',
    comments: [],
    runs: [],
    attachments: [],
  },
];

const outputs: HermesOutput[] = [
  {
    id: 'out-runway',
    title: 'Leave the next person a runway',
    producingAgent: 'writer',
    requestId: 'req-writer',
    status: 'draft',
    preview:
      'A good handoff does more than announce that work moved. It gives the next person a runway: enough context to understand what changed, enough confidence to know what is solid, and one clear first step.\\n\\nTry this: “The signup review is ready. I checked the mobile flow and the copy is final. The open question is pricing language; please confirm with Jo before sending the test.”',
    available: true,
    kind: 'text',
    contentType: 'text/plain',
    size: null,
    createdAt: '2025-02-18T11:42:00.000Z',
  },
  {
    id: 'out-field-notes',
    title: 'A field note on work that waits',
    producingAgent: 'default',
    requestId: 'req-triage',
    status: 'draft',
    preview:
      'When work has to wait, make the wait legible. Name what is blocked, who or what can unblock it, and the last safe thing someone can do in the meantime. A queue becomes easier to trust when “waiting” is a real state with a next move.',
    available: true,
    kind: 'text',
    contentType: 'text/plain',
    size: null,
    createdAt: '2025-02-18T13:04:00.000Z',
  },
  {
    id: 'out-missing-note',
    title: 'The margin note that wandered off',
    producingAgent: 'writer',
    requestId: 'req-writer',
    status: 'draft',
    preview: '',
    available: false,
    kind: 'file',
    contentType: 'text/markdown',
    size: 2048,
    createdAt: '2025-02-18T11:40:00.000Z',
  },
  {
    id: 'log:run-writer-1',
    title: 'Writer execution log',
    producingAgent: 'writer',
    requestId: 'req-writer',
    status: 'ready',
    preview: 'Run started · draft completed · handoff note recorded.',
    available: true,
    kind: 'log',
    contentType: 'text/plain',
    size: null,
    createdAt: '2025-02-18T11:42:00.000Z',
  },
];

export class MockAdapter implements HermesAdapter, HermesDemoActions {
  private connected = false;

  async connect(): Promise<void> {
    this.connected = true;
  }
  async disconnect(): Promise<void> {
    this.connected = false;
  }
  async getEnvironment(): Promise<HermesEnvironment> {
    return {
      deployment: 'desktop',
      gateway: 'running',
      dispatcher: 'active',
      connection: this.connected ? 'cached' : 'offline',
      isLive: false,
      identityState: 'unverified',
      bridgeIdentity: null,
      environmentName: 'Demo',
    };
  }
  async getCapabilities(): Promise<HermesCapabilities> {
    return structuredClone(capabilities);
  }
  async getPushPublicKey(): Promise<string | null> {
    return null;
  }
  async subscribePush(_subscription: {
    endpoint: string;
    keys: { p256dh: string; auth: string };
  }): Promise<void> {}
  async unsubscribePush(_endpoint: string): Promise<void> {}
  async getHealth(): Promise<HermesHealth> {
    return {
      state: this.connected ? 'healthy' : 'offline',
      checkedAt: now,
      detail: 'Demo data only. No agent connection is used.',
      simulated: true,
    };
  }
  async listRequests(): Promise<HermesRequest[]> {
    return structuredClone(requests);
  }
  async getRequest(id: string): Promise<HermesRequest | null> {
    return structuredClone(
      requests.find((request) => request.id === id) ?? null,
    );
  }
  async listAgents(): Promise<HermesAgent[]> {
    return structuredClone(
      agents.map((agent) => {
        const assigned = requests.filter(
          (request) => request.assignee === agent.name,
        );
        const runs = assigned.flatMap((request) => request.runs);
        const lastActive =
          [
            ...runs.map((run) => run.finishedAt ?? run.startedAt),
            ...assigned.map((request) => request.createdAt),
          ]
            .filter(Boolean)
            .sort()
            .at(-1) ?? null;
        const latestRun = [...runs].sort(
          (left, right) =>
            Date.parse(right.finishedAt ?? right.startedAt) -
            Date.parse(left.finishedAt ?? left.startedAt),
        )[0];
        const recentRequest = latestRun
          ? assigned.find((request) => request.id === latestRun.requestId)
          : undefined;
        const agentState = runs.some((run) => run.status === 'running')
          ? 'working'
          : recentRequest?.status === 'blocked'
            ? 'blocked'
            : latestRun
              ? 'idle'
              : undefined;
        const latestRunActivity = latestRun?.finishedAt ?? latestRun?.startedAt;
        return {
          ...agent,
          runCount: runs.length,
          doneCount: assigned.filter((request) => request.status === 'done')
            .length,
          failedCount: runs.filter((run) => run.status === 'failed').length,
          lastActive,
          ...(agentState ? { agentState } : {}),
          ...(recentRequest
            ? {
                recentTask: {
                  id: recentRequest.id,
                  status: recentRequest.status,
                },
              }
            : {}),
          ...(agentState === 'idle' && latestRunActivity === lastActive
            ? { idleSince: lastActive }
            : {}),
        };
      }),
    );
  }
  async listRuns(requestId: string): Promise<HermesRun[]> {
    return structuredClone(
      requests.find((request) => request.id === requestId)?.runs ?? [],
    );
  }
  async getTaskDetail(id: string): Promise<HermesTaskDetail | null> {
    const request = requests.find((item) => item.id === id);
    if (!request) return null;
    const relations: Record<string, { parents: string[]; children: string[] }> =
      {
        'req-root': {
          parents: [],
          children: [
            'req-strategy',
            'req-writer',
            'req-editor',
            'req-social',
            'req-summary',
          ],
        },
        'req-strategy': { parents: ['req-root'], children: ['req-writer'] },
        'req-writer': { parents: ['req-strategy'], children: ['req-editor'] },
        'req-editor': {
          parents: ['req-writer'],
          children: ['req-social', 'req-summary'],
        },
        'req-social': { parents: ['req-editor'], children: [] },
        'req-summary': { parents: ['req-editor'], children: [] },
        'req-blocked': { parents: [], children: [] },
        'req-triage': { parents: [], children: [] },
      };
    const output = outputs.find((item) => item.requestId === id);
    return structuredClone({
      request,
      parents: relations[id]?.parents ?? [],
      children: relations[id]?.children ?? [],
      result:
        output?.preview ??
        (request.status === 'done'
          ? (request.comments.at(-1)?.body ?? null)
          : null),
      failureInfo:
        request.status === 'blocked'
          ? 'Waiting for confirmation before this task can continue.'
          : null,
      blockReason: null,
      taskFields: [],
      commentCount: request.comments.length,
      runCount: request.runs.length,
    });
  }
  async listTaskEvents(
    requestId: string,
    options: HermesTaskEventOptions = {},
  ): Promise<HermesTaskEventPage> {
    const request = requests.find((item) => item.id === requestId);
    if (!request) return { events: [], nextBefore: null };
    const events: HermesTaskEvent[] = [
      {
        id: `${requestId}-created`,
        taskId: requestId,
        type: 'created',
        actor: request.assignee,
        message: `Task added. Current status: ${taskStatusLabel(request.status)}.`,
        createdAt: request.createdAt,
      },
      ...request.comments.map((comment) => ({
        id: comment.id,
        taskId: requestId,
        type: 'comment',
        actor: comment.author,
        message: comment.body,
        createdAt: comment.createdAt,
      })),
      ...request.runs.flatMap((run) => [
        {
          id: `${run.id}-started`,
          taskId: requestId,
          type: 'run_started',
          actor: request.assignee,
          message: `Run ${run.id} started.`,
          createdAt: run.startedAt,
        },
        ...(run.finishedAt
          ? [
              {
                id: `${run.id}-finished`,
                taskId: requestId,
                type: 'run_finished',
                actor: request.assignee,
                message: `Run ${run.id} ${run.status}.`,
                createdAt: run.finishedAt,
              },
            ]
          : []),
      ]),
    ].sort((left, right) => right.createdAt.localeCompare(left.createdAt));
    const limit = Math.max(1, Math.min(200, options.limit ?? 50));
    const beforeIndex = options.before
      ? events.findIndex((event) => event.id === options.before)
      : -1;
    const candidates =
      beforeIndex >= 0 ? events.slice(beforeIndex + 1) : events;
    const page = candidates.slice(0, limit);
    return {
      events: structuredClone(page),
      nextBefore:
        candidates.length > page.length ? (page.at(-1)?.id ?? null) : null,
    };
  }
  async listBoardEvents(
    options: { limit?: number; before?: string } = {},
  ): Promise<{
    events: HermesBoardEvent[];
    nextBefore: string | null;
  }> {
    const seeds: Array<Omit<HermesBoardEvent, 'taskTitle' | 'taskStatus'>> = [
      {
        id: '110',
        taskId: 'req-strategy',
        type: 'completed',
        actor: 'strategist',
        message: 'Editorial direction completed.',
        createdAt: '2025-02-18T14:15:00.000Z',
        payloadText: '',
      },
      {
        id: '109',
        taskId: 'req-blocked',
        type: 'crashed',
        actor: 'default',
        message: 'Work stopped unexpectedly while checking permissions.',
        createdAt: '2025-02-18T14:12:00.000Z',
        payloadText: '',
      },
      {
        id: '108',
        taskId: 'req-blocked',
        type: 'blocked',
        actor: 'default',
        message: 'Waiting on quote permission.',
        createdAt: '2025-02-18T14:10:00.000Z',
        payloadText: '',
      },
      {
        id: '107',
        taskId: 'req-blocked',
        type: 'blocked',
        actor: 'default',
        message: 'Please confirm how the quote should be credited.',
        createdAt: '2025-02-18T14:08:00.000Z',
        payloadText: 'review-required: quote attribution',
      },
      {
        id: '106',
        taskId: 'req-editor',
        type: 'heartbeat',
        actor: 'editor',
        message: 'Worker heartbeat received.',
        createdAt: '2025-02-18T14:06:00.000Z',
        payloadText: '',
      },
      {
        id: '105',
        taskId: 'req-social',
        type: 'rate_limited',
        actor: 'social',
        message: 'Worker was rate limited.',
        createdAt: '2025-02-18T14:04:00.000Z',
        payloadText: '',
      },
    ];
    const allEvents = seeds
      .map((seed): HermesBoardEvent => {
        const request = requests.find((item) => item.id === seed.taskId);
        return {
          ...seed,
          taskTitle: request?.title ?? seed.taskId,
          taskStatus: request?.status ?? '',
        };
      })
      .sort((left, right) => right.createdAt.localeCompare(left.createdAt));
    const requestedLimit = options.limit;
    const limit =
      typeof requestedLimit === 'number' && Number.isFinite(requestedLimit)
        ? Math.max(1, Math.min(200, Math.floor(requestedLimit)))
        : 50;
    const beforeIndex = options.before
      ? allEvents.findIndex((event) => event.id === options.before)
      : -1;
    const candidates =
      beforeIndex >= 0 ? allEvents.slice(beforeIndex + 1) : allEvents;
    const page = candidates.slice(0, limit);
    return {
      events: structuredClone(page),
      nextBefore:
        candidates.length > page.length ? (page.at(-1)?.id ?? null) : null,
    };
  }
  async listTaskComments(requestId: string): Promise<HermesComment[]> {
    return structuredClone(
      requests.find((request) => request.id === requestId)?.comments ?? [],
    );
  }
  async listOutputs(): Promise<HermesOutput[]> {
    return structuredClone(outputs);
  }
  async listTaskOutputs(requestId: string): Promise<HermesOutput[] | null> {
    if (!requests.some((request) => request.id === requestId)) return null;
    return structuredClone(
      outputs.filter((output) => output.requestId === requestId),
    );
  }
  async getOutputContent(
    requestId: string,
    outputId: string,
  ): Promise<HermesOutputContent> {
    const output = outputs.find(
      (item) => item.requestId === requestId && item.id === outputId,
    );
    if (!output) throw new Error('This document isn’t in the Demo data.');
    if (!output.available) {
      return {
        content: null,
        preview: null,
        truncated: false,
        previewTruncated: false,
        metadataOnly: false,
        missing: true,
      };
    }
    return {
      content: output.preview,
      preview: output.preview,
      truncated: false,
      previewTruncated: false,
      metadataOnly: false,
      missing: false,
    };
  }

  async createRequest(input: {
    title: string;
    body: string;
  }): Promise<HermesRequest> {
    const request: HermesRequest = {
      id: `req-${Date.now().toString(36)}`,
      title: input.title.trim(),
      body: input.body.trim(),
      status: 'triage',
      assignee: 'default',
      tenant: 'editorial-ops',
      comments: [],
      runs: [],
      attachments: [],
      createdAt: new Date().toISOString(),
    };
    requests.unshift(request);
    return structuredClone(request);
  }
  async addComment(requestId: string, body: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (!request) throw new Error('This task isn’t in the Demo data.');
    const comment: HermesComment = {
      id: `comment-${Date.now().toString(36)}`,
      author: 'Mara Chen',
      body: body.trim(),
      createdAt: new Date().toISOString(),
    };
    request.comments.push(comment);
  }
  async reassignRequest(requestId: string, agentName: string): Promise<void> {
    const request = requests.find((item) => item.id === requestId);
    if (!request) throw new Error('This task isn’t in the Demo data.');
    request.assignee = agentName;
    agents.forEach((agent) => {
      if (agent.currentRequestId === requestId) {
        agent.currentRequestId = null;
        agent.availability = 'available';
      }
      if (agent.name === agentName && request.status === 'running') {
        agent.currentRequestId = requestId;
        agent.availability = 'busy';
      }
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
