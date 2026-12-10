export type PushEnvironmentInput = {
  hasServiceWorker: boolean;
  hasPushManager: boolean;
  hasNotification: boolean;
  isIOS: boolean;
  isStandalone: boolean;
};

export type PushEnvironment = 'unsupported' | 'ios-browser-tab' | 'ready';

export type PushUiState =
  | 'capability-off'
  | 'unsupported'
  | 'ios-browser-tab'
  | 'permission-denied'
  | 'not-subscribed'
  | 'subscribed'
  | 'working'
  | 'error';

export type PushEnvironmentWindow = {
  matchMedia?: (query: string) => { matches: boolean };
  PushManager?: unknown;
  Notification?: unknown;
};

export type PushEnvironmentNavigator = {
  serviceWorker?: unknown;
  userAgent?: string;
  platform?: string;
  maxTouchPoints?: number;
  standalone?: boolean;
};

export function urlBase64ToUint8Array(base64String: string): Uint8Array {
  const normalized = base64String.replace(/-/g, '+').replace(/_/g, '/');
  const padded = normalized + '='.repeat((4 - normalized.length % 4) % 4);
  const binary = atob(padded);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

export function classifyPushEnvironment(input: PushEnvironmentInput): PushEnvironment {
  if (input.isIOS && !input.isStandalone) return 'ios-browser-tab';
  if (!input.hasServiceWorker || !input.hasPushManager || !input.hasNotification) return 'unsupported';
  return 'ready';
}

export function buildPushEnvironmentInput(
  windowValue: PushEnvironmentWindow,
  navigatorValue: PushEnvironmentNavigator,
): PushEnvironmentInput {
  const userAgent = navigatorValue.userAgent ?? '';
  const platform = navigatorValue.platform ?? '';
  const isIOS = /iPad|iPhone|iPod/i.test(userAgent)
    || (platform === 'MacIntel' && (navigatorValue.maxTouchPoints ?? 0) > 1);
  let displayModeStandalone = false;
  try {
    displayModeStandalone = windowValue.matchMedia?.('(display-mode: standalone)').matches ?? false;
  } catch {
    // The navigator.standalone fallback still covers installed iOS PWAs.
  }

  return {
    hasServiceWorker: Boolean(navigatorValue.serviceWorker),
    hasPushManager: typeof windowValue.PushManager !== 'undefined',
    hasNotification: typeof windowValue.Notification !== 'undefined',
    isIOS,
    isStandalone: displayModeStandalone || navigatorValue.standalone === true,
  };
}
