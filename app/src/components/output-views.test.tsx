import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { Router } from 'wouter';
import { describe, expect, it, vi } from 'vitest';
import type { HermesOutputContent } from '../lib/hermes-types';
import { MockAdapter } from '../lib/mock-adapter';
import {
  isOutputMissing,
  loadOutputPreview,
  OutputCard,
  OutputPreviewResult,
  OutputsPage,
  RequestOutputsSection,
  type OutputContentReader,
} from './output-views';

const render = (element: Parameters<typeof renderToStaticMarkup>[0]) =>
  renderToStaticMarkup(
    createElement(Router, {
      hook: () =>
        ['/outputs', (_path: string, ..._args: any[]) => undefined] as [
          string,
          (path: string, ...args: any[]) => any,
        ],
      children: element,
    }),
  );

describe('Outputs views', () => {
  it('renders available output metadata and a preview action', async () => {
    const adapter = new MockAdapter();
    const [outputs, requests, capabilities] = await Promise.all([
      adapter.listOutputs(),
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    const html = render(
      createElement(OutputsPage, {
        outputs,
        requests,
        capabilities,
        source: 'demo',
        feed: {
          status: 'demo',
          fetchedAt: '2025-02-18T11:42:00.000Z',
          error: null,
        },
        reader: adapter,
      }),
    );

    expect(html).toContain(
      'Draft the guide: leave the next person a runway · writer',
    );
    expect(
      html.indexOf('Draft the guide: leave the next person a runway · writer'),
    ).toBeLessThan(html.indexOf('Details'));
    expect(html).toContain('Leave the next person a runway');
    expect(html).toContain('By writer · Draft');
    expect(html).toContain('text/plain');
    expect(html).toContain('Open task');
    expect(html).toContain('data-testid="output-preview-button-out-runway"');
    expect(html).toContain('File name');
  });

  it('renders unavailable outputs as recorded metadata without a preview affordance', async () => {
    const adapter = new MockAdapter();
    const [outputs, requests] = await Promise.all([
      adapter.listOutputs(),
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    const missing = outputs.find((output) => !output.available)!;
    const html = render(
      createElement(OutputCard, {
        output: missing,
        request: requests.find((request) => request.id === missing.requestId)!,
        canPreview: true,
        reader: adapter,
      }),
    );

    expect(html).toContain('The file is no longer available');
    expect(html).toContain('text/markdown');
    expect(html).toContain('2.0 KB');
    expect(html).not.toContain('output-preview-button-out-missing-note');
    expect(html).toContain('Open task');
  });

  it('shows capability-off instead of Desktop output data when list is disabled', async () => {
    const adapter = new MockAdapter();
    const [outputs, requests, capabilities] = await Promise.all([
      adapter.listOutputs(),
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    capabilities.outputs.list = false;
    const html = render(
      createElement(OutputsPage, {
        outputs,
        requests,
        capabilities,
        source: 'desktop',
        feed: { status: 'disabled', fetchedAt: null, error: null },
        reader: adapter,
      }),
    );

    expect(html).toContain('This connection doesn’t provide documents.');
    expect(html).toContain('Not available for this connection');
    expect(html).not.toContain('Leave the next person a runway');
  });

  it('does not offer or fetch previews while the preview capability is disabled', async () => {
    const adapter = new MockAdapter();
    const [outputs, requests, capabilities] = await Promise.all([
      adapter.listOutputs(),
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    capabilities.outputs.preview = false;
    const reader: OutputContentReader = { getOutputContent: vi.fn() };
    const html = render(
      createElement(OutputsPage, {
        outputs: [outputs[0]!],
        requests,
        capabilities,
        source: 'desktop',
        feed: {
          status: 'live',
          fetchedAt: '2025-02-18T11:42:00.000Z',
          error: null,
        },
        reader,
      }),
    );

    expect(html).toContain(
      'Document previews aren’t available for this connection.',
    );
    expect(html).not.toContain('output-preview-button-out-runway');
    expect(html).not.toContain('output-preview-content');
    expect(reader.getOutputContent).not.toHaveBeenCalled();
  });

  it('shows an output fetch failure instead of an empty list', async () => {
    const adapter = new MockAdapter();
    const [requests, capabilities] = await Promise.all([
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    const html = render(
      createElement(OutputsPage, {
        outputs: [],
        requests,
        capabilities,
        source: 'desktop',
        feed: {
          status: 'offline',
          fetchedAt: null,
          error: 'The connection refused the request.',
        },
        reader: adapter,
      }),
    );

    expect(html).toContain('Couldn’t load documents');
    expect(html).toContain('The connection refused the request.');
    expect(html).not.toContain('The bridge reported no outputs');
  });

  it('loads content on demand and presents metadata-only and truncation results honestly', async () => {
    const adapter = new MockAdapter();
    const output = (await adapter.listOutputs())[0]!;
    const metadataReader: OutputContentReader = {
      getOutputContent: vi.fn(async () => ({
        content: null,
        preview: null,
        truncated: false,
        previewTruncated: false,
        metadataOnly: true,
        missing: false,
      })),
    };
    const metadataState = await loadOutputPreview(metadataReader, output);
    expect(metadataReader.getOutputContent).toHaveBeenCalledWith(
      output.requestId,
      output.id,
    );
    const metadataHtml = render(
      createElement(OutputPreviewResult, { state: metadataState }),
    );
    expect(metadataHtml).toContain('This file has no text preview.');
    expect(metadataHtml).toContain('In plain terms');
    expect(metadataHtml).toContain(
      'The available details don’t say what this document is about.',
    );

    const truncated: HermesOutputContent = {
      content: 'bounded body',
      preview: 'bounded excerpt',
      truncated: true,
      previewTruncated: true,
      metadataOnly: false,
      missing: false,
    };
    const truncatedReader: OutputContentReader = {
      getOutputContent: vi.fn(async () => truncated),
    };
    const truncatedState = await loadOutputPreview(truncatedReader, output);
    const truncatedHtml = render(
      createElement(OutputPreviewResult, { state: truncatedState }),
    );
    expect(truncatedHtml).toContain('bounded excerpt');
    expect(truncatedHtml).toContain('This preview is shortened.');
    expect(truncatedHtml).toContain(
      'The full document is longer than this preview.',
    );
  });

  it('puts the plain summary before the unchanged full document text', async () => {
    const adapter = new MockAdapter();
    const [output, requests] = await Promise.all([
      adapter.listOutputs(),
      adapter.listRequests(),
    ]);
    const state = {
      status: 'ready' as const,
      content: {
        content: `# Handoff guide

The guide tells the next person what to check first.

## In plain terms
### What this is
A guide for the next person.
### What I did
Prepared the guide.
### What it means
The next step is clear.
### Needs you?
No action is listed.`,
        preview: `# Handoff guide

The guide tells the next person what to check first.

## In plain terms
### What this is
A guide for the next person.
### What I did
Prepared the guide.
### What it means
The next step is clear.
### Needs you?
No action is listed.`,
        truncated: false,
        previewTruncated: false,
        metadataOnly: false,
        missing: false,
      } satisfies HermesOutputContent,
    };
    const html = render(
      createElement(OutputPreviewResult, {
        state,
        output: output.find((item) => item.id === 'out-runway')!,
        request: requests.find((item) => item.id === 'req-writer')!,
      }),
    );

    expect(html.indexOf('In plain terms')).toBeLessThan(
      html.indexOf('Full document'),
    );
    expect(html).toContain(
      'The guide tells the next person what to check first.',
    );
    expect(html).toContain('Prepared the guide.');
    expect(html).toContain('No action is listed.');
    expect(html).toContain('## In plain terms');
  });

  it('turns a missing content response into the recorded-but-missing state', async () => {
    const adapter = new MockAdapter();
    const output = (await adapter.listOutputs()).find(
      (item) => item.available,
    )!;
    const reader: OutputContentReader = {
      getOutputContent: vi.fn(async () => ({
        content: null,
        preview: null,
        truncated: false,
        previewTruncated: false,
        metadataOnly: false,
        missing: true,
      })),
    };
    const state = await loadOutputPreview(reader, output);

    expect(state).toEqual({ status: 'missing' });
    expect(isOutputMissing(output, state)).toBe(true);
  });

  it('renders bridge refusal inline without affecting other output cards', async () => {
    const adapter = new MockAdapter();
    const output = (await adapter.listOutputs())[0]!;
    const reader: OutputContentReader = {
      getOutputContent: vi.fn(async () => {
        throw new Error('The connection refused this file.');
      }),
    };
    const state = await loadOutputPreview(reader, output);
    const errorHtml = render(createElement(OutputPreviewResult, { state }));

    expect(errorHtml).toContain('Couldn’t open this document.');
    expect(errorHtml).toContain('The connection refused this file.');
    expect(errorHtml).toContain('data-testid="output-preview-error"');
  });

  it('shows per-task log and missing outputs in Demo, and fetch failures in Desktop', async () => {
    const adapter = new MockAdapter();
    const [outputs, requests, capabilities] = await Promise.all([
      adapter.listTaskOutputs('req-writer'),
      adapter.listRequests(),
      adapter.getCapabilities(),
    ]);
    const demoHtml = render(
      createElement(RequestOutputsSection, {
        outputs,
        loading: false,
        error: '',
        requests,
        canPreview: capabilities.outputs.preview,
        reader: adapter,
      }),
    );
    const failureHtml = render(
      createElement(RequestOutputsSection, {
        outputs: null,
        loading: false,
        error: 'The connection timed out.',
        requests,
        canPreview: false,
        reader: adapter,
      }),
    );

    expect(demoHtml).toContain('Writer execution log');
    expect(demoHtml).toContain('>log<');
    expect(demoHtml).toContain(
      'The file is no longer available. Saved details remain.',
    );
    expect(failureHtml).toContain('Couldn’t load documents.');
    expect(failureHtml).toContain('The connection timed out.');
    expect(failureHtml).not.toContain('No outputs linked to this request.');
  });
});
