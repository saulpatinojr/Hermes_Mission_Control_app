import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { DesktopAdapter } from './desktop-adapter';

const bridgeUrl = 'https://hermes.tailnet-abc.ts.net';

class MemoryStorage implements Storage {
  private readonly values = new Map<string, string>();

  get length(): number { return this.values.size; }

  clear(): void { this.values.clear(); }
  getItem(key: string): string | null { return this.values.get(key) ?? null; }
  key(index: number): string | null { return [...this.values.keys()][index] ?? null; }
  removeItem(key: string): void { this.values.delete(key); }
  setItem(key: string, value: string): void { this.values.set(key, String(value)); }
}

type FetchHandler = (url: string, init?: RequestInit) => Promise<Response>;

let storage: MemoryStorage;

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function stubFetch(handler: FetchHandler) {
  const fetchMock = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => handler(String(input), init));
  vi.stubGlobal('fetch', fetchMock);
  return fetchMock;
}

function stubFetchSequence(responses: Array<Response | Error>) {
  const queued = [...responses];
  return stubFetch(async () => {
    const response = queued.shift();
    if (!response) throw new Error('The test did not provide another fetch response.');
    if (response instanceof Error) throw response;
    return response;
  });
}

function setAdapterWindow(): void {
  vi.stubGlobal('window', {
    localStorage: storage,
    setTimeout: globalThis.setTimeout.bind(globalThis),
    clearTimeout: globalThis.clearTimeout.bind(globalThis),
  });
}

function createAdapter(url = bridgeUrl): DesktopAdapter {
  return new DesktopAdapter({ bridgeUrl: url, token: 'test-bridge-token' });
}

const oneTaskBoard = {
  tasks: [{
    id: 'req-1',
    title: 'Review the draft',
    status: 'todo',
    assignee: 'editor',
    tenant: 'content-pipeline',
    createdAt: '2026-12-08T10:00:00.000Z',
  }],
};

beforeEach(() => {
  storage = new MemoryStorage();
  setAdapterWindow();
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('DesktopAdapter bridge URL handling', () => {
  it.each([
    ['without a trailing slash', ` ${bridgeUrl} `],
    ['with a trailing slash', `  ${bridgeUrl}/  `],
  ])('normalizes a valid HTTPS bridge URL %s', async (_label, url) => {
    const fetchMock = stubFetch(async () => jsonResponse({ tasks: [] }));
    const adapter = createAdapter(url);

    await adapter.listRequests();

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/board`);
  });

  it.each([
    ['empty input', ''],
    ['non-URL text', 'not a URL'],
    ['remote HTTP URL', 'http://hermes.tailnet-abc.ts.net'],
    ['embedded credentials', 'https://operator:password@hermes.tailnet-abc.ts.net'],
    ['token query parameter', `${bridgeUrl}/?token=test-token`],
  ])('rejects %s before making a bridge request', async (_label, url) => {
    const fetchMock = stubFetch(async () => jsonResponse(oneTaskBoard));
    const adapter = createAdapter(url);

    await expect(adapter.listRequests()).resolves.toEqual([]);
    expect(fetchMock).not.toHaveBeenCalled();
    await expect(adapter.getEnvironment()).resolves.toMatchObject({ connection: 'offline' });
  });

  it.each([
    ['localhost', 'http://localhost:8791/?view=board', 'http://localhost:8791/api/board'],
    ['IPv4 loopback', 'http://127.0.0.1:8791/?view=board', 'http://127.0.0.1:8791/api/board'],
    ['IPv6 loopback', 'http://[::1]:8791/?view=board', 'http://[::1]:8791/api/board'],
  ])('accepts HTTP on %s and removes non-token query parameters', async (_label, url, expectedUrl) => {
    const fetchMock = stubFetch(async () => jsonResponse({ tasks: [] }));
    const adapter = createAdapter(url);

    await adapter.listRequests();

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(expectedUrl);
  });
});

describe('DesktopAdapter board parsing', () => {
  it('flattens status columns and maps tasks without requiring counts', async () => {
    const fetchMock = stubFetch(async () => jsonResponse({
      columns: [
        {
          status: 'todo',
          tasks: [{
            id: 'req-todo',
            title: 'Draft the brief',
            body: 'Write a concise brief.',
            assignee: { profile: { name: 'writer', role: 'Writer' } },
            tenant: 'content-pipeline',
            createdAt: '2026-12-08T10:00:00.000Z',
          }],
        },
        {
          status: 'running',
          items: [{
            id: 'req-running',
            title: 'Review the brief',
            assignee: { name: 'editor' },
            tenant: 'content-pipeline',
            created_at: '2026-12-08T11:00:00.000Z',
          }],
        },
      ],
    }));
    const adapter = createAdapter();

    const requests = await adapter.listRequests();

    expect(requests).toHaveLength(2);
    expect(requests.map(({ status }) => status)).toEqual(['todo', 'running']);
    expect(requests[0]).toMatchObject({
      id: 'req-todo',
      title: 'Draft the brief',
      body: 'Write a concise brief.',
      assignee: 'writer',
      tenant: 'content-pipeline',
    });
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/board`);
  });

  it.each([
    ['null response', null],
    ['wrong task-list type', { tasks: 'not-an-array' }],
    ['non-object task entry', { tasks: [{ id: 'req-1' }, 42] }],
    ['wrong columns type', { columns: 'not-an-array-or-object' }],
  ])('returns offline state safely for a malformed %s', async (_label, payload) => {
    stubFetch(async () => jsonResponse(payload));
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toEqual([]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
      isLive: false,
    });
  });

  it('rejects unknown task statuses without exposing partial board data', async () => {
    stubFetch(async () => jsonResponse({
      tasks: [{ id: 'req-unknown', title: 'Unexpected', status: 'in-progress' }],
    }));
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toEqual([]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({ connection: 'offline' });
  });
});

describe('DesktopAdapter connection states and capabilities', () => {
  it('reports LIVE after a successful board fetch', async () => {
    stubFetch(async () => jsonResponse(oneTaskBoard));
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toHaveLength(1);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'live',
      isLive: true,
      fetchedAt: expect.any(String),
    });
  });

  it('reports CACHED after a refresh fails when a saved board exists', async () => {
    stubFetchSequence([
      jsonResponse(oneTaskBoard),
      new TypeError('simulated network failure'),
    ]);
    const adapter = createAdapter();

    await adapter.listRequests();
    await expect(adapter.getEnvironment()).resolves.toMatchObject({ connection: 'live' });

    await expect(adapter.listRequests()).resolves.toMatchObject([
      expect.objectContaining({ id: 'req-1', title: 'Review the draft' }),
    ]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'cached',
      isLive: false,
      fetchedAt: expect.any(String),
    });
  });

  it('reports OFFLINE after a refresh fails with no cached board', async () => {
    stubFetch(async () => { throw new TypeError('simulated network failure'); });
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toEqual([]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
      isLive: false,
      fetchedAt: null,
    });
  });

  it('enables the supported Phase 2 writes while keeping completion and cancellation disabled', async () => {
    const capabilities = await createAdapter().getCapabilities();

    expect(capabilities).toEqual({
      requests: { read: true, create: true, comment: true, reassign: true, block: true, unblock: true, complete: false, archive: true },
      agents: { list: true, status: true, activity: true },
      execution: { history: true, cancel: false, stop: true, events: true },
      outputs: { list: false, preview: false, approve: false },
    });
  });
});

describe('DesktopAdapter task detail endpoints', () => {
  it('maps task detail fields and builds an authenticated encoded task URL', async () => {
    const fetchMock = stubFetch(async () => jsonResponse({
      ok: true,
      task: {
        id: 'task/42',
        title: 'Review the draft',
        body: 'Check clarity and evidence.',
        status: 'review',
        assignee: { profile: { name: 'editor', role: 'Editor' } },
        tenant: 'content',
        created_at: '2026-12-08T10:00:00.000Z',
        result: 'Editorial notes are ready.',
        last_failure_error: 'The example needs owner approval.',
        priority: 'high',
      },
      parents: ['parent-1'],
      children: [{ id: 'child-1' }],
      comment_count: 3,
      run_count: 2,
    }));
    const adapter = createAdapter();

    const detail = await adapter.getTaskDetail('task/42');

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/task/task%2F42`);
    expect(new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token')).toBe('test-bridge-token');
    expect(detail).toMatchObject({
      request: { id: 'task/42', title: 'Review the draft', assignee: 'editor' },
      parents: ['parent-1'],
      children: ['child-1'],
      result: 'Editorial notes are ready.',
      failureInfo: 'The example needs owner approval.',
      taskFields: [{ label: 'Priority', value: 'high' }],
      commentCount: 3,
      runCount: 2,
    });
  });

  it('maps runs, newest-first events with pagination, comments, and agent statistics', async () => {
    const responses = [
      jsonResponse({ ok: true, runs: [{
        id: 44, task_id: 'req-1', profile: 'editor', status: 'failed', outcome: 'failed',
        started_at: '2026-12-08T10:00:00.000Z', ended_at: '2026-12-08T10:05:00.000Z',
        summary: 'Review stopped.', error: 'An unsupported claim needs evidence.',
      }] }),
      jsonResponse({ ok: true, events: [{
        id: 91, task_id: 'req-1', kind: 'status_changed',
        payload: { profile: 'editor', message: 'Moved to review.' }, created_at: '2026-12-08T10:06:00.000Z',
      }], next_before: 91 }),
      jsonResponse({ ok: true, comments: [{
        id: 7, author: 'Mara Chen', body: 'Please check the first example.',
        created_at: '2026-12-08T09:30:00.000Z',
      }] }),
      jsonResponse({ ok: true, agents: [{
        profile: { name: 'editor', role: 'Editorial review', description: 'Checks drafts.' },
        runs: 12, done: 9, failed: 1, last_active: '2026-12-08T10:06:00.000Z',
      }] }),
    ];
    const fetchMock = stubFetch(async () => responses.shift() ?? jsonResponse({}));
    const adapter = createAdapter();

    const [runs, events, comments, agents] = await Promise.all([
      adapter.listRuns('req-1'),
      adapter.listTaskEvents('req-1', { limit: 20, before: 'older event' }),
      adapter.listTaskComments('req-1'),
      adapter.listAgents(),
    ]);

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/task/req-1/runs`);
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(`${bridgeUrl}/api/task/req-1/events?limit=20&before=older+event`);
    expect(String(fetchMock.mock.calls[2]?.[0])).toBe(`${bridgeUrl}/api/task/req-1/comments`);
    expect(String(fetchMock.mock.calls[3]?.[0])).toBe(`${bridgeUrl}/api/agents`);
    expect(fetchMock.mock.calls.every(([, init]) => new Headers(init?.headers).get('X-Bridge-Token') === 'test-bridge-token')).toBe(true);
    expect(runs).toEqual([{
      id: '44', requestId: 'req-1', status: 'failed', profile: 'editor',
      startedAt: '2026-12-08T10:00:00.000Z', finishedAt: '2026-12-08T10:05:00.000Z',
      summary: 'Review stopped.', error: 'An unsupported claim needs evidence.',
    }]);
    expect(events).toMatchObject({
      events: [{ id: '91', taskId: 'req-1', type: 'status_changed', actor: 'editor', message: 'Moved to review.' }],
      nextBefore: '91',
    });
    expect(comments).toEqual([{
      id: '7', author: 'Mara Chen', body: 'Please check the first example.',
      createdAt: '2026-12-08T09:30:00.000Z',
    }]);
    expect(agents).toMatchObject([{
      name: 'editor', role: 'Editorial review', description: 'Checks drafts.',
      runCount: 12, doneCount: 9, failedCount: 1, lastActive: '2026-12-08T10:06:00.000Z',
    }]);
  });

  it('returns null for a missing task and preserves HTTP 401/404 errors on collection endpoints', async () => {
    const fetchMock = stubFetch(async (url) => jsonResponse({ ok: false }, url.endsWith('/api/agents') ? 401 : 404));
    const adapter = createAdapter();

    await expect(adapter.getTaskDetail('missing')).resolves.toBeNull();
    await expect(adapter.listRuns('missing')).rejects.toMatchObject({ status: 404, message: 'Bridge returned HTTP 404.' });
    await expect(adapter.listAgents()).rejects.toMatchObject({ status: 401, message: 'Bridge returned HTTP 401.' });
    expect(fetchMock).toHaveBeenCalledTimes(3);
  });
});

describe('DesktopAdapter Phase 2 write methods', () => {
  it('sends authenticated POST requests with the designed bodies and required idempotency key', async () => {
    const responses = [
      jsonResponse({ ok: true, task_id: 84 }),
      jsonResponse({ ok: true }),
      jsonResponse({ ok: true }),
      jsonResponse({ ok: true }),
      jsonResponse({ ok: true }),
      jsonResponse({ ok: true }),
    ];
    const fetchMock = stubFetch(async () => responses.shift() ?? jsonResponse({ ok: true }));
    const adapter = createAdapter();

    await expect(adapter.createTask({
      title: '  Create an editorial checklist  ',
      assignee: ' editor ',
      tenant: ' content ',
      idempotencyKey: ' submission-key-1 ',
    })).resolves.toBe('84');
    await adapter.comment('task-1', ' Leave a note ', ' Mission Control ');
    await adapter.block('task-1', ' Wait for review ');
    await adapter.unblock('task-1');
    await adapter.assign('task-1', 'writer');
    await adapter.archive('task-1');

    expect(fetchMock).toHaveBeenCalledTimes(6);
    for (const [, init] of fetchMock.mock.calls) {
      expect(init?.method).toBe('POST');
      expect(new Headers(init?.headers).get('X-Bridge-Token')).toBe('test-bridge-token');
    }
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/tasks`);
    expect(JSON.parse(String(fetchMock.mock.calls[0]?.[1]?.body))).toEqual({
      title: 'Create an editorial checklist',
      assignee: 'editor',
      tenant: 'content',
      idempotency_key: 'submission-key-1',
    });
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-1/comment`);
    expect(JSON.parse(String(fetchMock.mock.calls[1]?.[1]?.body))).toEqual({ text: 'Leave a note', author: 'Mission Control' });
    expect(String(fetchMock.mock.calls[2]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-1/block`);
    expect(JSON.parse(String(fetchMock.mock.calls[2]?.[1]?.body))).toEqual({ reason: 'Wait for review' });
    expect(String(fetchMock.mock.calls[3]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-1/unblock`);
    expect(fetchMock.mock.calls[3]?.[1]?.body).toBeUndefined();
    expect(String(fetchMock.mock.calls[4]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-1/assign`);
    expect(JSON.parse(String(fetchMock.mock.calls[4]?.[1]?.body))).toEqual({ assignee: 'writer' });
    expect(String(fetchMock.mock.calls[5]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-1/archive`);
    expect(fetchMock.mock.calls[5]?.[1]?.body).toBeUndefined();
  });

  it('rejects task creation without an idempotency key before making a request', async () => {
    const fetchMock = stubFetch(async () => jsonResponse({ ok: true, task_id: 'task-1' }));

    await expect(createAdapter().createTask({
      title: 'Create a task',
      assignee: 'writer',
      idempotencyKey: '   ',
    })).rejects.toThrow('An idempotency key is required for task creation.');
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('posts Stop without a body and maps termination method and final status evidence', async () => {
    const fetchMock = stubFetch(async () => jsonResponse({
      ok: true,
      evidence: {
        termination_method: 'reclaim_then_block',
        final_status: 'blocked',
      },
    }));

    const evidence = await createAdapter().stop('task-42');

    expect(evidence).toEqual({
      terminationMethod: 'reclaim_then_block',
      finalStatus: 'blocked',
    });
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/tasks/task-42/stop`);
    expect(fetchMock.mock.calls[0]?.[1]?.method).toBe('POST');
    expect(fetchMock.mock.calls[0]?.[1]?.body).toBeUndefined();
    expect(new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token')).toBe('test-bridge-token');
  });

  const writeMethods: Array<{ name: string; invoke: (adapter: DesktopAdapter) => Promise<unknown> }> = [
    { name: 'createTask', invoke: (adapter) => adapter.createTask({ title: 'Task', assignee: 'writer', idempotencyKey: 'retry-key' }) },
    { name: 'comment', invoke: (adapter) => adapter.comment('task-1', 'Note', 'Mission Control') },
    { name: 'block', invoke: (adapter) => adapter.block('task-1', 'Hold') },
    { name: 'unblock', invoke: (adapter) => adapter.unblock('task-1') },
    { name: 'stop', invoke: (adapter) => adapter.stop('task-1') },
    { name: 'assign', invoke: (adapter) => adapter.assign('task-1', 'writer') },
    { name: 'archive', invoke: (adapter) => adapter.archive('task-1') },
  ];

  it.each(writeMethods)('$name maps an HTTP error without hiding its status or bridge message', async ({ invoke }) => {
    const fetchMock = stubFetch(async () => jsonResponse({ ok: false, error: 'unauthorized' }, 401));

    await expect(invoke(createAdapter())).rejects.toMatchObject({
      name: 'BridgeHttpError',
      status: 401,
      message: 'Bridge returned HTTP 401: unauthorized',
    });
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });
});
