import { afterEach, describe, expect, it, vi } from 'vitest';
import { MockAdapter } from './mock-adapter';
import { deriveNotifications } from './notifications';

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('MockAdapter', () => {
  it('serves the sample dataset without making network requests', async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    const adapter = new MockAdapter();

    await adapter.connect();
    const [requests, agents, outputs, health, environment] = await Promise.all([
      adapter.listRequests(),
      adapter.listAgents(),
      adapter.listOutputs(),
      adapter.getHealth(),
      adapter.getEnvironment(),
    ]);

    expect(requests).toHaveLength(8);
    expect(agents.map(({ name }) => name)).toEqual([
      'strategist',
      'writer',
      'editor',
      'social',
      'default',
    ]);
    expect(outputs).toHaveLength(4);
    expect(outputs.filter((output) => output.available)).toHaveLength(3);
    expect(outputs.find((output) => !output.available)).toMatchObject({
      kind: 'file',
      available: false,
      contentType: 'text/markdown',
      createdAt: expect.any(String),
    });
    expect(environment).toMatchObject({
      identityState: 'unverified',
      bridgeIdentity: null,
      environmentName: 'Demo',
    });
    expect(await adapter.getCapabilities()).toMatchObject({
      outputs: { list: true, preview: true, approve: false },
      push: { subscribe: false },
    });
    await expect(adapter.getPushPublicKey()).resolves.toBeNull();
    await adapter.subscribePush({
      endpoint: 'https://push.example/demo',
      keys: { p256dh: 'demo-public-key', auth: 'demo-auth-value' },
    });
    await adapter.unsubscribePush('https://push.example/demo');
    expect(health).toMatchObject({ state: 'healthy', simulated: true });
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it('returns task outputs including the recorded-but-missing item and run log', async () => {
    const adapter = new MockAdapter();
    const outputs = await adapter.listTaskOutputs('req-writer');

    expect(outputs?.map(({ kind }) => kind)).toContain('log');
    expect(outputs?.find(({ available }) => !available)).toMatchObject({
      id: 'out-missing-note',
      available: false,
      kind: 'file',
    });
    expect(await adapter.listTaskOutputs('not-a-demo-task')).toBeNull();
  });

  it('provides demo task detail, paginated events, comments, and agent statistics', async () => {
    const adapter = new MockAdapter();

    const [detail, comments, agents] = await Promise.all([
      adapter.getTaskDetail('req-editor'),
      adapter.listTaskComments('req-editor'),
      adapter.listAgents(),
    ]);
    const firstPage = await adapter.listTaskEvents('req-editor', { limit: 1 });
    const nextPage = await adapter.listTaskEvents('req-editor', {
      limit: 1,
      before: firstPage.nextBefore ?? undefined,
    });

    expect(detail).toMatchObject({
      request: { id: 'req-editor', status: 'running' },
      parents: ['req-writer'],
      children: ['req-social', 'req-summary'],
      commentCount: 1,
      runCount: 1,
    });
    expect(comments).toHaveLength(1);
    expect(firstPage.events).toHaveLength(1);
    expect(firstPage.nextBefore).toBeTruthy();
    expect(nextPage.events).toHaveLength(1);
    expect(agents.find((agent) => agent.name === 'editor')).toMatchObject({
      runCount: 1,
      failedCount: 0,
      lastActive: expect.any(String),
      agentState: 'working',
      recentTask: { id: 'req-editor', status: 'running' },
    });
    expect(agents.find((agent) => agent.name === 'writer')).toMatchObject({
      agentState: 'idle',
      idleSince: '2025-02-18T11:42:00.000Z',
      recentTask: { id: 'req-writer', status: 'done' },
    });
  });

  it('keeps crashed Demo events in the feed without deriving a notification for them', async () => {
    const { events } = await new MockAdapter().listBoardEvents();
    const notifications = deriveNotifications(events);

    expect(events).toHaveLength(6);
    expect(
      notifications.map(({ class: notificationClass }) => notificationClass),
    ).toEqual(['completed', 'blocked', 'approval-required']);
    expect(notifications[0]).toMatchObject({
      taskTitle: expect.any(String),
      taskId: 'req-strategy',
    });
    expect(events.map(({ type }) => type)).toContain('heartbeat');
    expect(events.map(({ type }) => type)).toContain('rate_limited');
    expect(events.map(({ type }) => type)).toContain('crashed');
    expect(
      notifications.some(
        ({ class: notificationClass }) => notificationClass === 'failed',
      ),
    ).toBe(false);
  });
});
