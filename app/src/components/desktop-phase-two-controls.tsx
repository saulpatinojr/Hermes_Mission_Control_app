import { useEffect, useState, useRef, type FormEvent } from 'react';
import {
  Archive,
  CheckCircle2,
  MessageSquare,
  ShieldAlert,
  UserRound,
  RotateCcw,
  Square,
} from 'lucide-react';
import type {
  HermesAgent,
  HermesCapabilities,
  HermesRequestStatus,
} from '../lib/hermes-types';
import type {
  DesktopCreateTaskInput,
  DesktopStopEvidence,
  DesktopWriteAdapter,
} from '../lib/desktop-adapter';
import { IdempotencyKeyLease } from '../lib/idempotency-key';

export type DesktopActionResult = 'success' | 'cancelled' | 'failed';

export type DesktopActionSuccessMessage =
  string | ((result: unknown) => string);

export type DesktopActionPerformer = (
  action: () => Promise<unknown>,
  confirmation: string,
  successMessage: DesktopActionSuccessMessage,
) => Promise<DesktopActionResult>;

export function buildEnvironmentWriteConfirmation(
  action: string,
  environmentName: string,
): string {
  return `${action} on ${environmentName}?`;
}

type DesktopPhaseTwoControlsProps = {
  source: 'demo' | 'desktop';
  isLive: boolean;
  environmentName?: string;
  identityMismatch?: boolean;
  stopEnabled: boolean;
  capabilities: HermesCapabilities['requests'];
  requestId: string;
  requestStatus: HermesRequestStatus;
  requestAssignee: string;
  reviewReason?: string | null;
  agents: HermesAgent[];
  adapter: DesktopWriteAdapter | null;
  perform: DesktopActionPerformer;
};

export function DesktopPhaseTwoControls({
  source,
  isLive,
  environmentName = 'Your agents',
  identityMismatch = false,
  stopEnabled,
  capabilities,
  requestId,
  requestStatus,
  requestAssignee,
  reviewReason,
  agents,
  adapter,
  perform,
}: DesktopPhaseTwoControlsProps) {
  const [comment, setComment] = useState('');
  const [holdReason, setHoldReason] = useState('');
  const [assignee, setAssignee] = useState(requestAssignee);
  const [busy, setBusy] = useState(false);

  useEffect(() => setAssignee(requestAssignee), [requestId, requestAssignee]);

  const awaitingReview =
    requestStatus === 'blocked' && Boolean(reviewReason?.trim());
  const canHold =
    capabilities.block && ['triage', 'todo', 'ready'].includes(requestStatus);
  const canRetry =
    capabilities.unblock && requestStatus === 'blocked' && !awaitingReview;
  const canWithdraw =
    capabilities.archive && !['archived', 'done'].includes(requestStatus);
  const canReassign = capabilities.reassign && agents.length > 0;
  const canComment = capabilities.comment;
  const hasActions = awaitingReview
    ? canComment || capabilities.unblock
    : canHold ||
      canRetry ||
      canWithdraw ||
      canReassign ||
      canComment ||
      (stopEnabled && requestStatus === 'running');

  const runAction = async (
    action: () => Promise<unknown>,
    confirmation: string,
    successMessage: DesktopActionSuccessMessage,
  ): Promise<DesktopActionResult> => {
    if (busy) return 'failed';
    setBusy(true);
    try {
      return await perform(action, confirmation, successMessage);
    } finally {
      setBusy(false);
    }
  };

  const submitComment = async (event: FormEvent) => {
    event.preventDefault();
    if (!adapter || !comment.trim()) return;
    const result = await runAction(
      () => adapter.comment(requestId, comment, 'Mission Control'),
      buildEnvironmentWriteConfirmation(
        'Add this comment to the task',
        environmentName,
      ),
      'Comment added. Task updated.',
    );
    if (result === 'success') setComment('');
  };

  const submitHold = async (event: FormEvent) => {
    event.preventDefault();
    if (!adapter || !holdReason.trim()) return;
    await runAction(
      () => adapter.block(requestId, holdReason),
      `${buildEnvironmentWriteConfirmation('Hold this task', environmentName)} Reason: ${holdReason.trim()}`,
      'Task put on hold.',
    );
  };

  const submitAssignment = async (event: FormEvent) => {
    event.preventDefault();
    if (!adapter || !assignee || assignee === requestAssignee) return;
    await runAction(
      () => adapter.assign(requestId, assignee),
      buildEnvironmentWriteConfirmation(
        `Reassign this task to ${assignee}`,
        environmentName,
      ),
      'Assigned agent updated.',
    );
  };

  if (source !== 'desktop') return null;
  if (identityMismatch)
    return (
      <section
        className="panel phase-two-controls phase-two-identity-note"
        data-testid="phase2-identity-mismatch-note"
        role="status"
      >
        <strong>
          Controls are off because this connection doesn’t match the saved
          connection details.
        </strong>
      </section>
    );
  if (!isLive || !adapter || !hasActions) return null;

  return (
    <section
      className={`panel phase-two-controls${awaitingReview ? ' phase-two-review' : ''}`}
      data-testid="phase2-control-surface"
    >
      {awaitingReview ? (
        <>
          <div className="panel-heading">
            <div className="panel-title">Waiting for your review</div>
            <span className="status-badge status-blocked">
              NEEDS YOUR REVIEW
            </span>
          </div>
          <div className="panel-content">
            <p className="review-reason" data-testid="phase2-review-reason">
              {reviewReason}
            </p>
            {canComment && (
              <CommentComposer
                value={comment}
                onChange={setComment}
                onSubmit={submitComment}
                disabled={busy}
              />
            )}
            {capabilities.unblock && (
              <button
                className="btn btn-primary"
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(
                    () => adapter.unblock(requestId),
                    buildEnvironmentWriteConfirmation(
                      'Approve this review and continue the task',
                      environmentName,
                    ),
                    'Review approved.',
                  )
                }
                data-testid="phase2-action-approve-resume"
              >
                <CheckCircle2 size={14} /> Approve and continue
              </button>
            )}
          </div>
        </>
      ) : (
        <>
          <div className="panel-heading">
            <div className="panel-title">Task controls</div>
            <ShieldAlert size={14} color="#d8ad71" />
          </div>
          <div className="panel-content phase-two-action-list">
            {canHold && (
              <form onSubmit={submitHold} className="phase-two-inline-form">
                <label
                  className="section-label"
                  htmlFor={`phase2-hold-reason-${requestId}`}
                >
                  Why should this task wait?
                </label>
                <input
                  id={`phase2-hold-reason-${requestId}`}
                  className="input"
                  value={holdReason}
                  onChange={(event) => setHoldReason(event.target.value)}
                  placeholder="Add a short reason"
                  required
                  data-testid="phase2-hold-reason"
                />
                <button
                  className="btn"
                  type="submit"
                  disabled={busy || !holdReason.trim()}
                  data-testid="phase2-action-hold"
                >
                  <ShieldAlert size={14} /> Put on hold
                </button>
              </form>
            )}
            {requestStatus === 'running' && stopEnabled && (
              <button
                className="btn btn-stop"
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(
                    () => adapter.stop(requestId),
                    `${buildEnvironmentWriteConfirmation('Stop work on this task', environmentName)} This stops the agent. Put on hold only pauses the task.`,
                    (result) => {
                      const evidence = result as DesktopStopEvidence;
                      return `Work stopped. Details: the connection reported ${evidence.finalStatus}; stop method ${evidence.terminationMethod}.`;
                    },
                  )
                }
                data-testid="phase2-action-stop"
              >
                <Square size={13} fill="currentColor" /> Stop work
              </button>
            )}
            {canRetry && (
              <button
                className="btn"
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(
                    () => adapter.unblock(requestId),
                    buildEnvironmentWriteConfirmation(
                      'Try this stuck task again',
                      environmentName,
                    ),
                    'Task resumed.',
                  )
                }
                data-testid="phase2-action-retry"
              >
                <RotateCcw size={14} /> Try again
              </button>
            )}
            {canWithdraw && (
              <button
                className="btn btn-danger"
                type="button"
                disabled={busy}
                onClick={() =>
                  void runAction(
                    () => adapter.archive(requestId),
                    buildEnvironmentWriteConfirmation(
                      'Put this task away',
                      environmentName,
                    ),
                    'Task put away.',
                  )
                }
                data-testid="phase2-action-withdraw"
              >
                <Archive size={14} /> Put away
              </button>
            )}
            {canReassign && (
              <form
                onSubmit={submitAssignment}
                className="phase-two-inline-form"
              >
                <label
                  className="section-label"
                  htmlFor={`phase2-assignee-${requestId}`}
                >
                  Assigned agent
                </label>
                <select
                  id={`phase2-assignee-${requestId}`}
                  className="select"
                  value={assignee}
                  onChange={(event) => setAssignee(event.target.value)}
                  disabled={busy}
                  data-testid="phase2-assignee"
                >
                  {agents.map((agent) => (
                    <option key={agent.name} value={agent.name}>
                      {agent.name} · {agent.role}
                    </option>
                  ))}
                </select>
                <button
                  className="btn"
                  type="submit"
                  disabled={busy || assignee === requestAssignee}
                  data-testid="phase2-action-reassign"
                >
                  <UserRound size={14} /> Change agent
                </button>
              </form>
            )}
            {canComment && (
              <CommentComposer
                value={comment}
                onChange={setComment}
                onSubmit={submitComment}
                disabled={busy}
              />
            )}
          </div>
        </>
      )}
    </section>
  );
}

function CommentComposer({
  value,
  onChange,
  onSubmit,
  disabled,
}: {
  value: string;
  onChange: (value: string) => void;
  onSubmit: (event: FormEvent) => void;
  disabled: boolean;
}) {
  return (
    <form onSubmit={onSubmit} className="phase-two-comment">
      <label className="section-label" htmlFor="phase2-comment">
        Comment
      </label>
      <textarea
        id="phase2-comment"
        className="textarea"
        value={value}
        onChange={(event) => onChange(event.target.value)}
        placeholder="Add context for the agent or reviewer…"
        required
        disabled={disabled}
        data-testid="phase2-comment-input"
      />
      <button
        className="btn btn-primary"
        type="submit"
        disabled={disabled || !value.trim()}
        data-testid="phase2-action-comment"
      >
        <MessageSquare size={13} /> Comment
      </button>
    </form>
  );
}

type DesktopNewRequestFormProps = {
  source: 'demo' | 'desktop';
  isLive: boolean;
  environmentName?: string;
  canCreate: boolean;
  agents: HermesAgent[];
  adapter: DesktopWriteAdapter | null;
  perform: DesktopActionPerformer;
};

export function DesktopNewRequestForm({
  source,
  isLive,
  environmentName = 'Your agents',
  canCreate,
  agents,
  adapter,
  perform,
}: DesktopNewRequestFormProps) {
  const [open, setOpen] = useState(false);
  const [title, setTitle] = useState('');
  const [assignee, setAssignee] = useState(agents[0]?.name ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [attempted, setAttempted] = useState(false);
  const idempotencyKeyRef = useRef<IdempotencyKeyLease | null>(null);
  if (!idempotencyKeyRef.current)
    idempotencyKeyRef.current = new IdempotencyKeyLease();

  useEffect(() => {
    if (!agents.some((agent) => agent.name === assignee))
      setAssignee(agents[0]?.name ?? '');
  }, [agents, assignee]);

  if (source !== 'desktop' || !isLive || !canCreate || !adapter) return null;

  const reset = () => {
    setTitle('');
    setAssignee(agents[0]?.name ?? '');
    setError('');
    setAttempted(false);
    idempotencyKeyRef.current?.reset();
    setOpen(false);
  };

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!title.trim() || !assignee || busy) return;
    const keyLease = idempotencyKeyRef.current;
    if (!keyLease) return;
    const input: DesktopCreateTaskInput = {
      title: title.trim(),
      assignee,
      idempotencyKey: keyLease.getOrCreate(),
    };
    setBusy(true);
    setError('');
    try {
      const result = await perform(
        () => adapter.createTask(input),
        `Create “${input.title}” assigned to ${input.assignee}?`,
        'Task created. Connection updated.',
      );
      if (result === 'success') {
        reset();
      } else if (result === 'failed') {
        setAttempted(true);
        setError(
          'The task may have been created. Try again to avoid making a duplicate.',
        );
      } else {
        if (!attempted) keyLease.reset();
      }
    } catch (reason) {
      setAttempted(true);
      setError(
        reason instanceof Error
          ? reason.message
          : 'The task couldn’t be created.',
      );
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <button
        className="btn btn-primary"
        type="button"
        onClick={() => setOpen(true)}
        data-testid="phase2-new-request"
      >
        New task
      </button>
      {open && (
        <div
          className="dialog-backdrop"
          role="presentation"
          onMouseDown={(event) =>
            event.target === event.currentTarget && setOpen(false)
          }
        >
          <form
            className="dialog"
            onSubmit={submit}
            aria-labelledby="phase2-create-title"
            data-testid="phase2-new-request-form"
          >
            <div className="dialog-head">
              <div>
                <div className="eyebrow">New task · connected agents</div>
                <h2 className="dialog-title" id="phase2-create-title">
                  New task
                </h2>
              </div>
              <button
                type="button"
                className="btn btn-quiet btn-sm"
                onClick={() => setOpen(false)}
                aria-label="Close request form"
                data-testid="phase2-close-new-request"
              >
                ×
              </button>
            </div>
            <p className="tiny muted" data-testid="phase2-create-target">
              Connection: <strong>{environmentName}</strong>
            </p>
            <div className="field">
              <label htmlFor="phase2-task-title">Title</label>
              <input
                id="phase2-task-title"
                className="input"
                value={title}
                onChange={(event) => setTitle(event.target.value)}
                required
                maxLength={160}
                disabled={busy || attempted}
                placeholder="What needs to get done?"
                data-testid="phase2-task-title"
              />
            </div>
            <div className="field">
              <label htmlFor="phase2-task-assignee">Assigned agent</label>
              <select
                id="phase2-task-assignee"
                className="select"
                value={assignee}
                onChange={(event) => setAssignee(event.target.value)}
                disabled={busy || attempted || !agents.length}
                required
                data-testid="phase2-task-assignee"
              >
                {agents.map((agent) => (
                  <option key={agent.name} value={agent.name}>
                    {agent.name} · {agent.role}
                  </option>
                ))}
              </select>
            </div>
            {error && (
              <div
                className="settings-error"
                role="alert"
                data-testid="phase2-create-error"
              >
                {error}
              </div>
            )}
            {attempted && (
              <button
                className="btn btn-quiet btn-sm"
                type="button"
                onClick={() => {
                  if (
                    window.confirm(
                      'Discard this uncertain task? If the connection accepted it, starting over could create a duplicate.',
                    )
                  )
                    reset();
                }}
                data-testid="phase2-discard-submission"
              >
                Discard and start over
              </button>
            )}
            <div className="dialog-actions">
              <button
                type="button"
                className="btn"
                onClick={() => setOpen(false)}
                disabled={busy}
              >
                Cancel
              </button>
              <button
                type="submit"
                className="btn btn-primary"
                disabled={busy || !title.trim() || !assignee || !agents.length}
                data-testid="phase2-submit-request"
              >
                {busy ? 'Sending…' : attempted ? 'Try again' : 'Create task'}
              </button>
            </div>
          </form>
        </div>
      )}
    </>
  );
}
