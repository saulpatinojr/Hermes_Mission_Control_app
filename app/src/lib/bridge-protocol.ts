// The connection's software reports a contract version in its public health
// response (`protocol_version`, one integer; see bridge/README.md, "Protocol
// version"). The number rises whenever a change would break an app written
// for the previous value. This app was built for the version below.
//
// The check only informs. A connection that predates the version field still
// works with this app, and one that is newer may still work for most things,
// so neither is cut off; the person is told which side to update.

/** The contract version this app was built for. */
export const SUPPORTED_BRIDGE_PROTOCOL = 1;

export type BridgeProtocolState =
  /** The connection speaks the version this app was built for. */
  | 'compatible'
  /** The connection reported no version, or one lower than this app's. */
  | 'connection-older'
  /** The connection reported a higher version than this app was built for. */
  | 'connection-newer';

export type BridgeProtocolStatus = {
  state: BridgeProtocolState;
  /** The version the connection reported, or null when it reported none. */
  reported: number | null;
  supported: number;
  /** Plain-language advice, or null when nothing needs doing. */
  notice: string | null;
};

/**
 * The version in a health payload, or null when it is missing or is not a
 * whole number of at least 1. Anything else is treated as "no version" rather
 * than guessed at.
 */
export function reportedBridgeProtocol(payload: unknown): number | null {
  if (typeof payload !== 'object' || payload === null) return null;
  const value = (payload as Record<string, unknown>).protocol_version;
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 1
    ? value
    : null;
}

export function classifyBridgeProtocol(
  reported: number | null,
  supported: number = SUPPORTED_BRIDGE_PROTOCOL,
): BridgeProtocolStatus {
  if (reported === supported)
    return { state: 'compatible', reported, supported, notice: null };
  if (reported !== null && reported > supported)
    return {
      state: 'connection-newer',
      reported,
      supported,
      notice:
        'This connection runs newer software than this app was built for. Update the app; some things may not work until you do.',
    };
  return {
    state: 'connection-older',
    reported,
    supported,
    notice:
      'This connection runs older software than this app expects. It should still work; update the connection’s software when you can.',
  };
}
