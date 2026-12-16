import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it, vi } from 'vitest';
import type {
  HermesAgent,
  HermesCapabilities,
  HermesRequestStatus,
} from '../lib/hermes-types';
import type { DesktopWriteAdapter } from '../lib/desktop-adapter';
import {
  buildEnvironmentWriteConfirmation,
  DesktopNewRequestForm,
  DesktopPhaseTwoControls,
} from './desktop-phase-two-controls';
import { IdempotencyKeyLease } from '../lib/idempotency-key';

const allRequestWrites: HermesCapabilities['requests'] = {
  read: true,
  create: true,
  comment: true,
  reassign: true,
  block: true,
  unblock: true,
  complete: false,
  archive: true,
};

const noRequestWrites: HermesCapabilities['requests'] = {
  read: true,
  create: false,
  comment: false,
  reassign: false,
  block: false,
  unblock: false,
  complete: false,
  archive: false,
};

const commentOnlyRequestWrites: HermesCapabilities['requests'] = {
  ...noRequestWrites,
  comment: true,
};

const holdAndCommentRequestWrites: HermesCapabilities['requests'] = {
  ...commentOnlyRequestWrites,
  block: true,
};

const agents: HermesAgent[] = [
  {
    name: 'editor',
    role: 'Editorial review',
    description: 'Reviews drafts.',
    availability: 'available',
    currentRequestId: null,
  },
];

const adapter: DesktopWriteAdapter = {
  createTask: vi.fn(async () => 'task-1'),
  comment: vi.fn(async () => undefined),
  block: vi.fn(async () => undefined),
  unblock: vi.fn(async () => undefined),
  stop: vi.fn(async () => ({
    terminationMethod: 'reclaim_then_block',
    finalStatus: 'blocked',
  })),
  assign: vi.fn(async () => undefined),
  archive: vi.fn(async () => undefined),
};

const perform = vi.fn(async () => 'success' as const);

describe('Phase 2 control visibility', () => {
  it('includes the target environment in write confirmations', () => {
    expect(buildEnvironmentWriteConfirmation('Hold this task', 'Surface')).toBe(
      'Hold this task on Surface?',
    );
  });

  it('shows the identity mismatch warning when capabilities suppress every write control', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        identityMismatch: true,
        stopEnabled: false,
        capabilities: noRequestWrites,
        requestId: 'task-1',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter: null,
        perform,
      }),
    );

    expect(html).toContain('phase2-identity-mismatch-note');
    expect(html).toContain(
      'Controls are off because this connection doesn’t match the saved connection details.',
    );
    expect(html).not.toContain('phase2-action-hold');
  });

  it('renders no Request Detail controls when Desktop write capabilities are false', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: false,
        capabilities: noRequestWrites,
        requestId: 'task-1',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toBe('');
    expect(html).not.toContain('phase2-control-surface');

    const createHtml = renderToStaticMarkup(
      createElement(DesktopNewRequestForm, {
        source: 'desktop',
        isLive: true,
        canCreate: noRequestWrites.create,
        agents,
        adapter,
        perform,
      }),
    );
    expect(createHtml).toBe('');
  });

  it('renders only the Comment composer for LIVE Desktop when Comment is the sole enabled write', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: false,
        capabilities: commentOnlyRequestWrites,
        requestId: 'task-1',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('phase2-control-surface');
    expect(html).toContain('phase2-comment-input');
    expect(html).toContain('phase2-action-comment');
    expect(html).not.toContain('phase2-action-hold');
    expect(html).not.toContain('phase2-action-retry');
    expect(html).not.toContain('phase2-action-withdraw');
    expect(html).not.toContain('phase2-action-reassign');
    expect(html).not.toContain('phase2-action-approve-resume');
    expect(html).not.toContain('phase2-new-request');
  });

  it('renders Hold while keeping Stop and the other disabled write controls hidden', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: false,
        capabilities: holdAndCommentRequestWrites,
        requestId: 'task-1',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('phase2-action-hold');
    expect(html).toContain('phase2-action-comment');
    expect(html).not.toContain('phase2-action-stop');
    expect(html).not.toContain('phase2-action-retry');
    expect(html).not.toContain('phase2-action-approve-resume');
    expect(html).not.toContain('phase2-action-reassign');
    expect(html).not.toContain('phase2-action-withdraw');
  });

  it('does not render Stop for a running task while the Stop capability is false', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: false,
        capabilities: holdAndCommentRequestWrites,
        requestId: 'task-running',
        requestStatus: 'running',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('phase2-action-comment');
    expect(html).not.toContain('phase2-action-stop');
    expect(html).not.toContain('phase2-action-hold');
    expect(html).not.toContain('phase2-action-retry');
    expect(html).not.toContain('phase2-action-approve-resume');
    expect(html).not.toContain('phase2-action-reassign');
    expect(html).not.toContain('phase2-action-withdraw');
  });

  it('renders Stop as a distinct action only when the Stop capability is enabled', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: true,
        capabilities: holdAndCommentRequestWrites,
        requestId: 'task-running',
        requestStatus: 'running',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('phase2-action-stop');
    expect(html).toContain('btn-stop');
    expect(html).not.toContain('phase2-action-hold');
  });

  it('keeps Approve & resume hidden for review-required tasks while unblock is unsupported', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: false,
        capabilities: holdAndCommentRequestWrites,
        requestId: 'task-review',
        requestStatus: 'blocked',
        requestAssignee: 'editor',
        reviewReason: 'Owner approval is needed.',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('Waiting for your review');
    expect(html).toContain('phase2-action-comment');
    expect(html).not.toContain('phase2-action-approve-resume');
    expect(html).not.toContain('phase2-action-stop');
    expect(html).not.toContain('phase2-action-withdraw');
    expect(html).not.toContain('phase2-action-reassign');
  });

  it('reuses an idempotency key until the submission is acknowledged and reset', () => {
    const generate = vi
      .fn()
      .mockReturnValueOnce('submission-1')
      .mockReturnValueOnce('submission-2');
    const lease = new IdempotencyKeyLease(generate);

    expect(lease.getOrCreate()).toBe('submission-1');
    expect(lease.getOrCreate()).toBe('submission-1');
    expect(generate).toHaveBeenCalledTimes(1);
    lease.reset();
    expect(lease.getOrCreate()).toBe('submission-2');
    expect(generate).toHaveBeenCalledTimes(2);
  });

  it('never renders Phase 2 Request Detail or New Request controls in Demo mode', () => {
    const detailHtml = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'demo',
        isLive: true,
        stopEnabled: true,
        capabilities: allRequestWrites,
        requestId: 'req-demo',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );
    const createHtml = renderToStaticMarkup(
      createElement(DesktopNewRequestForm, {
        source: 'demo',
        isLive: true,
        canCreate: true,
        agents,
        adapter,
        perform,
      }),
    );

    expect(detailHtml).toBe('');
    expect(createHtml).toBe('');
    expect(`${detailHtml}${createHtml}`).not.toContain('phase2-');
  });

  it('keeps Desktop write controls hidden unless the board connection is LIVE', () => {
    const detailHtml = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: false,
        stopEnabled: true,
        capabilities: allRequestWrites,
        requestId: 'task-1',
        requestStatus: 'todo',
        requestAssignee: 'editor',
        agents,
        adapter,
        perform,
      }),
    );
    const createHtml = renderToStaticMarkup(
      createElement(DesktopNewRequestForm, {
        source: 'desktop',
        isLive: false,
        canCreate: true,
        agents,
        adapter,
        perform,
      }),
    );

    expect(detailHtml).toBe('');
    expect(createHtml).toBe('');
  });

  it('shows Awaiting review with only the supported review actions', () => {
    const html = renderToStaticMarkup(
      createElement(DesktopPhaseTwoControls, {
        source: 'desktop',
        isLive: true,
        stopEnabled: true,
        capabilities: allRequestWrites,
        requestId: 'task-1',
        requestStatus: 'blocked',
        requestAssignee: 'editor',
        reviewReason: 'Owner approval is needed.',
        agents,
        adapter,
        perform,
      }),
    );

    expect(html).toContain('Waiting for your review');
    expect(html).toContain('Owner approval is needed.');
    expect(html).toContain('phase2-action-comment');
    expect(html).toContain('phase2-action-approve-resume');
    expect(html).not.toContain('phase2-action-hold');
    expect(html).not.toContain('phase2-action-withdraw');
    expect(html).not.toContain('phase2-action-reassign');
  });

  it('renders the complete Phase 2 control set across Desktop task states', () => {
    const renderDetail = (
      requestStatus: HermesRequestStatus,
      reviewReason?: string,
    ) =>
      renderToStaticMarkup(
        createElement(DesktopPhaseTwoControls, {
          source: 'desktop',
          isLive: true,
          stopEnabled: true,
          capabilities: allRequestWrites,
          requestId: `task-${requestStatus}`,
          requestStatus,
          requestAssignee: 'editor',
          reviewReason,
          agents,
          adapter,
          perform,
        }),
      );
    const todoHtml = renderDetail('todo');
    const runningHtml = renderDetail('running');
    const blockedHtml = renderDetail('blocked');
    const reviewHtml = renderDetail('blocked', 'Owner approval is needed.');
    const createHtml = renderToStaticMarkup(
      createElement(DesktopNewRequestForm, {
        source: 'desktop',
        isLive: true,
        canCreate: allRequestWrites.create,
        agents,
        adapter,
        perform,
      }),
    );

    expect(todoHtml).toContain('phase2-action-comment');
    expect(todoHtml).toContain('phase2-action-hold');
    expect(todoHtml).toContain('phase2-action-reassign');
    expect(todoHtml).toContain('phase2-action-withdraw');
    expect(runningHtml).toContain('phase2-action-stop');
    expect(blockedHtml).toContain('phase2-action-retry');
    expect(reviewHtml).toContain('phase2-action-approve-resume');
    expect(createHtml).toContain('phase2-new-request');
    expect(createHtml).toContain('New task');
  });
});
