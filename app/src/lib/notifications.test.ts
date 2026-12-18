import { afterEach, describe, expect, it, vi } from 'vitest';
import type { HermesBoardEvent } from './hermes-types';
import {
  countUnread,
  deriveNotifications,
  readSeenEventCursor,
  writeSeenEventCursor,
} from './notifications';

function event(
  id: number,
  type: string,
  overrides: Partial<HermesBoardEvent> = {},
): HermesBoardEvent {
  return {
    id: String(id),
    taskId: 'task-1',
    taskTitle: 'Review the bridge changes',
    taskStatus: 'blocked',
    type,
    actor: 'editor',
    message: `${type} event`,
    createdAt: `2026-12-09T00:00:${String(id % 60).padStart(2, '0')}.000Z`,
    payloadText: '',
    ...overrides,
  };
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('deriveNotifications', () => {
  it('maps completed, failed, blocked, and approval-required classes in input order', () => {
    const events = [
      event(25, 'completed'),
      event(24, 'protocol_violation'),
      event(23, 'worker_lost'),
      event(22, 'gave_up'),
      event(20, 'blocked'),
      event(19, 'blocked', {
        message: 'REVIEW-REQUIRED: confirm the release note.',
      }),
      event(18, 'blocked', {
        payloadText: '{"reason":"review-required: owner signoff"}',
      }),
    ];

    const notifications = deriveNotifications(events);

    expect(
      notifications.map(({ eventId, class: notificationClass }) => [
        eventId,
        notificationClass,
      ]),
    ).toEqual([
      [25, 'completed'],
      [24, 'failed'],
      [23, 'failed'],
      [22, 'failed'],
      [20, 'blocked'],
      [19, 'approval-required'],
      [18, 'approval-required'],
    ]);
    expect(notifications.map(({ id }) => id)).toEqual(
      events.map(({ id }) => id),
    );
  });

  it('excludes retryable crashed runs and keeps terminal failures', () => {
    const notifications = deriveNotifications([
      event(15, 'crashed'),
      event(14, 'gave_up'),
      event(13, 'worker_lost'),
    ]);

    expect(
      notifications.map(({ eventId, class: notificationClass }) => [
        eventId,
        notificationClass,
      ]),
    ).toEqual([
      [14, 'failed'],
      [13, 'failed'],
    ]);
  });

  it('excludes heartbeat, rate-limited, lifecycle, and unlisted event types', () => {
    const noise = [
      'heartbeat',
      'rate_limited',
      'claimed',
      'spawned',
      'worker_bound',
      'promoted',
      'assigned',
      'commented',
    ];

    expect(
      deriveNotifications(noise.map((type, index) => event(10 - index, type))),
    ).toEqual([]);
  });
});

describe('notification unread cursor', () => {
  it('returns zero unread when the cursor is not initialized', () => {
    const notifications = deriveNotifications([
      event(13, 'completed'),
      event(12, 'blocked'),
    ]);
    expect(countUnread(notifications, null)).toBe(0);
  });

  it('counts notifications with event ids newer than the cursor', () => {
    const notifications = deriveNotifications([
      event(15, 'completed'),
      event(14, 'blocked'),
      event(13, 'crashed'),
      event(12, 'completed'),
    ]);

    expect(countUnread(notifications, 13)).toBe(2);
  });

  it('reads and writes the device-local cursor under its scoped key', () => {
    const values = new Map<string, string>();
    vi.stubGlobal('window', {
      localStorage: {
        getItem: (key: string) => values.get(key) ?? null,
        setItem: (key: string, value: string) => values.set(key, value),
      },
    });

    expect(readSeenEventCursor('demo')).toBeNull();
    writeSeenEventCursor('demo', 321);

    expect(values.get('hermes.desktop.notifications.v1:demo')).toBe('321');
    expect(readSeenEventCursor('demo')).toBe(321);
  });

  it('keeps notification cursors independent across environment scopes', () => {
    const values = new Map<string, string>();
    vi.stubGlobal('window', {
      localStorage: {
        getItem: (key: string) => values.get(key) ?? null,
        setItem: (key: string, value: string) => values.set(key, value),
      },
    });

    writeSeenEventCursor('environment-a', 111);
    writeSeenEventCursor('environment-b', 222);

    expect(readSeenEventCursor('environment-a')).toBe(111);
    expect(readSeenEventCursor('environment-b')).toBe(222);
    expect(readSeenEventCursor('demo')).toBeNull();
  });
});
