import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import {
  addEnvironment,
  loadEnvironmentRegistry,
  migrateLegacyConnectionIfNeeded,
  REGISTRY_KEY,
  removeEnvironment,
  saveEnvironmentRegistry,
  setActiveEnvironment,
  sourceAfterEnvironmentRemoval,
  updateEnvironment,
  type EnvironmentEntry,
  type EnvironmentRegistry,
} from './environments';

const LEGACY_CONNECTION_KEY = 'hermes.desktop.connection.v1';
const LEGACY_CURSOR_KEY = 'hermes.desktop.notifications.v1';
const BOARD_CACHE_PREFIX = 'hermes.desktop.board.v1';
const NOTIFICATION_CURSOR_PREFIX = 'hermes.desktop.notifications.v1:';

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

function oldBoardCacheKey(bridgeUrl: string): string {
  const url = new URL(bridgeUrl.trim());
  url.hash = '';
  url.search = '';
  return `${BOARD_CACHE_PREFIX}:${encodeURIComponent(url.toString().replace(/\/+$/, ''))}`;
}

function entry(overrides: Partial<EnvironmentEntry> = {}): EnvironmentEntry {
  return {
    id: 'env-a',
    name: 'Primary',
    kind: 'bridge',
    bridgeUrl: 'https://primary.example.ts.net',
    token: 'secret-token-for-test',
    verifiedCapabilities: {
      flags: {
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
        push: { subscribe: false },
      },
      verifiedAt: '2026-12-10T10:00:00.000Z',
    },
    identity: { id: 'owner-1', name: 'Owner', role: 'owner' },
    ...overrides,
  };
}

function registry(
  environments = [entry()],
  activeId: string | null = 'env-a',
): EnvironmentRegistry {
  return { version: 1, activeId, environments };
}

beforeEach(() => {
  storage = new MemoryStorage();
  vi.stubGlobal('window', { localStorage: storage });
});

afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('legacy environment migration', () => {
  it('migrates the legacy connection, verified flags, notification cursor, and board cache', () => {
    const bridgeUrl = '  https://legacy.example.ts.net/  ';
    storage.setItem(
      LEGACY_CONNECTION_KEY,
      JSON.stringify({ bridgeUrl, token: ' legacy-token ' }),
    );
    storage.setItem(LEGACY_CURSOR_KEY, '891');
    storage.setItem(
      oldBoardCacheKey(bridgeUrl),
      '{"fetchedAt":"2026-12-10T00:00:00.000Z","requests":[]}',
    );

    const migrated = loadEnvironmentRegistry();
    const migratedEntry = migrated.environments[0]!;

    expect(migrated).toMatchObject({ version: 1, activeId: migratedEntry.id });
    expect(migrated.environments).toHaveLength(1);
    expect(migratedEntry).toMatchObject({
      name: 'Desktop',
      kind: 'bridge',
      bridgeUrl,
      token: ' legacy-token ',
    });
    expect(migratedEntry.verifiedCapabilities?.flags).toEqual({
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
      push: { subscribe: false },
    });
    expect(migratedEntry.verifiedCapabilities?.verifiedAt).toMatch(
      /^\d{4}-\d\d-\d\dT/,
    );
    expect(
      storage.getItem(`${NOTIFICATION_CURSOR_PREFIX}${migratedEntry.id}`),
    ).toBe('891');
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}:${migratedEntry.id}`)).toBe(
      '{"fetchedAt":"2026-12-10T00:00:00.000Z","requests":[]}',
    );
    expect(storage.getItem(LEGACY_CONNECTION_KEY)).not.toBeNull();
    expect(storage.getItem(LEGACY_CURSOR_KEY)).toBe('891');
    expect(storage.getItem(oldBoardCacheKey(bridgeUrl))).not.toBeNull();
  });

  it.each([
    ['absent', null],
    ['empty URL', JSON.stringify({ bridgeUrl: '  ', token: 'unused' })],
  ])(
    'starts empty when the legacy connection is %s',
    (_label, oldConnection) => {
      if (oldConnection !== null)
        storage.setItem(LEGACY_CONNECTION_KEY, oldConnection);

      expect(loadEnvironmentRegistry()).toEqual({
        version: 1,
        activeId: null,
        environments: [],
      });
      expect(storage.getItem(REGISTRY_KEY)).toBe(
        JSON.stringify({ version: 1, activeId: null, environments: [] }),
      );
    },
  );

  it('does not duplicate or overwrite a completed migration', () => {
    storage.setItem(
      LEGACY_CONNECTION_KEY,
      JSON.stringify({
        bridgeUrl: 'https://first.example.ts.net',
        token: 'first-token',
      }),
    );
    const first = migrateLegacyConnectionIfNeeded();
    storage.setItem(
      LEGACY_CONNECTION_KEY,
      JSON.stringify({
        bridgeUrl: 'https://second.example.ts.net',
        token: 'second-token',
      }),
    );

    const second = migrateLegacyConnectionIfNeeded();

    expect(second).toEqual(first);
    expect(second.environments).toHaveLength(1);
    expect(second.environments[0]?.bridgeUrl).toBe(
      'https://first.example.ts.net',
    );
  });

  it('removes legacy connection, cursor, and URL cache on the first later registry save', () => {
    const bridgeUrl = 'https://legacy.example.ts.net';
    const legacyCache = oldBoardCacheKey(bridgeUrl);
    storage.setItem(
      LEGACY_CONNECTION_KEY,
      JSON.stringify({ bridgeUrl, token: 'legacy-token' }),
    );
    storage.setItem(LEGACY_CURSOR_KEY, '12');
    storage.setItem(legacyCache, 'cached-board');
    const migrated = loadEnvironmentRegistry();

    expect(storage.getItem(LEGACY_CONNECTION_KEY)).not.toBeNull();
    saveEnvironmentRegistry(migrated);

    expect(storage.getItem(LEGACY_CONNECTION_KEY)).toBeNull();
    expect(storage.getItem(LEGACY_CURSOR_KEY)).toBeNull();
    expect(storage.getItem(legacyCache)).toBeNull();
    expect(storage.getItem(REGISTRY_KEY)).not.toBeNull();
  });
});

describe('environment registry CRUD', () => {
  it('adds an unverified environment without changing the active id', () => {
    const original = registry();
    const added = addEnvironment(original, {
      name: 'Second',
      bridgeUrl: 'https://second.example.ts.net',
      token: 'second-token',
    });
    const addedEntry = added.environments[1]!;

    expect(added.environments).toHaveLength(2);
    expect(added.activeId).toBe('env-a');
    expect(addedEntry).toMatchObject({
      name: 'Second',
      kind: 'bridge',
      bridgeUrl: 'https://second.example.ts.net',
      token: 'second-token',
    });
    expect(addedEntry.id).toBeTruthy();
    expect(addedEntry.verifiedCapabilities).toBeUndefined();
  });

  it('preserves identity and verified capabilities for a name-only edit', () => {
    const original = registry();
    const updated = updateEnvironment(original, 'env-a', { name: 'Renamed' });

    expect(updated.environments[0]).toMatchObject({
      name: 'Renamed',
      identity: original.environments[0]?.identity,
      verifiedCapabilities: original.environments[0]?.verifiedCapabilities,
    });
  });

  it('clears only that environment cache and trust metadata when the URL changes', () => {
    storage.setItem(`${BOARD_CACHE_PREFIX}:env-a`, 'old-cache');
    storage.setItem(`${BOARD_CACHE_PREFIX}:env-b`, 'other-cache');
    storage.setItem(`${NOTIFICATION_CURSOR_PREFIX}env-a`, '13');
    storage.setItem(`${NOTIFICATION_CURSOR_PREFIX}env-b`, '27');
    const original = registry([entry(), entry({ id: 'env-b', name: 'Other' })]);

    const updated = updateEnvironment(original, 'env-a', {
      bridgeUrl: 'https://replacement.example.ts.net',
    });

    expect(updated.environments[0]).toMatchObject({
      bridgeUrl: 'https://replacement.example.ts.net',
    });
    expect(updated.environments[0]?.identity).toBeUndefined();
    expect(updated.environments[0]?.verifiedCapabilities).toBeUndefined();
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}:env-a`)).toBeNull();
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}:env-b`)).toBe('other-cache');
    expect(storage.getItem(`${NOTIFICATION_CURSOR_PREFIX}env-a`)).toBeNull();
    expect(storage.getItem(`${NOTIFICATION_CURSOR_PREFIX}env-b`)).toBe('27');
  });

  it('clears trust metadata and cache when the token changes', () => {
    storage.setItem(`${BOARD_CACHE_PREFIX}:env-a`, 'old-cache');
    const updated = updateEnvironment(registry(), 'env-a', {
      token: 'replacement-token',
    });

    expect(updated.environments[0]?.token).toBe('replacement-token');
    expect(updated.environments[0]?.identity).toBeUndefined();
    expect(updated.environments[0]?.verifiedCapabilities).toBeUndefined();
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}:env-a`)).toBeNull();
  });

  it('removes the environment cache and cursor and clears the active id', () => {
    storage.setItem(`${BOARD_CACHE_PREFIX}:env-a`, 'cached-board');
    storage.setItem(`${NOTIFICATION_CURSOR_PREFIX}env-a`, '19');
    const remaining = entry({ id: 'env-b', name: 'Other' });

    const updated = removeEnvironment(registry([entry(), remaining]), 'env-a');

    expect(updated.environments.map(({ id }) => id)).toEqual(['env-b']);
    expect(updated.activeId).toBeNull();
    expect(storage.getItem(`${BOARD_CACHE_PREFIX}:env-a`)).toBeNull();
    expect(storage.getItem(`${NOTIFICATION_CURSOR_PREFIX}env-a`)).toBeNull();
  });

  it('sets the active environment only to an existing entry', () => {
    const original = registry([entry(), entry({ id: 'env-b', name: 'Other' })]);

    expect(setActiveEnvironment(original, 'env-b').activeId).toBe('env-b');
    expect(setActiveEnvironment(original, 'missing').activeId).toBeNull();
    expect(setActiveEnvironment(original, null).activeId).toBeNull();
  });

  it('keeps the source in Demo when removing the active environment instead of selecting another', () => {
    expect(sourceAfterEnvironmentRemoval('env-a', 'env-a', 'env-a')).toBe(
      'demo',
    );
    expect(sourceAfterEnvironmentRemoval('demo', 'env-a', 'env-a')).toBe(
      'demo',
    );
  });
});
