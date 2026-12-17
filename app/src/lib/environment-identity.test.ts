import { describe, expect, it } from 'vitest';
import { classifyEnvironmentIdentity } from './environment-identity';

describe('classifyEnvironmentIdentity', () => {
  it('marks an absent bridge identity as unverified', () => {
    expect(
      classifyEnvironmentIdentity({ id: 'surface', name: 'Surface' }, null),
    ).toBe('unverified');
    expect(classifyEnvironmentIdentity(undefined, undefined)).toBe(
      'unverified',
    );
  });

  it('verifies a reported identity when none was recorded', () => {
    expect(
      classifyEnvironmentIdentity(null, { id: 'surface', name: 'Surface' }),
    ).toBe('verified');
  });

  it('verifies matching identity ids', () => {
    expect(
      classifyEnvironmentIdentity(
        { id: 'surface', name: 'Saved name' },
        { id: 'surface', name: 'Reported name', role: 'primary' },
      ),
    ).toBe('verified');
  });

  it('marks different identity ids as a mismatch', () => {
    expect(
      classifyEnvironmentIdentity(
        { id: 'surface', name: 'Surface' },
        { id: 'other', name: 'Other machine' },
      ),
    ).toBe('mismatch');
  });
});
