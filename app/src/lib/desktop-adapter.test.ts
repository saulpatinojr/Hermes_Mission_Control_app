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

type FetchHandler = (url: string) => Promise<Response>;

let storage: MemoryStorage;

function jsonResponse(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

function stubFetch(handler: FetchHandler) {
  const fetchMock = vi.fn(async (input: RequestInfo | URL) => handler(String(input)));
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

  it('keeps unsupported Desktop write and execution capabilities disabled', async () => {
    const capabilities = await createAdapter().getCapabilities();

    expect(capabilities).toEqual({
      requests: { read: true, create: false, comment: false, reassign: false, block: false, complete: false },
      agents: { list: true, status: true, activity: true },
      execution: { history: false, cancel: false, events: false },
      outputs: { list: false, preview: false, approve: false },
    });
  });
});
