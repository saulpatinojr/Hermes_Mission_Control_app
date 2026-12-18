import { describe, expect, it, vi } from 'vitest';
import {
  buildPushEnvironmentInput,
  classifyPushEnvironment,
  runPushSubscribe,
  runPushUnsubscribe,
  urlBase64ToUint8Array,
  type PushEnvironmentInput,
} from './push';

const supportedDesktop: PushEnvironmentInput = {
  hasServiceWorker: true,
  hasPushManager: true,
  hasNotification: true,
  isIOS: false,
  isStandalone: false,
};

describe('urlBase64ToUint8Array', () => {
  it('decodes a base64url key with missing padding and URL-safe alphabet characters', () => {
    expect(Array.from(urlBase64ToUint8Array('AAEC_f4'))).toEqual([
      0, 1, 2, 253, 254,
    ]);
    expect(Array.from(urlBase64ToUint8Array('-_8'))).toEqual([251, 255]);
  });
});

describe('classifyPushEnvironment', () => {
  it('returns ready for a supported desktop browser', () => {
    expect(classifyPushEnvironment(supportedDesktop)).toBe('ready');
  });

  it('returns unsupported when a non-iOS browser lacks PushManager', () => {
    expect(
      classifyPushEnvironment({ ...supportedDesktop, hasPushManager: false }),
    ).toBe('unsupported');
  });

  it('returns the install guidance state for iOS browser tabs with missing APIs', () => {
    expect(
      classifyPushEnvironment({
        ...supportedDesktop,
        hasServiceWorker: false,
        hasPushManager: false,
        hasNotification: false,
        isIOS: true,
      }),
    ).toBe('ios-browser-tab');
  });

  it('returns the install guidance state for iOS browser tabs even when APIs exist', () => {
    expect(classifyPushEnvironment({ ...supportedDesktop, isIOS: true })).toBe(
      'ios-browser-tab',
    );
  });

  it('returns ready for an installed iOS PWA with the required APIs', () => {
    expect(
      classifyPushEnvironment({
        ...supportedDesktop,
        isIOS: true,
        isStandalone: true,
      }),
    ).toBe('ready');
  });
});

describe('buildPushEnvironmentInput', () => {
  it('detects iPadOS desktop user agents with touch support and standalone mode', () => {
    const input = buildPushEnvironmentInput(
      {
        matchMedia: (query) => ({
          matches: query === '(display-mode: standalone)',
        }),
        PushManager: {},
        Notification: {},
      },
      {
        serviceWorker: {},
        userAgent:
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15',
        platform: 'MacIntel',
        maxTouchPoints: 5,
      },
    );

    expect(input).toEqual({
      hasServiceWorker: true,
      hasPushManager: true,
      hasNotification: true,
      isIOS: true,
      isStandalone: true,
    });
    expect(classifyPushEnvironment(input)).toBe('ready');
  });
});

describe('runPushSubscribe', () => {
  const subscription = {
    endpoint: 'https://push.example/subscription/1',
    keys: { p256dh: 'browser-public-key', auth: 'browser-auth-key' },
  };

  it('runs permission, key, PushManager, and bridge in order with the mapped subscription', async () => {
    const calls: string[] = [];
    const sendSubscription = vi.fn(async () => {
      calls.push('bridge');
    });

    const result = await runPushSubscribe({
      requestPermission: async () => {
        calls.push('permission');
        return 'granted';
      },
      getPublicKey: async () => {
        calls.push('key');
        return 'AAEC_f4';
      },
      subscribePushManager: async (applicationServerKey) => {
        calls.push('pushManager');
        expect(Array.from(applicationServerKey)).toEqual([0, 1, 2, 253, 254]);
        return subscription;
      },
      sendSubscription,
    });

    expect(result).toEqual({ outcome: 'subscribed' });
    expect(calls).toEqual(['permission', 'key', 'pushManager', 'bridge']);
    expect(sendSubscription).toHaveBeenCalledWith(subscription);
  });

  it.each(['denied', 'default'])(
    'stops before key lookup when permission is %s',
    async (permission) => {
      const getPublicKey = vi.fn(async () => 'AAEC_f4');
      const subscribePushManager = vi.fn(async () => subscription);
      const sendSubscription = vi.fn(async () => undefined);

      const result = await runPushSubscribe({
        requestPermission: async () => permission,
        getPublicKey,
        subscribePushManager,
        sendSubscription,
      });

      expect(result).toEqual({ outcome: 'permission-not-granted', permission });
      expect(getPublicKey).not.toHaveBeenCalled();
      expect(subscribePushManager).not.toHaveBeenCalled();
      expect(sendSubscription).not.toHaveBeenCalled();
    },
  );

  it('stops before PushManager when the bridge has no public key', async () => {
    const subscribePushManager = vi.fn(async () => subscription);
    const sendSubscription = vi.fn(async () => undefined);

    const result = await runPushSubscribe({
      requestPermission: async () => 'granted',
      getPublicKey: async () => null,
      subscribePushManager,
      sendSubscription,
    });

    expect(result).toEqual({ outcome: 'no-key' });
    expect(subscribePushManager).not.toHaveBeenCalled();
    expect(sendSubscription).not.toHaveBeenCalled();
  });

  it('returns an error when PushManager produces unusable subscription keys', async () => {
    const sendSubscription = vi.fn(async () => undefined);

    const result = await runPushSubscribe({
      requestPermission: async () => 'granted',
      getPublicKey: async () => 'AAEC_f4',
      subscribePushManager: async () => null,
      sendSubscription,
    });

    expect(result).toEqual({
      outcome: 'error',
      message: 'This browser couldn’t prepare device notifications.',
    });
    expect(sendSubscription).not.toHaveBeenCalled();
  });

  it('returns the bridge error message when sending the subscription fails', async () => {
    const result = await runPushSubscribe({
      requestPermission: async () => 'granted',
      getPublicKey: async () => 'AAEC_f4',
      subscribePushManager: async () => subscription,
      sendSubscription: async () => {
        throw new Error('Bridge rejected subscription');
      },
    });

    expect(result).toEqual({
      outcome: 'error',
      message: 'Bridge rejected subscription',
    });
  });
});

describe('runPushUnsubscribe', () => {
  const endpoint = 'https://push.example/subscription/2';

  it('calls both bridge and device removal on success', async () => {
    const removeFromBridge = vi.fn(async () => undefined);
    const localUnsubscribe = vi.fn(async () => true);

    const result = await runPushUnsubscribe({
      endpoint,
      removeFromBridge,
      localUnsubscribe,
    });

    expect(result).toEqual({ outcome: 'unsubscribed' });
    expect(removeFromBridge).toHaveBeenCalledWith(endpoint);
    expect(localUnsubscribe).toHaveBeenCalledOnce();
  });

  it('still attempts device removal when the bridge removal fails', async () => {
    const removeFromBridge = vi.fn(async () => {
      throw new Error('Connection unavailable');
    });
    const localUnsubscribe = vi.fn(async () => true);

    const result = await runPushUnsubscribe({
      endpoint,
      removeFromBridge,
      localUnsubscribe,
    });

    expect(result).toEqual({
      outcome: 'error',
      message: 'Agent connection: Connection unavailable',
    });
    expect(removeFromBridge).toHaveBeenCalledWith(endpoint);
    expect(localUnsubscribe).toHaveBeenCalledOnce();
  });

  it('still attempts bridge removal when device removal fails', async () => {
    const removeFromBridge = vi.fn(async () => undefined);
    const localUnsubscribe = vi.fn(async () => {
      throw new Error('Device removal failed');
    });

    const result = await runPushUnsubscribe({
      endpoint,
      removeFromBridge,
      localUnsubscribe,
    });

    expect(result).toEqual({
      outcome: 'error',
      message: 'This device: Device removal failed',
    });
    expect(removeFromBridge).toHaveBeenCalledWith(endpoint);
    expect(localUnsubscribe).toHaveBeenCalledOnce();
  });
});
