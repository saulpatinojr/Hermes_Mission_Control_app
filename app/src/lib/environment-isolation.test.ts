import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { Router } from 'wouter';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { SettingsPage } from '../App';
import type { EnvironmentEntry, EnvironmentRegistry } from './environments';
import {
  removeEnvironment,
  setActiveEnvironment,
  sourceAfterEnvironmentRemoval,
} from './environments';
import {
  DesktopAdapter,
  readDesktopBoardCacheFetchedAt,
} from './desktop-adapter';
import {
  countUnread,
  readSeenEventCursor,
  writeSeenEventCursor,
} from './notifications';
import type {
  HermesCapabilities,
  HermesEnvironment,
  HermesHealth,
} from './hermes-types';

const BASELINE: HermesCapabilities = {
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

const BOARD_CACHE_PREFIX = 'hermes.desktop.board.v1:';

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

let storage: MemoryStorage;

function entry(id: string, name: string, verified: boolean): EnvironmentEntry {
  return {
    id,
    name,
    kind: 'bridge',
    bridgeUrl: `https://${id}.example.ts.net`,
    token: `token-${id}`,
    ...(verified
      ? {
          verifiedCapabilities: {
            flags: BASELINE,
            verifiedAt: '2026-12-10T12:00:00.000Z',
          },
        }
      : {}),
    identity: verified ? { id: `bridge-${id}`, name } : undefined,
  };
}

function renderSettings(
  environments: EnvironmentEntry[],
  activeId: string | null,
) {
  const registry: EnvironmentRegistry = { version: 1, activeId, environments };
  const capabilities: HermesCapabilities = {
    ...BASELINE,
    push: { subscribe: false },
  };
  const environment: HermesEnvironment = {
    deployment: 'demo',
    gateway: 'unknown',
    dispatcher: 'unknown',
    connection: 'simulated',
    isLive: false,
    identityState: 'unverified',
    bridgeIdentity: null,
    environmentName: 'Demo',
  };
  const health: HermesHealth = {
    state: 'healthy',
    checkedAt: '2026-12-10T12:00:00.000Z',
    detail: 'Local sample data.',
    simulated: true,
  };

  return renderToStaticMarkup(
    createElement(
      Router,
      { hook: () => ['/settings', () => undefined] },
      createElement(SettingsPage, {
        source: 'demo',
        onSourceChange: vi.fn(),
        environments: registry.environments,
        activeEnvironmentId: registry.activeId,
        onSaveEnvironment: vi.fn(),
        onRemoveEnvironment: vi.fn(),
        desktopLabel:
          environments.find((item) => item.id === activeId)?.name ?? 'Desktop',
        environment,
        health,
        capabilities,
        desktopAdapter: null,
        refresh: vi.fn(),
      }),
    ),
  );
}

beforeEach(() => {
  storage = new MemoryStorage();
  vi.stubGlobal('window', {
    localStorage: storage,
    setTimeout: globalThis.setTimeout.bind(globalThis),
    clearTimeout: globalThis.clearTimeout.bind(globalThis),
  });
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('environment switching isolation', () => {
  it('isolates board cache, notification cursor, and capability posture per entry', async () => {
    const first = entry('env-a', 'Surface', true);
    const second = entry('env-b', 'Fixture', false);
    const a = new DesktopAdapter(
      { bridgeUrl: first.bridgeUrl, token: first.token },
      first.id,
      {
        verifiedCapabilities: first.verifiedCapabilities,
        recordedIdentity: first.identity,
      },
    );
    const fetchMock = vi.fn(async (input: RequestInfo | URL) => {
      if (String(input) === `${first.bridgeUrl}/api/board`) {
        return new Response(
          JSON.stringify({
            tasks: [
              {
                id: 'request-a',
                title: 'Only belongs to A',
                status: 'todo',
                assignee: 'writer',
                tenant: 'default',
              },
            ],
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        );
      }
      throw new TypeError('Fixture bridge is unavailable.');
    });
    vi.stubGlobal('fetch', fetchMock);

    await expect(a.listRequests()).resolves.toMatchObject([
      { id: 'request-a' },
    ]);
    expect(readDesktopBoardCacheFetchedAt(first.id)).toBeTruthy();

    const b = new DesktopAdapter(
      { bridgeUrl: second.bridgeUrl, token: second.token },
      second.id,
    );
    await expect(b.listRequests()).resolves.toEqual([]);
    await expect(b.getEnvironment()).resolves.toMatchObject({
      connection: 'offline',
    });
    expect(readDesktopBoardCacheFetchedAt(second.id)).toBeNull();
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}${first.id}`)).not.toBeNull();

    writeSeenEventCursor(first.id, 50);
    expect(readSeenEventCursor(second.id)).toBeNull();
    writeSeenEventCursor(second.id, 8);
    expect(readSeenEventCursor(first.id)).toBe(50);
    expect(readSeenEventCursor(second.id)).toBe(8);
    expect(countUnread([], readSeenEventCursor(second.id))).toBe(0);

    await expect(a.getCapabilities()).resolves.toEqual(BASELINE);
    await expect(b.getCapabilities()).resolves.toEqual({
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

  it('keeps reconnect deltas isolated between environment adapters', async () => {
    const first = entry('env-reconnect-a', 'Surface', true);
    const second = entry('env-reconnect-b', 'Fixture', true);
    const a = new DesktopAdapter(
      { bridgeUrl: first.bridgeUrl, token: first.token },
      first.id,
    );
    const b = new DesktopAdapter(
      { bridgeUrl: second.bridgeUrl, token: second.token },
      second.id,
    );
    const aResponses: Array<Response | Error> = [
      new Response(
        JSON.stringify({
          tasks: [
            {
              id: 'request-a',
              title: 'A task',
              status: 'running',
              assignee: 'writer',
            },
          ],
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
      new TypeError('A bridge went offline.'),
      new Response(
        JSON.stringify({
          tasks: [
            {
              id: 'request-a',
              title: 'A task',
              status: 'done',
              assignee: 'writer',
            },
          ],
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    ];
    vi.stubGlobal(
      'fetch',
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url === `${first.bridgeUrl}/api/board`) {
          const response = aResponses.shift();
          if (response instanceof Error) throw response;
          return (
            response ??
            new Response(JSON.stringify({ tasks: [] }), { status: 200 })
          );
        }
        if (url === `${second.bridgeUrl}/api/board`) {
          return new Response(
            JSON.stringify({
              tasks: [
                {
                  id: 'request-b',
                  title: 'B task',
                  status: 'todo',
                  assignee: 'writer',
                },
              ],
            }),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          );
        }
        throw new TypeError('Unexpected bridge request.');
      }),
    );

    await a.listRequests();
    await a.listRequests();
    await b.listRequests();
    await a.listRequests();

    expect(a.getReconnectDelta()).toEqual({
      completed: 1,
      added: 0,
      removed: 0,
      statusChanged: 0,
    });
    expect(b.getReconnectDelta()).toBeNull();
  });

  it('activates the selected entry and returns to Demo when the active entry is removed', () => {
    const a = entry('env-a', 'Surface', true);
    const b = entry('env-b', 'Fixture', false);
    const registry: EnvironmentRegistry = {
      version: 1,
      activeId: 'env-a',
      environments: [a, b],
    };

    const switched = setActiveEnvironment(registry, b.id);
    expect(switched.activeId).toBe('env-b');
    expect(
      sourceAfterEnvironmentRemoval('env-a', switched.activeId, 'env-b'),
    ).toBe('demo');
    expect(removeEnvironment(switched, 'env-b').activeId).toBeNull();
  });
});

describe('Settings environment registry rendering', () => {
  it('renders both environment names and a Use action for the inactive entry', () => {
    storage.setItem(
      `${BOARD_CACHE_PREFIX}env-b`,
      JSON.stringify({
        fetchedAt: '2026-12-10T12:00:00.000Z',
        requests: [],
      }),
    );
    const html = renderSettings(
      [
        entry('env-a', 'Surface primary', true),
        entry('env-b', 'Fixture second', false),
      ],
      'env-a',
    );

    expect(html).toContain('Surface primary');
    expect(html).toContain('Fixture second');
    expect(html).toContain('button-use-environment-env-b');
    expect(html).toContain('Connection · Saved on this device');
    expect(html).toContain('Connection · Not checked yet');
    expect(html).toContain('Saved copy · Dec 10, 12:00 PM');
    expect(html).toContain('Not checked yet');
    expect(html).toContain(
      'Use this web version when you can’t use the Mission Control app.',
    );
    expect(html).toContain(
      'Your work board, controls, documents, notifications, and connections are here.',
    );
    expect(html).toContain(
      'The app also has the full office view, live updates, and Drafting Floor.',
    );

    const selected = setActiveEnvironment(
      {
        version: 1,
        activeId: 'env-a',
        environments: [
          entry('env-a', 'Surface primary', true),
          entry('env-b', 'Fixture second', false),
        ],
      },
      'env-b',
    );
    expect(selected.activeId).toBe('env-b');
  });

  it('opens the add-environment form when the registry is empty', () => {
    const html = renderSettings([], null);
    expect(html).toContain('No connections yet');
    expect(html).toContain('environment-form');
    expect(html).toContain(
      'Mission Control stays on Demo data until you add and choose a connection.',
    );
  });
});
