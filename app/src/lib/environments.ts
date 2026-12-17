import type { HermesCapabilities } from './hermes-types';
import { clearDesktopBoardCache } from './desktop-adapter';

export type EnvironmentEntry = {
  id: string;
  name: string;
  kind: 'bridge';
  bridgeUrl: string;
  token: string;
  verifiedCapabilities?: { flags: HermesCapabilities; verifiedAt: string };
  identity?: { id: string; name: string; role?: string };
};

export type EnvironmentRegistry = {
  version: 1;
  activeId: string | null;
  environments: EnvironmentEntry[];
};

export const REGISTRY_KEY = 'hermes.environments.v1';
const LEGACY_CONNECTION_KEY = 'hermes.desktop.connection.v1';
const LEGACY_CURSOR_KEY = 'hermes.desktop.notifications.v1';
const NOTIFICATION_CURSOR_PREFIX = 'hermes.desktop.notifications.v1:';
const BOARD_CACHE_PREFIX = 'hermes.desktop.board.v1';

const verifiedDesktopCapabilities: HermesCapabilities = {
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
};

function emptyRegistry(): EnvironmentRegistry {
  return { version: 1, activeId: null, environments: [] };
}

function storageOrNull(): Storage | null {
  try {
    if (typeof window === 'undefined') return null;
    return window.localStorage;
  } catch {
    return null;
  }
}

function newEnvironmentId(): string {
  try {
    if (
      typeof crypto !== 'undefined' &&
      typeof crypto.randomUUID === 'function'
    ) {
      return crypto.randomUUID();
    }
  } catch {
    // Fall through to a local, non-cryptographic identifier.
  }
  return `env-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
}

function isEnvironmentEntry(value: unknown): value is EnvironmentEntry {
  if (!value || typeof value !== 'object') return false;
  const entry = value as Partial<EnvironmentEntry>;
  return (
    typeof entry.id === 'string' &&
    typeof entry.name === 'string' &&
    entry.kind === 'bridge' &&
    typeof entry.bridgeUrl === 'string' &&
    typeof entry.token === 'string'
  );
}

function parseRegistry(value: string | null): EnvironmentRegistry {
  if (value === null) return emptyRegistry();
  try {
    const parsed: unknown = JSON.parse(value);
    if (!parsed || typeof parsed !== 'object') return emptyRegistry();
    const candidate = parsed as Partial<EnvironmentRegistry>;
    if (candidate.version !== 1 || !Array.isArray(candidate.environments))
      return emptyRegistry();
    const environments = candidate.environments.filter(isEnvironmentEntry);
    const activeId =
      typeof candidate.activeId === 'string' &&
      environments.some((entry) => entry.id === candidate.activeId)
        ? candidate.activeId
        : null;
    return { version: 1, activeId, environments };
  } catch {
    return emptyRegistry();
  }
}

function legacyBoardCacheKey(bridgeUrl: string): string | null {
  try {
    const url = new URL(bridgeUrl.trim());
    url.hash = '';
    url.search = '';
    const normalized = url.toString().replace(/\/+$/, '');
    return `${BOARD_CACHE_PREFIX}:${encodeURIComponent(normalized)}`;
  } catch {
    return null;
  }
}

function parseLegacyConnection(
  value: string | null,
): { bridgeUrl: string; token: string } | null {
  if (value === null) return null;
  try {
    const parsed: unknown = JSON.parse(value);
    if (!parsed || typeof parsed !== 'object') return null;
    const connection = parsed as { bridgeUrl?: unknown; token?: unknown };
    if (
      typeof connection.bridgeUrl !== 'string' ||
      !connection.bridgeUrl.trim()
    )
      return null;
    return {
      bridgeUrl: connection.bridgeUrl,
      token: typeof connection.token === 'string' ? connection.token : '',
    };
  } catch {
    return null;
  }
}

export function migrateLegacyConnectionIfNeeded(): EnvironmentRegistry {
  const storage = storageOrNull();
  if (!storage) return emptyRegistry();

  const existing = storage.getItem(REGISTRY_KEY);
  if (existing !== null) return parseRegistry(existing);

  const registry = emptyRegistry();
  const legacy = parseLegacyConnection(storage.getItem(LEGACY_CONNECTION_KEY));
  if (legacy) {
    const id = newEnvironmentId();
    const entry: EnvironmentEntry = {
      id,
      name: 'Desktop',
      kind: 'bridge',
      bridgeUrl: legacy.bridgeUrl,
      token: legacy.token,
      verifiedCapabilities: {
        flags: structuredClone(verifiedDesktopCapabilities),
        verifiedAt: new Date().toISOString(),
      },
    };
    registry.activeId = id;
    registry.environments.push(entry);

    const oldCursor = storage.getItem(LEGACY_CURSOR_KEY);
    if (oldCursor !== null)
      storage.setItem(`${NOTIFICATION_CURSOR_PREFIX}${id}`, oldCursor);

    const oldCacheKey = legacyBoardCacheKey(legacy.bridgeUrl);
    const oldCache = oldCacheKey ? storage.getItem(oldCacheKey) : null;
    if (oldCacheKey && oldCache !== null) {
      storage.setItem(`${BOARD_CACHE_PREFIX}:${id}`, oldCache);
    }
  }

  storage.setItem(REGISTRY_KEY, JSON.stringify(registry));
  return registry;
}

export function loadEnvironmentRegistry(): EnvironmentRegistry {
  return migrateLegacyConnectionIfNeeded();
}

export function saveEnvironmentRegistry(registry: EnvironmentRegistry): void {
  const storage = storageOrNull();
  if (!storage)
    throw new Error('This device can’t save the connection settings.');

  const registryAlreadyExisted = storage.getItem(REGISTRY_KEY) !== null;
  storage.setItem(REGISTRY_KEY, JSON.stringify(registry));
  if (
    !registryAlreadyExisted ||
    storage.getItem(LEGACY_CONNECTION_KEY) === null
  )
    return;

  const legacy = parseLegacyConnection(storage.getItem(LEGACY_CONNECTION_KEY));
  if (legacy) {
    const oldCacheKey = legacyBoardCacheKey(legacy.bridgeUrl);
    if (oldCacheKey) storage.removeItem(oldCacheKey);
  }
  storage.removeItem(LEGACY_CONNECTION_KEY);
  storage.removeItem(LEGACY_CURSOR_KEY);
}

export function addEnvironment(
  registry: EnvironmentRegistry,
  input: { name: string; bridgeUrl: string; token: string },
): EnvironmentRegistry {
  const entry: EnvironmentEntry = {
    id: newEnvironmentId(),
    name: input.name,
    kind: 'bridge',
    bridgeUrl: input.bridgeUrl,
    token: input.token,
  };
  return { ...registry, environments: [...registry.environments, entry] };
}

export function updateEnvironment(
  registry: EnvironmentRegistry,
  id: string,
  patch: { name?: string; bridgeUrl?: string; token?: string },
): EnvironmentRegistry {
  let bridgeChanged = false;
  const environments = registry.environments.map((entry) => {
    if (entry.id !== id) return entry;
    bridgeChanged =
      (patch.bridgeUrl !== undefined && patch.bridgeUrl !== entry.bridgeUrl) ||
      (patch.token !== undefined && patch.token !== entry.token);
    const updated: EnvironmentEntry = {
      ...entry,
      ...(patch.name === undefined ? {} : { name: patch.name }),
      ...(patch.bridgeUrl === undefined ? {} : { bridgeUrl: patch.bridgeUrl }),
      ...(patch.token === undefined ? {} : { token: patch.token }),
    };
    if (!bridgeChanged) return updated;
    const unverified = { ...updated };
    delete unverified.verifiedCapabilities;
    delete unverified.identity;
    return unverified;
  });
  if (bridgeChanged) {
    clearDesktopBoardCache(id);
    storageOrNull()?.removeItem(`${NOTIFICATION_CURSOR_PREFIX}${id}`);
  }
  return { ...registry, environments };
}

export function removeEnvironment(
  registry: EnvironmentRegistry,
  id: string,
): EnvironmentRegistry {
  clearDesktopBoardCache(id);
  storageOrNull()?.removeItem(`${NOTIFICATION_CURSOR_PREFIX}${id}`);
  return {
    ...registry,
    activeId: registry.activeId === id ? null : registry.activeId,
    environments: registry.environments.filter((entry) => entry.id !== id),
  };
}

export function setActiveEnvironment(
  registry: EnvironmentRegistry,
  idOrNull: string | null,
): EnvironmentRegistry {
  const activeId =
    idOrNull === null ||
    registry.environments.some((entry) => entry.id === idOrNull)
      ? idOrNull
      : null;
  return { ...registry, activeId };
}

export function sourceAfterEnvironmentRemoval(
  source: string,
  activeId: string | null,
  removedId: string,
): string {
  return activeId === removedId || source === removedId ? 'demo' : source;
}
