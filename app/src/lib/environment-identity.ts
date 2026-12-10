import type {
  HermesEnvironmentIdentity,
  HermesEnvironmentIdentityState,
} from './hermes-types';

export function classifyEnvironmentIdentity(
  recorded: HermesEnvironmentIdentity | null | undefined,
  reported: HermesEnvironmentIdentity | null | undefined,
): HermesEnvironmentIdentityState {
  if (!reported) return 'unverified';
  if (!recorded) return 'verified';
  return recorded.id === reported.id ? 'verified' : 'mismatch';
}
