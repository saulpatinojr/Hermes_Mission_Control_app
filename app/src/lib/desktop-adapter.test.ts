import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  createEnvironmentAdapter,
  DesktopAdapter,
  normalizeBaseUrl,
} from './desktop-adapter';
import type { HermesCapabilities } from './hermes-types';
import { deriveNotifications } from './notifications';

const bridgeUrl = 'https://hermes.tailnet-abc.ts.net';

class MemoryStorage implements Storage {
  private readonly values = new Map<string, string>();

  get length(): number {
    return this.values.size;
  }

  clear(): void {
    this.values.clear();
  }
  getItem(key: string): string | null {
    return this.values.get(key) ?? null;
  }
  key(index: number): string | null {
    return [...this.values.keys()][index] ?? null;
  }
  removeItem(key: string): void {
    this.values.delete(key);
  }
  setItem(key: string, value: string): void {
    this.values.set(key, String(value));
  }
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
  const fetchMock = vi.fn(
    async (input: RequestInfo | URL, init?: RequestInit) =>
      handler(String(input), init),
  );
  vi.stubGlobal('fetch', fetchMock);
  return fetchMock;
}

function stubFetchSequence(responses: Array<Response | Error>) {
  const queued = [...responses];
  return stubFetch(async () => {
    const response = queued.shift();
    if (!response)
      throw new Error('The test did not provide another fetch response.');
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

function createAdapter(
  url = bridgeUrl,
  environmentId?: string,
): DesktopAdapter {
  return new DesktopAdapter(
    { bridgeUrl: url, token: 'test-bridge-token' },
    environmentId,
  );
}

const baselineCapabilities: HermesCapabilities = {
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

const oneTaskBoard = {
  tasks: [
    {
      id: 'req-1',
      title: 'Review the draft',
      status: 'todo',
      assignee: 'editor',
      tenant: 'content-pipeline',
      createdAt: '2026-12-08T10:00:00.000Z',
    },
  ],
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
  it('gives a plain message when the connection address is not a URL', () => {
    expect(() => normalizeBaseUrl('not a URL')).toThrow(
      'Enter a valid connection address.',
    );
  });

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
    [
      'embedded credentials',
      'https://operator:password@hermes.tailnet-abc.ts.net',
    ],
    ['token query parameter', `${bridgeUrl}/?token=test-token`],
  ])('rejects %s before making a bridge request', async (_label, url) => {
    const fetchMock = stubFetch(async () => jsonResponse(oneTaskBoard));
    const adapter = createAdapter(url);

    await expect(adapter.listRequests()).resolves.toEqual([]);
    expect(fetchMock).not.toHaveBeenCalled();
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
    });
  });

  it.each([
    [
      'localhost',
      'http://localhost:8791/?view=board',
      'http://localhost:8791/api/board',
    ],
    [
      'IPv4 loopback',
      'http://127.0.0.1:8791/?view=board',
      'http://127.0.0.1:8791/api/board',
    ],
    [
      'IPv6 loopback',
      'http://[::1]:8791/?view=board',
      'http://[::1]:8791/api/board',
    ],
  ])(
    'accepts HTTP on %s and removes non-token query parameters',
    async (_label, url, expectedUrl) => {
      const fetchMock = stubFetch(async () => jsonResponse({ tasks: [] }));
      const adapter = createAdapter(url);

      await adapter.listRequests();

      expect(String(fetchMock.mock.calls[0]?.[0])).toBe(expectedUrl);
    },
  );
});

describe('DesktopAdapter board parsing', () => {
  it('flattens status columns and maps tasks without requiring counts', async () => {
    const fetchMock = stubFetch(async () =>
      jsonResponse({
        columns: [
          {
            status: 'todo',
            tasks: [
              {
                id: 'req-todo',
                title: 'Draft the brief',
                body: 'Write a concise brief.',
                assignee: { profile: { name: 'writer', role: 'Writer' } },
                tenant: 'content-pipeline',
                createdAt: '2026-12-08T10:00:00.000Z',
              },
            ],
          },
          {
            status: 'running',
            items: [
              {
                id: 'req-running',
                title: 'Review the brief',
                assignee: { name: 'editor' },
                tenant: 'content-pipeline',
                created_at: '2026-12-08T11:00:00.000Z',
              },
            ],
          },
        ],
      }),
    );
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
  ])(
    'returns offline state safely for a malformed %s',
    async (_label, payload) => {
      stubFetch(async () => jsonResponse(payload));
      const adapter = createAdapter();

      await expect(adapter.listRequests()).resolves.toEqual([]);
      await expect(adapter.getEnvironment()).resolves.toMatchObject({
        connection: 'offline',
        isLive: false,
      });
    },
  );

  it('rejects unknown task statuses without exposing partial board data', async () => {
    stubFetch(async () =>
      jsonResponse({
        tasks: [
          { id: 'req-unknown', title: 'Unexpected', status: 'in-progress' },
        ],
      }),
    );
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toEqual([]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
    });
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
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'live',
    });

    await expect(adapter.listRequests()).resolves.toMatchObject([
      expect.objectContaining({ id: 'req-1', title: 'Review the draft' }),
    ]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'cached',
      isLive: false,
      fetchedAt: expect.any(String),
    });
  });

  it('uses an environment-id cache key when one is provided', async () => {
    storage.setItem(
      'hermes.desktop.board.v1:env-cache-test',
      JSON.stringify({
        fetchedAt: '2026-12-10T10:00:00.000Z',
        requests: [
          {
            id: 'cached-request',
            title: 'Cached environment board',
            status: 'todo',
            assignee: 'writer',
            tenant: 'demo',
            body: '',
            comments: [],
            runs: [],
            attachments: [],
            createdAt: '2026-12-10T09:00:00.000Z',
          },
        ],
      }),
    );
    stubFetch(async () => {
      throw new TypeError('simulated network failure');
    });
    const adapter = createAdapter(bridgeUrl, 'env-cache-test');

    await expect(adapter.listRequests()).resolves.toMatchObject([
      expect.objectContaining({
        id: 'cached-request',
        title: 'Cached environment board',
      }),
    ]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'cached',
      fetchedAt: '2026-12-10T10:00:00.000Z',
    });
  });

  it('summarizes completed, new, removed, and other status changes after cached fallback', async () => {
    stubFetchSequence([
      jsonResponse({
        tasks: [
          {
            id: 'completed',
            title: 'Finish report',
            status: 'running',
            assignee: 'writer',
          },
          {
            id: 'status-change',
            title: 'Review draft',
            status: 'todo',
            assignee: 'editor',
          },
          {
            id: 'removed',
            title: 'Old task',
            status: 'ready',
            assignee: 'writer',
          },
        ],
      }),
      new TypeError('simulated network failure'),
      jsonResponse({
        tasks: [
          {
            id: 'completed',
            title: 'Finish report',
            status: 'done',
            assignee: 'writer',
          },
          {
            id: 'status-change',
            title: 'Review draft',
            status: 'blocked',
            assignee: 'editor',
          },
          { id: 'new', title: 'New task', status: 'todo', assignee: 'writer' },
        ],
      }),
    ]);
    const adapter = createAdapter(bridgeUrl, 'reconnect-env');

    await adapter.listRequests();
    await adapter.listRequests();
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'cached',
    });
    await adapter.listRequests();

    expect(adapter.getReconnectDelta()).toEqual({
      completed: 1,
      added: 1,
      removed: 1,
      statusChanged: 1,
    });
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'live',
    });
  });

  it('shows no reconnect delta when the fresh board is unchanged', async () => {
    const sameBoard = {
      tasks: [
        {
          id: 'same',
          title: 'Unchanged task',
          status: 'todo',
          assignee: 'writer',
        },
      ],
    };
    stubFetchSequence([
      jsonResponse(sameBoard),
      new TypeError('simulated network failure'),
      jsonResponse(sameBoard),
    ]);
    const adapter = createAdapter(bridgeUrl, 'unchanged-reconnect-env');

    await adapter.listRequests();
    await adapter.listRequests();
    await adapter.listRequests();

    expect(adapter.getReconnectDelta()).toBeNull();
  });

  it('does not label a live-to-live board refresh as an offline change', async () => {
    stubFetchSequence([
      jsonResponse({
        tasks: [
          {
            id: 'live',
            title: 'Live task',
            status: 'todo',
            assignee: 'writer',
          },
        ],
      }),
      jsonResponse({
        tasks: [
          {
            id: 'live',
            title: 'Live task',
            status: 'done',
            assignee: 'writer',
          },
        ],
      }),
    ]);
    const adapter = createAdapter(bridgeUrl, 'live-refresh-env');

    await adapter.listRequests();
    await adapter.listRequests();

    expect(adapter.getReconnectDelta()).toBeNull();
  });

  it('reports OFFLINE after a refresh fails with no cached board', async () => {
    stubFetch(async () => {
      throw new TypeError('simulated network failure');
    });
    const adapter = createAdapter();

    await expect(adapter.listRequests()).resolves.toEqual([]);
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
      isLive: false,
      fetchedAt: null,
    });
  });

  it('enables supported Desktop writes and push while keeping completion and cancellation disabled', async () => {
    const capabilities = await createAdapter().getCapabilities();

    expect(capabilities).toEqual({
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
    });
  });
});

describe('DesktopAdapter environment posture and identity', () => {
  it('uses a read-only posture for an environment without verified capabilities', async () => {
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'new-environment',
    );

    await expect(adapter.getCapabilities()).resolves.toEqual({
      requests: {
        read: true,
        create: false,
        comment: false,
        reassign: false,
        block: false,
        unblock: false,
        complete: false,
        archive: false,
      },
      agents: { list: true, status: true, activity: true },
      execution: { history: true, cancel: false, stop: false, events: true },
      outputs: { list: false, preview: false, approve: false },
      push: { subscribe: false },
    });
  });

  it('intersects verified capabilities with the bridge baseline while preserving per-device push', async () => {
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'verified-environment',
      {
        verifiedCapabilities: {
          flags: baselineCapabilities,
          verifiedAt: '2026-12-10T12:00:00.000Z',
        },
      },
    );

    await expect(adapter.getCapabilities()).resolves.toEqual(
      baselineCapabilities,
    );
  });

  it('turns off verified flags that are absent from a partial posture', async () => {
    const partialFlags: HermesCapabilities = {
      ...baselineCapabilities,
      requests: {
        ...baselineCapabilities.requests,
        comment: false,
        archive: false,
      },
      outputs: { ...baselineCapabilities.outputs, preview: false },
      push: { subscribe: false },
    };
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'partially-verified',
      {
        verifiedCapabilities: {
          flags: partialFlags,
          verifiedAt: '2026-12-10T12:00:00.000Z',
        },
      },
    );

    await expect(adapter.getCapabilities()).resolves.toEqual({
      ...baselineCapabilities,
      requests: {
        ...baselineCapabilities.requests,
        comment: false,
        archive: false,
      },
      outputs: { ...baselineCapabilities.outputs, preview: false },
      push: { subscribe: false },
    });
  });

  it('records a first-seen bridge identity and treats it as verified', async () => {
    const onIdentityRecorded = vi.fn();
    stubFetch(async () =>
      jsonResponse({
        ok: true,
        status: 'healthy',
        environment: { id: 'surface', name: 'Surface', role: 'primary' },
      }),
    );
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'surface-entry',
      { environmentName: 'Surface entry', onIdentityRecorded },
    );

    await adapter.getHealth();
    const environment = await adapter.getEnvironment();

    expect(onIdentityRecorded).toHaveBeenCalledOnce();
    expect(onIdentityRecorded).toHaveBeenCalledWith({
      id: 'surface',
      name: 'Surface',
      role: 'primary',
    });
    expect(environment).toMatchObject({
      identityState: 'verified',
      bridgeIdentity: { id: 'surface', name: 'Surface', role: 'primary' },
      environmentName: 'Surface entry',
    });
  });

  it('verifies a bridge identity when its id matches the recorded identity', async () => {
    stubFetch(async () =>
      jsonResponse({
        ok: true,
        status: 'healthy',
        environment: { id: 'surface', name: 'Surface', role: 'primary' },
      }),
    );
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'surface-entry',
      { recordedIdentity: { id: 'surface', name: 'Surface on device' } },
    );

    await adapter.getHealth();

    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      identityState: 'verified',
      bridgeIdentity: { id: 'surface', name: 'Surface', role: 'primary' },
    });
  });

  it('marks a different bridge identity as mismatched and disables writes and outputs', async () => {
    stubFetch(async () =>
      jsonResponse({
        ok: true,
        status: 'healthy',
        environment: { id: 'other-machine', name: 'Other machine' },
      }),
    );
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'surface-entry',
      {
        verifiedCapabilities: {
          flags: baselineCapabilities,
          verifiedAt: '2026-12-10T12:00:00.000Z',
        },
        recordedIdentity: { id: 'surface', name: 'Surface' },
      },
    );

    await adapter.getHealth();
    const environment = await adapter.getEnvironment();
    const effective = await adapter.getCapabilities();

    expect(environment.identityState).toBe('mismatch');
    expect(environment.detail).toContain(
      'Connection details don’t match what was saved; controls are off.',
    );
    expect(effective).toEqual({
      requests: {
        read: true,
        create: false,
        comment: false,
        reassign: false,
        block: false,
        unblock: false,
        complete: false,
        archive: false,
      },
      agents: { list: true, status: true, activity: true },
      execution: { history: true, cancel: false, stop: false, events: true },
      outputs: { list: false, preview: false, approve: false },
      push: { subscribe: false },
    });
  });

  it('keeps verified posture but reports the unverified identity when health has no environment', async () => {
    stubFetch(async () => jsonResponse({ ok: true, status: 'healthy' }));
    const adapter = new DesktopAdapter(
      { bridgeUrl, token: 'test-bridge-token' },
      'verified-environment',
      {
        environmentName: 'Surface',
        verifiedCapabilities: {
          flags: baselineCapabilities,
          verifiedAt: '2026-12-10T12:00:00.000Z',
        },
        recordedIdentity: { id: 'surface', name: 'Surface' },
      },
    );

    await adapter.getHealth();

    const environment = await adapter.getEnvironment();
    expect(environment).toMatchObject({
      identityState: 'unverified',
      bridgeIdentity: null,
      environmentName: 'Surface',
    });
    expect(environment.detail).toContain(
      'Connection details are saved on this device.',
    );
    await expect(adapter.getCapabilities()).resolves.toEqual(
      baselineCapabilities,
    );
  });

  it('creates an environment adapter with the entry posture and identity callback', async () => {
    const onIdentityRecorded = vi.fn();
    stubFetch(async () =>
      jsonResponse({
        ok: true,
        status: 'healthy',
        environment: { id: 'surface', name: 'Surface', role: 'primary' },
      }),
    );
    const adapter = createEnvironmentAdapter(
      {
        id: 'surface-entry',
        name: 'Surface environment',
        kind: 'bridge',
        bridgeUrl,
        token: 'test-bridge-token',
        verifiedCapabilities: {
          flags: baselineCapabilities,
          verifiedAt: '2026-12-10T12:00:00.000Z',
        },
      },
      { onIdentityRecorded },
    );

    await adapter.getHealth();

    expect(onIdentityRecorded).toHaveBeenCalledWith({
      id: 'surface',
      name: 'Surface',
      role: 'primary',
    });
    await expect(adapter.getEnvironment()).resolves.toMatchObject({
      environmentName: 'Surface environment',
      identityState: 'verified',
    });
  });
});

describe('DesktopAdapter push plumbing', () => {
  it.each([
    [
      'vapid_public_key field',
      { ok: true, vapid_public_key: 'vapid-public-key' },
    ],
    ['publicKey field', { publicKey: 'vapid-public-key' }],
    ['key field', { key: 'vapid-public-key' }],
    ['JSON string payload', 'vapid-public-key'],
  ])('reads the push public key from a %s', async (_label, payload) => {
    const fetchMock = stubFetch(async () => jsonResponse(payload));
    const adapter = createAdapter();

    await expect(adapter.getPushPublicKey()).resolves.toBe('vapid-public-key');

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/push/key`,
    );
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
  });

  it('accepts a raw text public key and returns null when the key is absent', async () => {
    const rawTextFetch = stubFetch(
      async () =>
        new Response('vapid-plain-text-key', {
          headers: { 'Content-Type': 'text/plain' },
        }),
    );
    await expect(createAdapter().getPushPublicKey()).resolves.toBe(
      'vapid-plain-text-key',
    );
    expect(String(rawTextFetch.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/push/key`,
    );

    stubFetch(async () => jsonResponse({ ok: true }));
    await expect(createAdapter().getPushPublicKey()).resolves.toBeNull();
  });

  it('returns null when the bridge reports push is not configured', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: false, error: 'push is not configured' }, 503),
    );

    await expect(createAdapter().getPushPublicKey()).resolves.toBeNull();
  });

  it('continues throwing for push key HTTP errors other than 503', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: false, error: 'bridge failed' }, 500),
    );

    await expect(createAdapter().getPushPublicKey()).rejects.toThrow(
      'The connection returned an error. Details: bridge failed',
    );
  });

  it('posts authenticated JSON to subscribe and unsubscribe routes', async () => {
    const fetchMock = stubFetch(async () => jsonResponse({ ok: true }));
    const adapter = createAdapter();
    const subscription = {
      endpoint: 'https://push.example/subscription/1',
      keys: { p256dh: 'public-key-material', auth: 'auth-secret-material' },
    };

    await adapter.subscribePush(subscription);
    await adapter.unsubscribePush(subscription.endpoint);

    expect(fetchMock).toHaveBeenCalledTimes(2);
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/push/subscribe`,
    );
    expect(fetchMock.mock.calls[0]?.[1]?.method).toBe('POST');
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
    expect(JSON.parse(String(fetchMock.mock.calls[0]?.[1]?.body))).toEqual(
      subscription,
    );
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(
      `${bridgeUrl}/api/push/unsubscribe`,
    );
    expect(fetchMock.mock.calls[1]?.[1]?.method).toBe('POST');
    expect(
      new Headers(fetchMock.mock.calls[1]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
    expect(JSON.parse(String(fetchMock.mock.calls[1]?.[1]?.body))).toEqual({
      endpoint: subscription.endpoint,
    });
  });
});

describe('DesktopAdapter task detail endpoints', () => {
  it('maps task detail fields and builds an authenticated encoded task URL', async () => {
    const fetchMock = stubFetch(async () =>
      jsonResponse({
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
      }),
    );
    const adapter = createAdapter();

    const detail = await adapter.getTaskDetail('task/42');

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/task/task%2F42`,
    );
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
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
      jsonResponse({
        ok: true,
        runs: [
          {
            id: 44,
            task_id: 'req-1',
            profile: 'editor',
            status: 'failed',
            outcome: 'failed',
            started_at: '2026-12-08T10:00:00.000Z',
            ended_at: '2026-12-08T10:05:00.000Z',
            summary: 'Review stopped.',
            error: 'An unsupported claim needs evidence.',
          },
        ],
      }),
      jsonResponse({
        ok: true,
        events: [
          {
            id: 91,
            task_id: 'req-1',
            kind: 'status_changed',
            payload: { profile: 'editor', message: 'Moved to review.' },
            created_at: '2026-12-08T10:06:00.000Z',
          },
        ],
        next_before: 91,
      }),
      jsonResponse({
        ok: true,
        comments: [
          {
            id: 7,
            author: 'Mara Chen',
            body: 'Please check the first example.',
            created_at: '2026-12-08T09:30:00.000Z',
          },
        ],
      }),
      jsonResponse({
        ok: true,
        agents: [
          {
            profile: {
              name: 'editor',
              role: 'Editorial review',
              description: 'Checks drafts.',
            },
            runs: 12,
            done: 9,
            failed: 1,
            last_active: '2026-12-08T10:06:00.000Z',
            state: 'blocked',
            recent_task: { id: 'req-1', status: 'blocked' },
          },
        ],
      }),
    ];
    const fetchMock = stubFetch(
      async () => responses.shift() ?? jsonResponse({}),
    );
    const adapter = createAdapter();

    const [runs, events, comments, agents] = await Promise.all([
      adapter.listRuns('req-1'),
      adapter.listTaskEvents('req-1', { limit: 20, before: 'older event' }),
      adapter.listTaskComments('req-1'),
      adapter.listAgents(),
    ]);

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/task/req-1/runs`,
    );
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(
      `${bridgeUrl}/api/task/req-1/events?limit=20&before=older+event`,
    );
    expect(String(fetchMock.mock.calls[2]?.[0])).toBe(
      `${bridgeUrl}/api/task/req-1/comments`,
    );
    expect(String(fetchMock.mock.calls[3]?.[0])).toBe(
      `${bridgeUrl}/api/agents`,
    );
    expect(
      fetchMock.mock.calls.every(
        ([, init]) =>
          new Headers(init?.headers).get('X-Bridge-Token') ===
          'test-bridge-token',
      ),
    ).toBe(true);
    expect(runs).toEqual([
      {
        id: '44',
        requestId: 'req-1',
        status: 'failed',
        profile: 'editor',
        startedAt: '2026-12-08T10:00:00.000Z',
        finishedAt: '2026-12-08T10:05:00.000Z',
        summary: 'Review stopped.',
        error: 'An unsupported claim needs evidence.',
      },
    ]);
    expect(events).toMatchObject({
      events: [
        {
          id: '91',
          taskId: 'req-1',
          type: 'status_changed',
          actor: 'editor',
          message: 'Moved to review.',
        },
      ],
      nextBefore: '91',
    });
    expect(comments).toEqual([
      {
        id: '7',
        author: 'Mara Chen',
        body: 'Please check the first example.',
        createdAt: '2026-12-08T09:30:00.000Z',
      },
    ]);
    expect(agents).toMatchObject([
      {
        name: 'editor',
        role: 'Editorial review',
        description: 'Checks drafts.',
        runCount: 12,
        doneCount: 9,
        failedCount: 1,
        lastActive: '2026-12-08T10:06:00.000Z',
        agentState: 'blocked',
        recentTask: { id: 'req-1', status: 'blocked' },
      },
    ]);
  });

  it('maps idle activity fields and leaves missing fields absent for older bridges', async () => {
    stubFetch(async () =>
      jsonResponse({
        ok: true,
        agents: [
          {
            profile: 'finished-agent',
            runs: 2,
            done: 2,
            failed: 0,
            last_active: '2026-12-08T10:06:00.000Z',
            state: 'idle',
            idle_since: '2026-12-08T10:06:00.000Z',
            recent_task: { id: 'req-finished', status: 'done' },
          },
          {
            profile: 'older-bridge-agent',
            runs: 1,
            done: 0,
            failed: 0,
            last_active: '2026-12-08T09:00:00.000Z',
          },
        ],
      }),
    );
    const agents = await createAdapter().listAgents();
    const finished = agents.find((agent) => agent.name === 'finished-agent');
    const older = agents.find((agent) => agent.name === 'older-bridge-agent');

    expect(finished).toMatchObject({
      agentState: 'idle',
      idleSince: '2026-12-08T10:06:00.000Z',
      recentTask: { id: 'req-finished', status: 'done' },
    });
    expect(older?.agentState).toBeUndefined();
    expect(older?.recentTask).toBeUndefined();
    expect(older?.idleSince).toBeUndefined();
  });

  it('returns null for a missing task and preserves HTTP 401/404 errors on collection endpoints', async () => {
    const fetchMock = stubFetch(async (url) =>
      jsonResponse({ ok: false }, url.endsWith('/api/agents') ? 401 : 404),
    );
    const adapter = createAdapter();

    await expect(adapter.getTaskDetail('missing')).resolves.toBeNull();
    await expect(adapter.listRuns('missing')).rejects.toMatchObject({
      status: 404,
      message: 'The connection returned an error.',
    });
    await expect(adapter.listAgents()).rejects.toMatchObject({
      status: 401,
      message: 'The connection returned an error.',
    });
    expect(fetchMock).toHaveBeenCalledTimes(3);
  });
});

describe('DesktopAdapter board events feed', () => {
  it('maps joined task fields and payload text, builds cursor queries, and derives only worthy notifications', async () => {
    const fetchMock = stubFetch(async () =>
      jsonResponse({
        ok: true,
        events: [
          {
            id: 91,
            task_id: 'req-review',
            type: 'blocked',
            actor: 'editor',
            message: 'Task moved to blocked.',
            payload: { reason: 'review-required: owner approval' },
            created_at: '2026-12-09T10:00:00.000Z',
            task_title: 'Approve the article',
            task_status: 'blocked',
          },
          {
            id: 90,
            task_id: 'req-complete',
            type: 'completed',
            actor: 'writer',
            message: 'Completed the article.',
            payload: 'plain payload text',
            created_at: '2026-12-09T09:59:00.000Z',
            task_title: 'Write the article',
            task_status: 'done',
          },
          {
            id: 89,
            task_id: 'req-failed',
            type: 'gave_up',
            actor: 'writer',
            message: 'The run exhausted its retries.',
            payload: null,
            created_at: '2026-12-09T09:58:00.000Z',
            task_title: 'Prepare the summary',
            task_status: 'blocked',
          },
          {
            id: 88,
            task_id: 'req-noise',
            type: 'heartbeat',
            actor: 'default',
            message: 'Heartbeat received.',
            payload: { tick: 3 },
            created_at: '2026-12-09T09:57:00.000Z',
          },
          {
            id: 87,
            task_id: 'req-noise',
            type: 'rate_limited',
            actor: 'default',
            message: 'Rate limited.',
            payload: {},
            created_at: '2026-12-09T09:56:00.000Z',
          },
          {
            id: 86,
            task_id: 'req-noise',
            type: 'claimed',
            actor: 'default',
            message: 'Worker claimed task.',
            payload: {},
            created_at: '2026-12-09T09:55:00.000Z',
          },
        ],
        next_before: 86,
      }),
    );
    const adapter = createAdapter();

    const page = await adapter.listBoardEvents({ limit: 20, before: '105' });

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/events?limit=20&before=105`,
    );
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
    expect(page.nextBefore).toBe('86');
    expect(page.events[0]).toMatchObject({
      id: '91',
      taskId: 'req-review',
      taskTitle: 'Approve the article',
      taskStatus: 'blocked',
      payloadText: '{"reason":"review-required: owner approval"}',
      message: 'Task moved to blocked.',
    });
    expect(page.events[1]?.payloadText).toBe('plain payload text');
    expect(page.events[3]).toMatchObject({
      taskTitle: 'req-noise',
      taskStatus: '',
      payloadText: '{"tick":3}',
    });
    expect(
      deriveNotifications(page.events).map(
        ({ eventId, class: notificationClass }) => [eventId, notificationClass],
      ),
    ).toEqual([
      [91, 'approval-required'],
      [90, 'completed'],
      [89, 'failed'],
    ]);
  });

  it('throws bridge errors instead of returning an empty board event feed', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: false, error: 'events unavailable' }, 503),
    );

    await expect(createAdapter().listBoardEvents()).rejects.toMatchObject({
      name: 'BridgeHttpError',
      status: 503,
      message: 'The connection returned an error. Details: events unavailable',
    });
  });
});

describe('DesktopAdapter output endpoints', () => {
  it('maps board outputs across pages and resolves run profiles with assignee fallback', async () => {
    const fileOutput = {
      id: 'art:12:0',
      task_id: 'req-done',
      run_id: 41,
      title: 'Final article',
      kind: 'file',
      content_type: 'text/markdown',
      size: 4200,
      created_at: 1796724000,
      available: false,
    };
    const textOutput = {
      id: 'sum:12',
      task_id: 'req-done',
      run_id: 42,
      title: 'Short summary',
      kind: 'text',
      content_type: 'text/plain',
      size: null,
      created_at: 1796724100,
      available: true,
    };
    const attachmentOutput = {
      id: 'att:3',
      task_id: 'req-todo',
      run_id: null,
      title: 'Source attachment',
      kind: 'attachment',
      content_type: 'application/pdf',
      size: 800,
      created_at: 1796724200,
      available: true,
    };
    const missingRunOutput = {
      id: 'art:missing-run',
      task_id: 'req-todo',
      run_id: 99,
      title: 'Recovered note',
      kind: 'text',
      content_type: 'text/plain',
      size: 120,
      created_at: 1796724300,
      available: true,
    };
    const fetchMock = stubFetch(async (url) => {
      const parsed = new URL(url);
      if (parsed.pathname === '/api/board') {
        return jsonResponse({
          tasks: [
            {
              id: 'req-done',
              title: 'Completed article',
              status: 'done',
              assignee: 'strategist',
            },
            {
              id: 'req-todo',
              title: 'Queued review',
              status: 'todo',
              assignee: 'social',
            },
          ],
        });
      }
      if (
        parsed.pathname === '/api/outputs' &&
        !parsed.searchParams.has('before')
      ) {
        return jsonResponse({
          ok: true,
          outputs: [fileOutput, textOutput],
          next_before: 'cursor:2',
        });
      }
      if (
        parsed.pathname === '/api/outputs' &&
        parsed.searchParams.get('before') === 'cursor:2'
      ) {
        return jsonResponse({
          ok: true,
          outputs: [attachmentOutput, missingRunOutput],
          next_before: null,
        });
      }
      if (parsed.pathname === '/api/task/req-done/runs') {
        return jsonResponse({
          ok: true,
          runs: [
            {
              id: 41,
              task_id: 'req-done',
              profile: 'writer',
              status: 'succeeded',
            },
            {
              id: 42,
              task_id: 'req-done',
              profile: 'editor',
              status: 'succeeded',
            },
          ],
        });
      }
      if (parsed.pathname === '/api/task/req-todo/runs')
        return jsonResponse({ ok: true, runs: [] });
      throw new Error(`Unexpected bridge request: ${url}`);
    });
    const adapter = createAdapter();
    await adapter.listRequests();

    const outputs = await adapter.listOutputs();

    expect(outputs).toHaveLength(4);
    expect(outputs).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          id: 'art:12:0',
          title: 'Final article',
          requestId: 'req-done',
          producingAgent: 'writer',
          status: 'ready',
          preview: '',
          available: false,
          kind: 'file',
          contentType: 'text/markdown',
          size: 4200,
          createdAt: '2026-12-08T10:00:00.000Z',
        }),
        expect.objectContaining({
          id: 'sum:12',
          producingAgent: 'editor',
          status: 'ready',
          available: true,
          kind: 'text',
          contentType: 'text/plain',
          size: null,
        }),
        expect.objectContaining({
          id: 'att:3',
          producingAgent: 'social',
          status: 'draft',
          available: true,
          kind: 'attachment',
          contentType: 'application/pdf',
        }),
        expect.objectContaining({
          id: 'art:missing-run',
          producingAgent: 'social',
          status: 'draft',
        }),
      ]),
    );
    const outputCalls = fetchMock.mock.calls.filter(
      ([url]) => new URL(String(url)).pathname === '/api/outputs',
    );
    expect(outputCalls).toHaveLength(2);
    expect(new URL(String(outputCalls[0]?.[0])).search).toBe('?limit=100');
    expect(new URL(String(outputCalls[1]?.[0])).search).toBe(
      '?limit=100&before=cursor%3A2',
    );
    expect(
      fetchMock.mock.calls.filter(
        ([url]) => new URL(String(url)).pathname === '/api/task/req-done/runs',
      ),
    ).toHaveLength(1);
    expect(
      fetchMock.mock.calls.filter(
        ([url]) => new URL(String(url)).pathname === '/api/task/req-todo/runs',
      ),
    ).toHaveLength(1);
    expect(
      fetchMock.mock.calls.every(
        ([, init]) =>
          new Headers(init?.headers).get('X-Bridge-Token') ===
          'test-bridge-token',
      ),
    ).toBe(true);
  });

  it('maps per-task output lists, including log items, and returns null for a missing task', async () => {
    const logOutput = {
      id: 'log:t_abc',
      task_id: 'task/7',
      run_id: null,
      title: 'Run log',
      kind: 'log',
      content_type: 'text/plain',
      size: 512,
      created_at: 1796724000,
      available: true,
    };
    const fetchMock = stubFetch(async (url) => {
      if (url.endsWith('/api/task/task%2F7/outputs'))
        return jsonResponse({ ok: true, outputs: [logOutput] });
      return jsonResponse({ ok: false, error: 'task not found' }, 404);
    });
    const adapter = createAdapter();

    const outputs = await adapter.listTaskOutputs('task/7');

    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/task/task%2F7/outputs`,
    );
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
    expect(outputs).toEqual([
      expect.objectContaining({
        id: 'log:t_abc',
        requestId: 'task/7',
        producingAgent: 'Unknown',
        kind: 'log',
        preview: '',
        status: 'draft',
      }),
    ]);
    await expect(adapter.listTaskOutputs('missing')).resolves.toBeNull();
  });

  it('encodes output ids and maps bounded text and metadata-only content', async () => {
    const fetchMock = stubFetchSequence([
      jsonResponse({
        ok: true,
        output: { id: 'art:12:0' },
        content: 'bounded content',
        preview: 'bounded preview',
        truncated: true,
        preview_truncated: true,
        metadata_only: false,
      }),
      jsonResponse({
        ok: true,
        output: { id: 'att:3' },
        content: null,
        preview: null,
        truncated: false,
        preview_truncated: false,
        metadata_only: true,
      }),
    ]);
    const adapter = createAdapter();

    await expect(
      adapter.getOutputContent('task/7', 'art:12:0'),
    ).resolves.toEqual({
      content: 'bounded content',
      preview: 'bounded preview',
      truncated: true,
      previewTruncated: true,
      metadataOnly: false,
      missing: false,
    });
    await expect(adapter.getOutputContent('task/7', 'att:3')).resolves.toEqual({
      content: null,
      preview: null,
      truncated: false,
      previewTruncated: false,
      metadataOnly: true,
      missing: false,
    });
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/task/task%2F7/outputs/art%3A12%3A0`,
    );
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
  });

  it('returns the missing-file result for HTTP 410', async () => {
    stubFetch(async () =>
      jsonResponse(
        {
          ok: false,
          error: 'recorded output file is missing',
          output: { id: 'art:12:0' },
        },
        410,
      ),
    );

    await expect(
      createAdapter().getOutputContent('req-1', 'art:12:0'),
    ).resolves.toEqual({
      content: null,
      preview: null,
      truncated: false,
      previewTruncated: false,
      metadataOnly: false,
      missing: true,
    });
  });

  it.each([403, 404, 503])(
    'throws the bridge error for content HTTP %s',
    async (status) => {
      stubFetch(async () =>
        jsonResponse({ ok: false, error: 'output access refused' }, status),
      );

      await expect(
        createAdapter().getOutputContent('req-1', 'art:12:0'),
      ).rejects.toMatchObject({
        name: 'BridgeHttpError',
        status,
        message:
          'The connection returned an error. Details: output access refused',
      });
    },
  );

  it('throws when the board-level output list fetch fails', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: false, error: 'output service unavailable' }, 503),
    );

    await expect(createAdapter().listOutputs()).rejects.toMatchObject({
      name: 'BridgeHttpError',
      status: 503,
      message:
        'The connection returned an error. Details: output service unavailable',
    });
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
    const fetchMock = stubFetch(
      async () => responses.shift() ?? jsonResponse({ ok: true }),
    );
    const adapter = createAdapter();

    await expect(
      adapter.createTask({
        title: '  Create an editorial checklist  ',
        assignee: ' editor ',
        tenant: ' content ',
        idempotencyKey: ' submission-key-1 ',
      }),
    ).resolves.toBe('84');
    await adapter.comment('task-1', ' Leave a note ', ' Mission Control ');
    await adapter.block('task-1', ' Wait for review ');
    await adapter.unblock('task-1');
    await adapter.assign('task-1', 'writer');
    await adapter.archive('task-1');

    expect(fetchMock).toHaveBeenCalledTimes(6);
    for (const [, init] of fetchMock.mock.calls) {
      expect(init?.method).toBe('POST');
      expect(new Headers(init?.headers).get('X-Bridge-Token')).toBe(
        'test-bridge-token',
      );
    }
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(`${bridgeUrl}/api/tasks`);
    expect(JSON.parse(String(fetchMock.mock.calls[0]?.[1]?.body))).toEqual({
      title: 'Create an editorial checklist',
      assignee: 'editor',
      tenant: 'content',
      idempotency_key: 'submission-key-1',
    });
    expect(String(fetchMock.mock.calls[1]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-1/comment`,
    );
    expect(JSON.parse(String(fetchMock.mock.calls[1]?.[1]?.body))).toEqual({
      text: 'Leave a note',
      author: 'Mission Control',
    });
    expect(String(fetchMock.mock.calls[2]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-1/block`,
    );
    expect(JSON.parse(String(fetchMock.mock.calls[2]?.[1]?.body))).toEqual({
      reason: 'Wait for review',
    });
    expect(String(fetchMock.mock.calls[3]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-1/unblock`,
    );
    expect(fetchMock.mock.calls[3]?.[1]?.body).toBeUndefined();
    expect(String(fetchMock.mock.calls[4]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-1/assign`,
    );
    expect(JSON.parse(String(fetchMock.mock.calls[4]?.[1]?.body))).toEqual({
      assignee: 'writer',
    });
    expect(String(fetchMock.mock.calls[5]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-1/archive`,
    );
    expect(fetchMock.mock.calls[5]?.[1]?.body).toBeUndefined();
  });

  it('rejects task creation without an idempotency key before making a request', async () => {
    const fetchMock = stubFetch(async () =>
      jsonResponse({ ok: true, task_id: 'task-1' }),
    );

    await expect(
      createAdapter().createTask({
        title: 'Create a task',
        assignee: 'writer',
        idempotencyKey: '   ',
      }),
    ).rejects.toThrow('This task couldn’t be sent safely.');
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('posts Stop without a body and maps termination method and final status evidence', async () => {
    const fetchMock = stubFetch(async () =>
      jsonResponse({
        ok: true,
        evidence: {
          termination_method: 'reclaim_then_block',
          final_status: 'blocked',
        },
      }),
    );

    const evidence = await createAdapter().stop('task-42');

    expect(evidence).toEqual({
      terminationMethod: 'reclaim_then_block',
      finalStatus: 'blocked',
    });
    expect(String(fetchMock.mock.calls[0]?.[0])).toBe(
      `${bridgeUrl}/api/tasks/task-42/stop`,
    );
    expect(fetchMock.mock.calls[0]?.[1]?.method).toBe('POST');
    expect(fetchMock.mock.calls[0]?.[1]?.body).toBeUndefined();
    expect(
      new Headers(fetchMock.mock.calls[0]?.[1]?.headers).get('X-Bridge-Token'),
    ).toBe('test-bridge-token');
  });

  const writeMethods: Array<{
    name: string;
    invoke: (adapter: DesktopAdapter) => Promise<unknown>;
  }> = [
    {
      name: 'createTask',
      invoke: (adapter) =>
        adapter.createTask({
          title: 'Task',
          assignee: 'writer',
          idempotencyKey: 'retry-key',
        }),
    },
    {
      name: 'comment',
      invoke: (adapter) => adapter.comment('task-1', 'Note', 'Mission Control'),
    },
    { name: 'block', invoke: (adapter) => adapter.block('task-1', 'Hold') },
    { name: 'unblock', invoke: (adapter) => adapter.unblock('task-1') },
    { name: 'stop', invoke: (adapter) => adapter.stop('task-1') },
    { name: 'assign', invoke: (adapter) => adapter.assign('task-1', 'writer') },
    { name: 'archive', invoke: (adapter) => adapter.archive('task-1') },
  ];

  it.each(writeMethods)(
    '$name maps an HTTP error without hiding its status or bridge message',
    async ({ invoke }) => {
      const fetchMock = stubFetch(async () =>
        jsonResponse({ ok: false, error: 'unauthorized' }, 401),
      );

      await expect(invoke(createAdapter())).rejects.toMatchObject({
        name: 'BridgeHttpError',
        status: 401,
        message: 'The connection returned an error. Details: unauthorized',
      });
      expect(fetchMock).toHaveBeenCalledTimes(1);
    },
  );
});

describe('DesktopAdapter protocol version check', () => {
  it('reports a matching version as compatible with nothing to say', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: true, protocol_version: 1, counts: {} }),
    );
    const health = await createAdapter().getHealth();
    expect(health.state).toBe('healthy');
    expect(health.protocol).toEqual({
      state: 'compatible',
      reported: 1,
      supported: 1,
      notice: null,
    });
  });

  it('keeps an unversioned connection working and says it is older', async () => {
    stubFetch(async () => jsonResponse({ ok: true, counts: {} }));
    const health = await createAdapter().getHealth();
    expect(health.state).toBe('healthy');
    expect(health.protocol?.state).toBe('connection-older');
    expect(health.protocol?.reported).toBeNull();
    expect(health.protocol?.notice).toMatch(/older software/);
  });

  it('keeps a newer connection working and says to update the app', async () => {
    stubFetch(async () =>
      jsonResponse({ ok: true, protocol_version: 2, counts: {} }),
    );
    const health = await createAdapter().getHealth();
    expect(health.state).toBe('healthy');
    expect(health.protocol?.state).toBe('connection-newer');
    expect(health.protocol?.reported).toBe(2);
    expect(health.protocol?.notice).toMatch(/Update the app/);
  });

  it('says nothing about the version when the check gets no answer', async () => {
    const adapter = createAdapter();
    stubFetch(async () =>
      jsonResponse({ ok: true, protocol_version: 2, counts: {} }),
    );
    expect((await adapter.getHealth()).protocol?.state).toBe(
      'connection-newer',
    );
    stubFetch(async () => {
      throw new TypeError('network down');
    });
    const failed = await adapter.getHealth();
    expect(failed.state).not.toBe('healthy');
    expect(failed.protocol).toBeUndefined();
  });
});
