import { useState } from 'react';
import { AlertCircle, ArrowUpRight, FileText, Eye } from 'lucide-react';
import { Link } from 'wouter';
import type {
  HermesCapabilities,
  HermesOutput,
  HermesOutputContent,
  HermesRequest,
} from '../lib/hermes-types';

export type OutputContentReader = {
  getOutputContent(requestId: string, outputId: string): Promise<HermesOutputContent>;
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
    return content.missing ? { status: 'missing' } : { status: 'ready', content };
  } catch (error) {
    return {
      status: 'error',
      message: error instanceof Error ? error.message : 'This output cannot be viewed.',
    };
  }
}

export function isOutputMissing(output: HermesOutput, previewState: OutputPreviewState) {
  return !output.available || previewState.status === 'missing';
}

export function OutputPreviewResult({ state }: { state: OutputPreviewState }) {
  if (state.status === 'idle') return null;
  if (state.status === 'loading') return <div className="output-preview-result" role="status">Loading preview…</div>;
  if (state.status === 'missing') return null;
  if (state.status === 'error') {
    return <div className="output-preview-error" role="status" data-testid="output-preview-error">Not viewable: {state.message}</div>;
  }
  if (state.content.metadataOnly) {
    return <div className="output-preview-result" data-testid="output-metadata-only">Metadata only. Binary content is not previewed.</div>;
  }

  const previewText = state.content.preview ?? state.content.content;
  return <div className="output-preview-result" data-testid="output-preview-content">
    {previewText ? <pre>{previewText}</pre> : <span>No text preview is available.</span>}
    {state.content.previewTruncated && <span className="output-truncation" data-testid="output-preview-truncated">Preview truncated.</span>}
    {state.content.truncated && <span className="output-truncation" data-testid="output-content-truncated">Full content truncated.</span>}
  </div>;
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
  const [previewState, setPreviewState] = useState<OutputPreviewState>({ status: 'idle' });
  const missing = isOutputMissing(output, previewState);
  const loadPreview = async () => {
    setPreviewState({ status: 'loading' });
    setPreviewState(await loadOutputPreview(reader, output));
  };

  return <article className="output-card" data-testid={`output-card-${output.id}`}>
    <div className="output-content">
      <div className="output-title">{output.title}</div>
      <div className="output-meta">PRODUCED BY {output.producingAgent.toUpperCase()} · {output.status.toUpperCase()}</div>
      <dl className="output-details">
        <div><dt>Kind</dt><dd>{output.kind}</dd></div>
        <div><dt>Content type</dt><dd>{output.contentType}</dd></div>
        {output.size !== null && <div><dt>Size</dt><dd>{formatSize(output.size)}</dd></div>}
        <div><dt>Created</dt><dd>{formatDate(output.createdAt)}</dd></div>
      </dl>
      {request
        ? <Link href={`/requests/${encodeURIComponent(request.id)}`} className="btn btn-sm" data-testid={`output-request-${output.id}`}>Related request <ArrowUpRight size={12} /></Link>
        : <span className="tiny muted">No related request</span>}
      {missing
        ? <div className="output-missing" role="status" data-testid={`output-missing-${output.id}`}>No longer on disk. Recorded metadata is retained.</div>
        : canPreview
          ? <button className="btn btn-sm output-preview-button" type="button" onClick={() => void loadPreview()} disabled={previewState.status === 'loading'} data-testid={`output-preview-button-${output.id}`}>
            <Eye size={12} /> {previewState.status === 'ready' ? 'Refresh preview' : 'Preview'}
          </button>
          : null}
      {canPreview && <OutputPreviewResult state={previewState} />}
    </div>
  </article>;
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
  const feedLabel = feed.status === 'live'
    ? `LIVE · ${formatDate(feed.fetchedAt)}`
    : feed.status === 'cached'
      ? `CACHED · ${formatDate(feed.fetchedAt)}`
      : feed.status === 'offline'
        ? 'OFFLINE · NO OUTPUT DATA'
        : feed.status === 'disabled'
          ? 'CAPABILITY OFF'
          : 'DEMO · LOCAL DATA';

  return <div className="content">
    <div className="page-head">
      <div>
        <div className="eyebrow">{source === 'demo' ? 'Work products · demo data' : 'Work products · desktop bridge'}</div>
        <h1 className="page-title">Outputs</h1>
        <p className="page-subtitle">{source === 'demo'
          ? 'Drafts produced by the local mock team. Nothing is published from this console.'
          : 'Recorded work products from the connected Desktop bridge.'}</p>
      </div>
    </div>
    <div className="toolbar">
      <span className={`connection-state state-${feed.status}`} data-testid="status-outputs-feed">{feedLabel}</span>
      {capabilities.outputs.list && <span className="env-pill"><FileText size={12} /> {outputs.length} {source === 'demo' ? 'LOCAL OUTPUTS' : 'BRIDGE OUTPUTS'}</span>}
    </div>

    {!capabilities.outputs.list ? (
      <div className="empty-state" data-testid="outputs-capability-off">
        <FileText size={19} />
        <strong>Outputs are not enabled</strong>
        <p>Outputs are implemented but not yet enabled for this connection.</p>
      </div>
    ) : feed.status === 'offline' ? (
      <div className="empty-state output-fetch-error" role="alert" data-testid="outputs-fetch-error">
        <AlertCircle size={19} />
        <strong>Outputs fetch failed</strong>
        <p>{feed.error ?? 'The bridge did not return output data.'}</p>
      </div>
    ) : (
      <>
        {feed.error && <div className="detail-suberror" role="status" data-testid="outputs-cached-error">
          Showing the last successful outputs fetch. Refresh failed: {feed.error}
        </div>}
        {!capabilities.outputs.preview && <p className="tiny muted" data-testid="outputs-preview-disabled">Previews are not enabled for this connection.</p>}
        {outputs.length ? <div className="output-grid" data-testid="outputs-list">
          {outputs.map((output) => (
            <OutputCard
              key={output.id}
              output={output}
              request={requests.find((item) => item.id === output.requestId) ?? null}
              canPreview={capabilities.outputs.preview}
              reader={reader}
            />
          ))}
        </div> : (
          <div className="empty-state" data-testid="outputs-empty">
            <FileText size={19} />
            <strong>{source === 'desktop' ? 'The bridge reported no outputs' : 'No demo outputs are available'}</strong>
            <p>{source === 'desktop' ? 'No output records were returned for the current board.' : 'The mock team has not produced any sample outputs.'}</p>
          </div>
        )}
      </>
    )}
  </div>;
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
  return <section className="panel" data-testid="request-outputs-section">
    <div className="panel-heading"><div className="panel-title">Outputs</div><span className="metric">{count}</span></div>
    <div className="panel-content">
      {loading ? <div className="tiny muted" role="status" data-testid="request-outputs-loading">Loading outputs…</div>
        : error ? <div className="detail-suberror" role="alert" data-testid="request-outputs-error">Outputs fetch failed: {error}</div>
          : outputs?.length ? <div className="output-grid request-output-grid">
            {outputs.map((output) => (
              <OutputCard
                key={output.id}
                output={output}
                request={requests.find((item) => item.id === output.requestId) ?? null}
                canPreview={canPreview}
                reader={reader}
              />
            ))}
          </div>
            : <div className="tiny muted" data-testid="request-outputs-empty">No outputs linked to this request.</div>}
    </div>
  </section>;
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
