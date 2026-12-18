import { useMemo, useState } from 'react';
import { AlertCircle, ArrowUpRight, FileText, Eye } from 'lucide-react';
import { Link } from 'wouter';
import {
  deriveDocumentTitle,
  derivePlainDocumentSummary,
  documentStatusLabel,
  feedStatusLabel,
} from '../lib/plain-language';
import type {
  HermesCapabilities,
  HermesOutput,
  HermesOutputContent,
  HermesRequest,
} from '../lib/hermes-types';

export type OutputContentReader = {
  getOutputContent(
    requestId: string,
    outputId: string,
  ): Promise<HermesOutputContent>;
};

export type OutputFeedState = {
  status: 'live' | 'cached' | 'offline' | 'demo' | 'disabled';
  fetchedAt: string | null;
  error: string | null;
};

export type OutputPreviewState =
  | { status: 'idle' }
  | { status: 'loading' }
  | { status: 'ready'; content: HermesOutputContent }
  | { status: 'missing' }
  | { status: 'error'; message: string };

export async function loadOutputPreview(
  reader: OutputContentReader,
  output: HermesOutput,
): Promise<OutputPreviewState> {
  if (!output.available) return { status: 'missing' };
  try {
    const content = await reader.getOutputContent(output.requestId, output.id);
    return content.missing
      ? { status: 'missing' }
      : { status: 'ready', content };
  } catch (error) {
    return {
      status: 'error',
      message:
        error instanceof Error
          ? error.message
          : 'The document couldn’t be opened.',
    };
  }
}

export function isOutputMissing(
  output: HermesOutput,
  previewState: OutputPreviewState,
) {
  return !output.available || previewState.status === 'missing';
}

export function OutputPreviewResult({
  state,
  request = null,
  output = null,
}: {
  state: OutputPreviewState;
  request?: HermesRequest | null;
  output?: HermesOutput | null;
}) {
  if (state.status === 'idle') return null;
  if (state.status === 'loading')
    return (
      <div className="output-preview-result" role="status">
        Loading preview…
      </div>
    );
  if (state.status === 'missing') return null;
  if (state.status === 'error') {
    return (
      <div
        className="output-preview-error"
        role="status"
        data-testid="output-preview-error"
      >
        <span>Couldn’t open this document.</span>
        <details>
          <summary>Details</summary>
          <span>{state.message}</span>
        </details>
      </div>
    );
  }
  const previewText = state.content.metadataOnly
    ? null
    : (state.content.preview ?? state.content.content);
  const summary = derivePlainDocumentSummary({
    filename: output?.title ?? '',
    taskTitle: request?.title,
    taskStatus: request?.status,
    agentName: output?.producingAgent,
    content: previewText,
  });
  return (
    <div className="output-preview-result" data-testid="output-preview-content">
      <section
        className="output-plain-summary"
        aria-label="Plain-language summary"
      >
        <h2>In plain terms</h2>
        <dl>
          <div>
            <dt>What this is</dt>
            <dd>{summary.whatThisIs}</dd>
          </div>
          <div>
            <dt>What the agent did</dt>
            <dd>{summary.whatIDid}</dd>
          </div>
          <div>
            <dt>What it means</dt>
            <dd>{summary.whatItMeans}</dd>
          </div>
          <div>
            <dt>Needs you?</dt>
            <dd>{summary.needsYou}</dd>
          </div>
        </dl>
      </section>
      <h3 className="output-full-document-title">Full document</h3>
      {state.content.metadataOnly ? (
        <span
          className="output-metadata-only"
          data-testid="output-metadata-only"
        >
          This file has no text preview.
        </span>
      ) : previewText ? (
        <pre>{previewText}</pre>
      ) : (
        <span>No text preview is available.</span>
      )}
      {state.content.previewTruncated && (
        <span
          className="output-truncation"
          data-testid="output-preview-truncated"
        >
          This preview is shortened.
        </span>
      )}
      {state.content.truncated && (
        <span
          className="output-truncation"
          data-testid="output-content-truncated"
        >
          The full document is longer than this preview.
        </span>
      )}
    </div>
  );
}

export function OutputCard({
  output,
  request,
  canPreview,
  reader,
}: {
  output: HermesOutput;
  request: HermesRequest | null;
  canPreview: boolean;
  reader: OutputContentReader;
}) {
  const [previewState, setPreviewState] = useState<OutputPreviewState>({
    status: 'idle',
  });
  const missing = isOutputMissing(output, previewState);
  const loadedContent =
    previewState.status === 'ready' && !previewState.content.metadataOnly
      ? (previewState.content.preview ?? previewState.content.content)
      : null;
  const humanTitle = useMemo(
    () =>
      deriveDocumentTitle({
        filename: output.title,
        taskTitle: request?.title,
        agentName: output.producingAgent,
        loadedContent,
      }),
    [loadedContent, output.producingAgent, output.title, request?.title],
  );
  const loadPreview = async () => {
    setPreviewState({ status: 'loading' });
    setPreviewState(await loadOutputPreview(reader, output));
  };

  return (
    <article className="output-card" data-testid={`output-card-${output.id}`}>
      <div className="output-content">
        <div className="output-title">{humanTitle}</div>
        <div className="output-meta">
          By {output.producingAgent} · {documentStatusLabel(output.status)}
        </div>
        <details className="output-details-disclosure">
          <summary>Details</summary>
          <dl className="output-details">
            <div>
              <dt>File name</dt>
              <dd>{output.title}</dd>
            </div>
            <div>
              <dt>Kind</dt>
              <dd>{output.kind}</dd>
            </div>
            <div>
              <dt>Content type</dt>
              <dd>{output.contentType}</dd>
            </div>
            {output.size !== null && (
              <div>
                <dt>Size</dt>
                <dd>{formatSize(output.size)}</dd>
              </div>
            )}
            <div>
              <dt>Created</dt>
              <dd>{formatDate(output.createdAt)}</dd>
            </div>
          </dl>
        </details>
        {request ? (
          <Link
            href={`/requests/${encodeURIComponent(request.id)}`}
            className="btn btn-sm"
            data-testid={`output-request-${output.id}`}
          >
            Open task <ArrowUpRight size={12} />
          </Link>
        ) : (
          <span className="tiny muted">No linked task</span>
        )}
        {missing ? (
          <div
            className="output-missing"
            role="status"
            data-testid={`output-missing-${output.id}`}
          >
            The file is no longer available. Saved details remain.
          </div>
        ) : canPreview ? (
          <button
            className="btn btn-sm output-preview-button"
            type="button"
            onClick={() => void loadPreview()}
            disabled={previewState.status === 'loading'}
            data-testid={`output-preview-button-${output.id}`}
          >
            <Eye size={12} />{' '}
            {previewState.status === 'ready'
              ? 'Reload preview'
              : 'Open preview'}
          </button>
        ) : null}
        {canPreview && (
          <OutputPreviewResult
            state={previewState}
            request={request}
            output={output}
          />
        )}
      </div>
    </article>
  );
}

export function OutputsPage({
  outputs,
  requests,
  capabilities,
  source,
  feed,
  reader,
}: {
  outputs: HermesOutput[];
  requests: HermesRequest[];
  capabilities: HermesCapabilities;
  source: 'demo' | 'desktop';
  feed: OutputFeedState;
  reader: OutputContentReader;
}) {
  const feedLabel =
    feed.status === 'live'
      ? `${feedStatusLabel(feed.status)} · ${formatDate(feed.fetchedAt)}`
      : feed.status === 'cached'
        ? `${feedStatusLabel(feed.status)} · ${formatDate(feed.fetchedAt)}`
        : feed.status === 'offline'
          ? 'Unavailable · no document data'
          : feed.status === 'disabled'
            ? feedStatusLabel(feed.status)
            : 'Demo data';

  return (
    <div className="content">
      <div className="page-head">
        <div>
          <div className="eyebrow">
            {source === 'demo'
              ? 'Documents · demo data'
              : 'Documents · connected agents'}
          </div>
          <h1 className="page-title">Documents</h1>
          <p className="page-subtitle">
            {source === 'demo'
              ? 'Sample documents from Demo agents. Nothing is published from this page.'
              : 'Documents created by your connected agents.'}
          </p>
        </div>
      </div>
      <div className="toolbar">
        <span
          className={`connection-state state-${feed.status}`}
          data-testid="status-outputs-feed"
        >
          {feedLabel}
        </span>
        {capabilities.outputs.list && (
          <span className="env-pill">
            <FileText size={12} /> {outputs.length}{' '}
            {source === 'demo' ? 'DEMO DOCUMENTS' : 'DOCUMENTS'}
          </span>
        )}
      </div>

      {!capabilities.outputs.list ? (
        <div className="empty-state" data-testid="outputs-capability-off">
          <FileText size={19} />
          <strong>Documents aren’t available</strong>
          <p>This connection doesn’t provide documents.</p>
        </div>
      ) : feed.status === 'offline' ? (
        <div
          className="empty-state output-fetch-error"
          role="alert"
          data-testid="outputs-fetch-error"
        >
          <AlertCircle size={19} />
          <strong>Couldn’t load documents</strong>
          <p>The connection didn’t return document data.</p>
          {feed.error && (
            <details>
              <summary>Details</summary>
              <span>{feed.error}</span>
            </details>
          )}
        </div>
      ) : (
        <>
          {feed.error && (
            <div
              className="detail-suberror"
              role="status"
              data-testid="outputs-cached-error"
            >
              <span>
                Showing the last saved document list. It couldn’t be refreshed.
              </span>
              <details>
                <summary>Details</summary>
                <span>{feed.error}</span>
              </details>
            </div>
          )}
          {!capabilities.outputs.preview && (
            <p className="tiny muted" data-testid="outputs-preview-disabled">
              Document previews aren’t available for this connection.
            </p>
          )}
          {outputs.length ? (
            <div className="output-grid" data-testid="outputs-list">
              {outputs.map((output) => (
                <OutputCard
                  key={output.id}
                  output={output}
                  request={
                    requests.find((item) => item.id === output.requestId) ??
                    null
                  }
                  canPreview={capabilities.outputs.preview}
                  reader={reader}
                />
              ))}
            </div>
          ) : (
            <div className="empty-state" data-testid="outputs-empty">
              <FileText size={19} />
              <strong>
                {source === 'desktop'
                  ? 'No documents were found'
                  : 'No demo documents are available'}
              </strong>
              <p>
                {source === 'desktop'
                  ? 'No documents were found for the current work board.'
                  : 'Demo agents haven’t made sample documents.'}
              </p>
            </div>
          )}
        </>
      )}
    </div>
  );
}

export function RequestOutputsSection({
  outputs,
  loading,
  error,
  requests,
  canPreview,
  reader,
}: {
  outputs: HermesOutput[] | null;
  loading: boolean;
  error: string;
  requests: HermesRequest[];
  canPreview: boolean;
  reader: OutputContentReader;
}) {
  const count = error ? 'ERROR' : loading ? '…' : String(outputs?.length ?? 0);
  return (
    <section className="panel" data-testid="request-outputs-section">
      <div className="panel-heading">
        <div className="panel-title">Documents</div>
        <span className="metric">{count}</span>
      </div>
      <div className="panel-content">
        {loading ? (
          <div
            className="tiny muted"
            role="status"
            data-testid="request-outputs-loading"
          >
            Loading documents…
          </div>
        ) : error ? (
          <div
            className="detail-suberror"
            role="alert"
            data-testid="request-outputs-error"
          >
            <span>Couldn’t load documents.</span>
            <details>
              <summary>Details</summary>
              <span>{error}</span>
            </details>
          </div>
        ) : outputs?.length ? (
          <div className="output-grid request-output-grid">
            {outputs.map((output) => (
              <OutputCard
                key={output.id}
                output={output}
                request={
                  requests.find((item) => item.id === output.requestId) ?? null
                }
                canPreview={canPreview}
                reader={reader}
              />
            ))}
          </div>
        ) : (
          <div className="tiny muted" data-testid="request-outputs-empty">
            No documents are linked to this task.
          </div>
        )}
      </div>
    </section>
  );
}

function formatDate(value: string | null) {
  if (!value) return 'Time unavailable';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return new Intl.DateTimeFormat('en', {
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    timeZone: 'UTC',
  }).format(date);
}

function formatSize(size: number) {
  if (size < 1024) return `${size} B`;
  if (size < 1024 * 1024) return `${(size / 1024).toFixed(1)} KB`;
  return `${(size / (1024 * 1024)).toFixed(1)} MB`;
}
