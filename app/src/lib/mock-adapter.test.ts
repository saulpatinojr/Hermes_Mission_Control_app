import { afterEach, describe, expect, it, vi } from 'vitest';
import { MockAdapter } from './mock-adapter';

afterEach(() => {
  vi.unstubAllGlobals();
});

describe('MockAdapter', () => {
  it('serves the sample dataset without making network requests', async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    const adapter = new MockAdapter();

    await adapter.connect();
    const [requests, agents, outputs, health] = await Promise.all([
      adapter.listRequests(),
      adapter.listAgents(),
      adapter.listOutputs(),
      adapter.getHealth(),
    ]);

    expect(requests).toHaveLength(8);
    expect(agents.map(({ name }) => name)).toEqual(['strategist', 'writer', 'editor', 'social', 'default']);
    expect(outputs).toHaveLength(2);
    expect(health).toMatchObject({ state: 'healthy', simulated: true });
    expect(fetchMock).not.toHaveBeenCalled();
  });
});
