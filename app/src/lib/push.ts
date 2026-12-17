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

export type PushSubscriptionData = {
  endpoint: string;
  keys: { p256dh: string; auth: string };
};

export type PushSubscribeDependencies = {
  requestPermission(): Promise<string>;
  getPublicKey(): Promise<string | null>;
  subscribePushManager(
    applicationServerKey: Uint8Array,
  ): Promise<PushSubscriptionData | null>;
  sendSubscription(subscription: PushSubscriptionData): Promise<void>;
};

export type PushSubscribeResult =
  | { outcome: 'subscribed' }
  | { outcome: 'permission-not-granted'; permission: string }
  | { outcome: 'no-key' }
  | { outcome: 'error'; message: string };

export type PushUnsubscribeDependencies = {
  endpoint: string;
  removeFromBridge(endpoint: string): Promise<void>;
  localUnsubscribe(): Promise<boolean>;
};

export type PushUnsubscribeResult =
  { outcome: 'unsubscribed' } | { outcome: 'error'; message: string };

export function urlBase64ToUint8Array(base64String: string): Uint8Array {
  const normalized = base64String.replace(/-/g, '+').replace(/_/g, '/');
  const padded = normalized + '='.repeat((4 - (normalized.length % 4)) % 4);
  const binary = atob(padded);
  return Uint8Array.from(binary, (character) => character.charCodeAt(0));
}

export function classifyPushEnvironment(
  input: PushEnvironmentInput,
): PushEnvironment {
  if (input.isIOS && !input.isStandalone) return 'ios-browser-tab';
  if (
    !input.hasServiceWorker ||
    !input.hasPushManager ||
    !input.hasNotification
  )
    return 'unsupported';
  return 'ready';
}

export function buildPushEnvironmentInput(
  windowValue: PushEnvironmentWindow,
  navigatorValue: PushEnvironmentNavigator,
): PushEnvironmentInput {
  const userAgent = navigatorValue.userAgent ?? '';
  const platform = navigatorValue.platform ?? '';
  const isIOS =
    /iPad|iPhone|iPod/i.test(userAgent) ||
    (platform === 'MacIntel' && (navigatorValue.maxTouchPoints ?? 0) > 1);
  let displayModeStandalone = false;
  try {
    displayModeStandalone =
      windowValue.matchMedia?.('(display-mode: standalone)').matches ?? false;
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

export async function runPushSubscribe(
  deps: PushSubscribeDependencies,
): Promise<PushSubscribeResult> {
  try {
    const permission = await deps.requestPermission();
    if (permission !== 'granted')
      return { outcome: 'permission-not-granted', permission };

    const key = await deps.getPublicKey();
    if (!key) return { outcome: 'no-key' };

    const subscription = await deps.subscribePushManager(
      urlBase64ToUint8Array(key),
    );
    if (
      !subscription ||
      !subscription.endpoint ||
      !subscription.keys?.p256dh ||
      !subscription.keys?.auth
    ) {
      return {
        outcome: 'error',
        message: 'This browser couldn’t prepare device notifications.',
      };
    }
    await deps.sendSubscription(subscription);
    return { outcome: 'subscribed' };
  } catch (error) {
    return {
      outcome: 'error',
      message:
        error instanceof Error
          ? error.message
          : 'The connection request failed.',
    };
  }
}

export async function runPushUnsubscribe(
  deps: PushUnsubscribeDependencies,
): Promise<PushUnsubscribeResult> {
  const [bridgeResult, localResult] = await Promise.allSettled([
    Promise.resolve().then(() => deps.removeFromBridge(deps.endpoint)),
    Promise.resolve().then(deps.localUnsubscribe),
  ]);
  const failures: string[] = [];
  if (bridgeResult.status === 'rejected')
    failures.push(`Agent connection: ${pushErrorMessage(bridgeResult.reason)}`);
  if (localResult.status === 'rejected')
    failures.push(`This device: ${pushErrorMessage(localResult.reason)}`);
  else if (!localResult.value)
    failures.push('This device couldn’t turn notifications off.');
  return failures.length
    ? { outcome: 'error', message: failures.join(' ') }
    : { outcome: 'unsubscribed' };
}

function pushErrorMessage(error: unknown): string {
  return error instanceof Error
    ? error.message
    : 'The agent connection request failed.';
}
