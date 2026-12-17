import { describe, expect, it } from 'vitest';
import {
  SUPPORTED_BRIDGE_PROTOCOL,
  classifyBridgeProtocol,
  reportedBridgeProtocol,
} from './bridge-protocol';

describe('reportedBridgeProtocol', () => {
  it('reads a whole number of at least 1', () => {
    expect(reportedBridgeProtocol({ ok: true, protocol_version: 1 })).toBe(1);
    expect(reportedBridgeProtocol({ protocol_version: 7 })).toBe(7);
  });

  it('treats a missing or malformed version as no version', () => {
    for (const payload of [
      null,
      undefined,
      'text',
      [],
      {},
      { protocol_version: null },
      { protocol_version: '1' },
      { protocol_version: true },
      { protocol_version: 0 },
      { protocol_version: -1 },
      { protocol_version: 1.5 },
      { protocol_version: Number.NaN },
      { protocol_version: Number.POSITIVE_INFINITY },
      { protocol_version: 2 ** 60 },
      { protocolVersion: 1 },
    ])
      expect(reportedBridgeProtocol(payload)).toBeNull();
  });
});

describe('classifyBridgeProtocol', () => {
  it('is compatible, with nothing to say, when the versions match', () => {
    expect(classifyBridgeProtocol(SUPPORTED_BRIDGE_PROTOCOL)).toEqual({
      state: 'compatible',
      reported: SUPPORTED_BRIDGE_PROTOCOL,
      supported: SUPPORTED_BRIDGE_PROTOCOL,
      notice: null,
    });
  });

  it('calls a connection with no version older and says to update it', () => {
    const status = classifyBridgeProtocol(null);
    expect(status.state).toBe('connection-older');
    expect(status.reported).toBeNull();
    expect(status.notice).toMatch(/older software/);
    expect(status.notice).toMatch(/should still work/);
  });

  it('calls a lower version older', () => {
    expect(classifyBridgeProtocol(1, 3).state).toBe('connection-older');
    expect(classifyBridgeProtocol(2, 3).reported).toBe(2);
  });

  it('calls a higher version newer and says to update the app', () => {
    const status = classifyBridgeProtocol(SUPPORTED_BRIDGE_PROTOCOL + 1);
    expect(status.state).toBe('connection-newer');
    expect(status.notice).toMatch(/Update the app/);
  });

  it('never mentions a token, an address or a version number in its advice', () => {
    for (const reported of [null, 1, 2, 99]) {
      const notice = classifyBridgeProtocol(reported, 2).notice ?? '';
      expect(notice).not.toMatch(/token|https?:|\d/i);
    }
  });
});
