import { describe, expect, it } from 'vitest';
import {
  buildPushEnvironmentInput,
  classifyPushEnvironment,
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
    expect(Array.from(urlBase64ToUint8Array('AAEC_f4'))).toEqual([0, 1, 2, 253, 254]);
    expect(Array.from(urlBase64ToUint8Array('-_8'))).toEqual([251, 255]);
  });
});

describe('classifyPushEnvironment', () => {
  it('returns ready for a supported desktop browser', () => {
    expect(classifyPushEnvironment(supportedDesktop)).toBe('ready');
  });

  it('returns unsupported when a non-iOS browser lacks PushManager', () => {
    expect(classifyPushEnvironment({ ...supportedDesktop, hasPushManager: false })).toBe('unsupported');
  });

  it('returns the install guidance state for iOS browser tabs with missing APIs', () => {
    expect(classifyPushEnvironment({
      ...supportedDesktop,
      hasServiceWorker: false,
      hasPushManager: false,
      hasNotification: false,
      isIOS: true,
    })).toBe('ios-browser-tab');
  });

  it('returns the install guidance state for iOS browser tabs even when APIs exist', () => {
    expect(classifyPushEnvironment({ ...supportedDesktop, isIOS: true })).toBe('ios-browser-tab');
  });

  it('returns ready for an installed iOS PWA with the required APIs', () => {
    expect(classifyPushEnvironment({
      ...supportedDesktop,
      isIOS: true,
      isStandalone: true,
    })).toBe('ready');
  });
});

describe('buildPushEnvironmentInput', () => {
  it('detects iPadOS desktop user agents with touch support and standalone mode', () => {
    const input = buildPushEnvironmentInput(
      {
        matchMedia: (query) => ({ matches: query === '(display-mode: standalone)' }),
        PushManager: {},
        Notification: {},
      },
      {
        serviceWorker: {},
        userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15) AppleWebKit/605.1.15',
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
