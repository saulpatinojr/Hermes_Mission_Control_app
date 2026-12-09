import type { HermesBoardEvent, HermesNotification } from './hermes-types';

const SEEN_EVENT_CURSOR_KEY = 'hermes.desktop.notifications.v1';
const REVIEW_REQUIRED_PATTERN = /review-required:\s*/i;

export function deriveNotifications(events: HermesBoardEvent[]): HermesNotification[] {
  return events.flatMap((event) => {
    let notificationClass: HermesNotification['class'] | null = null;

    if (event.type === 'completed') {
      notificationClass = 'completed';
    } else if (['crashed', 'gave_up', 'worker_lost', 'protocol_violation'].includes(event.type)) {
      notificationClass = 'failed';
    } else if (event.type === 'blocked') {
      notificationClass = REVIEW_REQUIRED_PATTERN.test(event.message)
        || REVIEW_REQUIRED_PATTERN.test(event.payloadText)
        ? 'approval-required'
        : 'blocked';
    }

    const eventId = Number(event.id);
    if (!notificationClass || !Number.isSafeInteger(eventId)) return [];
    return [{
      id: event.id,
      eventId,
      taskId: event.taskId,
      taskTitle: event.taskTitle,
      class: notificationClass,
      message: event.message,
      createdAt: event.createdAt,
    }];
  });
}

export function readSeenEventCursor(): number | null {
  try {
    if (typeof window === 'undefined') return null;
    const stored = window.localStorage.getItem(SEEN_EVENT_CURSOR_KEY);
    if (stored === null || stored.trim() === '') return null;
    const cursor = Number(stored);
    return Number.isSafeInteger(cursor) ? cursor : null;
  } catch {
    return null;
  }
}

export function writeSeenEventCursor(eventId: number): void {
  try {
    if (typeof window === 'undefined' || !Number.isSafeInteger(eventId)) return;
    window.localStorage.setItem(SEEN_EVENT_CURSOR_KEY, String(eventId));
  } catch {
    // Notifications remain usable if device storage is unavailable.
  }
}

export function countUnread(notifications: HermesNotification[], cursor: number | null): number {
  if (cursor === null) return 0;
  return notifications.reduce((count, notification) => count + Number(notification.eventId > cursor), 0);
}
