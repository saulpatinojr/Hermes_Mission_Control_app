import { useCallback, useEffect, useMemo, useState, type FormEvent, type ReactNode } from 'react';
import { Link, Route, Switch, Router as WouterRouter, useLocation } from 'wouter';
import {
  Activity, AlertCircle, Archive, ArrowLeft, ArrowUpRight, Bot, Check, CheckCircle2,
  ChevronRight, CircleDot, Clock3, FileText, Filter, Gauge, LayoutDashboard, ListTodo,
  MessageSquare, Plus, Search, ShieldAlert, X,
} from 'lucide-react';
import { MockAdapter } from './lib/mock-adapter';
import type {
  HermesAdapter, HermesAgent, HermesCapabilities, HermesDemoActions, HermesEnvironment,
  HermesHealth, HermesOutput, HermesRequest, HermesRequestStatus, HermesRun,
} from './lib/hermes-types';

const adapter: HermesAdapter = new MockAdapter();
const demoActions = adapter as HermesAdapter & HermesDemoActions;
const requestStatuses: HermesRequestStatus[] = ['triage', 'todo', 'ready', 'running', 'blocked', 'review', 'done', 'archived'];
const navItems = [
  { href: '/', label: 'Requests', icon: ListTodo },
  { href: '/board', label: 'Board', icon: LayoutDashboard },
  { href: '/agents', label: 'Agents', icon: Bot },
  { href: '/outputs', label: 'Outputs', icon: FileText },
  { href: '/office', label: 'Office', icon: Gauge },
];

type WorkspaceData = {
  requests: HermesRequest[];
  agents: HermesAgent[];
  outputs: HermesOutput[];
  capabilities: HermesCapabilities;
  environment: HermesEnvironment;
  health: HermesHealth;
};

function useWorkspace() {
  const [data, setData] = useState<WorkspaceData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [revision, setRevision] = useState(0);
  const refresh = useCallback(() => setRevision((value) => value + 1), []);
  useEffect(() => {
    let active = true;
    const load = async () => {
      setLoading(true);
      setError('');
      try {
        const [requests, agents, outputs, capabilities, environment, health] = await Promise.all([
          adapter.listRequests(), adapter.listAgents(), adapter.listOutputs(),
          adapter.getCapabilities(), adapter.getEnvironment(), adapter.getHealth(),
        ]);
        if (active) setData({ requests, agents, outputs, capabilities, environment, health });
      } catch (reason) {
        if (active) setError(reason instanceof Error ? reason.message : 'Unable to load the adapter data.');
      } finally {
        if (active) setLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [revision]);
  return { data, loading, error, refresh };
}

function App() {
  const workspace = useWorkspace();
  const [toast, setToast] = useState('');
  const showToast = useCallback((message: string) => {
    setToast(message);
    window.setTimeout(() => setToast(''), 2600);
  }, []);

  useEffect(() => { void adapter.connect().then(workspace.refresh); }, [workspace.refresh]);

  const runAction = useCallback(async (action: () => Promise<unknown>, message: string) => {
    try {
      await action();
      workspace.refresh();
      showToast(message);
    } catch (reason) {
      showToast(reason instanceof Error ? reason.message : 'Demo action failed.');
    }
  }, [workspace.refresh, showToast]);

  return (
    <WouterRouter base={import.meta.env.BASE_URL.replace(/\/$/, '')}>
      <div className="app-shell noise">
        <Shell data={workspace.data}>
          {workspace.error ? (
            <ErrorState message={workspace.error} onRetry={workspace.refresh} />
          ) : workspace.loading && !workspace.data ? (
            <LoadingState />
          ) : workspace.data ? (
            <Switch>
              <Route path="/">
                <RequestsPage data={workspace.data} refresh={workspace.refresh} runAction={runAction} />
              </Route>
              <Route path="/board">
                <BoardPage requests={workspace.data.requests} />
              </Route>
              <Route path="/agents">
                <AgentsPage agents={workspace.data.agents} requests={workspace.data.requests} capabilities={workspace.data.capabilities} />
              </Route>
              <Route path="/outputs">
                <OutputsPage outputs={workspace.data.outputs} requests={workspace.data.requests} capabilities={workspace.data.capabilities} />
              </Route>
              <Route path="/office"><OfficePage /></Route>
              <Route path="/requests/:id">
                {(params) => (
                  <RequestDetailPage
                    id={params.id}
                    agents={workspace.data!.agents}
                    outputs={workspace.data!.outputs}
                    capabilities={workspace.data!.capabilities}
                    refreshKey={workspace.data!.requests.map((request) => `${request.id}:${request.status}:${request.comments.length}:${request.assignee}`).join('|')}
                    refresh={workspace.refresh}
                    runAction={runAction}
                  />
                )}
              </Route>
              <Route><NotFoundPage /></Route>
            </Switch>
          ) : <LoadingState />}
        </Shell>
        {toast && <div className="toast-note" role="status" data-testid="status-toast">{toast}</div>}
      </div>
    </WouterRouter>
  );
}

function Shell({ children, data }: { children: ReactNode; data: WorkspaceData | null }) {
  const [location] = useLocation();
  const requestCount = data?.requests.filter((request) => !['done', 'archived'].includes(request.status)).length ?? 0;
  const section = location.startsWith('/requests/') ? 'Request detail' : navItems.find((item) => item.href === location)?.label ?? 'Mission control';
  return (
    <div className="layout">
      <aside className="sidebar" aria-label="Primary navigation">
        <Link href="/" className="brand" data-testid="link-home">
          <span className="brand-mark"><Activity size={17} /></span>
          <span><span className="brand-name">Hermes</span><span className="brand-kicker">MISSION CONTROL</span></span>
        </Link>
        <div className="nav-label">Workspace</div>
        <nav>
          {navItems.map(({ href, label, icon: Icon }) => (
            <Link href={href} key={href} className={`nav-link ${location === href || (href === '/' && location.startsWith('/requests/')) ? 'active' : ''}`} data-testid={`nav-${label.toLowerCase()}`}>
              <Icon size={16} strokeWidth={1.8} /><span>{label}</span>
              {label === 'Requests' && <span className="count">{requestCount.toString().padStart(2, '0')}</span>}
            </Link>
          ))}
        </nav>
        <div className="sidebar-spacer" />
        <div className="demo-card" data-testid="status-demo-mode">
          <div className="demo-tag"><CircleDot size={12} /> Demo environment</div>
          <p>Local sample state only. No Hermes service is connected and no agent work is running.</p>
        </div>
        <div className="user-strip">
          <div className="avatar">MC</div>
          <div><div className="user-name">Mara Chen</div><div className="user-role">Workspace owner</div></div>
        </div>
      </aside>
      <div className="main-area">
        <header className="topbar">
          <div className="crumb">HERMES <span style={{ color: '#46505a' }}>/</span> <strong>{section}</strong></div>
          <div className="top-meta" aria-label="Connection transparency">
            <span className="env-pill" data-testid="status-live-connection"><span className="env-dot" style={{ background: '#d99a67', boxShadow: 'none' }} />LIVE · NOT CONNECTED</span>
            <span className="cache-pill" data-testid="status-cached-demo">CACHED · DEMO</span>
          <span className="cache-pill" data-testid="status-offline">OFFLINE · NO SERVICE</span>
          </div>
        </header>
        <div className="runtime-ribbon demo-banner" role="status" data-testid="status-demo-banner">
          <strong>DEMO DATA</strong><span>NOT CONNECTED TO A LIVE HERMES ENVIRONMENT</span>
        </div>
        {data?.environment && <section className="runtime-ribbon environment-card" aria-label="Simulated environment health" data-testid="status-simulated-environment">
          <span>SIMULATED ENVIRONMENT</span>
          <span>DEPLOYMENT {data.environment.deployment.toUpperCase()}</span>
          <span>GATEWAY {data.environment.gateway.toUpperCase()} · MOCK</span>
          <span>DISPATCHER {data.environment.dispatcher.toUpperCase()} · MOCK</span>
          <span className={`environment-connection connection-${data.environment.connection}`} data-testid="status-environment-connection">
            {data.environment.connection === 'cached' ? 'CACHED · DEMO' : data.environment.connection === 'offline' ? 'OFFLINE · NO SERVICE' : 'SIMULATED · NO LIVE CONNECTION'}
          </span>
          <span className="runtime-health">HEALTH {data.health.state.toUpperCase()} · SIMULATED</span>
        </section>}
        <main>{children}</main>
      </div>
      <nav className="mobile-tabs" aria-label="Mobile navigation">
        {navItems.map(({ href, label, icon: Icon }) => (
          <Link href={href} key={href} className={`mobile-tab ${location === href || (href === '/' && location.startsWith('/requests/')) ? 'active' : ''}`} data-testid={`mobile-nav-${label.toLowerCase()}`}>
            <Icon size={17} /><span>{label}</span>
          </Link>
        ))}
      </nav>
    </div>
  );
}

function PageHead({ eyebrow, title, description, children }: { eyebrow: string; title: string; description?: string; children?: ReactNode }) {
  return (
    <div className="page-head">
      <div><div className="eyebrow">{eyebrow}</div><h1 className="page-title">{title}</h1>{description && <p className="page-subtitle">{description}</p>}</div>
      {children}
    </div>
  );
}

function StatusBadge({ status, testId }: { status: HermesRequestStatus | string; testId?: string }) {
  return <span className={`status-badge status-${status}`} data-testid={testId ?? `status-${status}`}><i className="status-dot" />{status}</span>;
}

function AgentChip({ name }: { name: string }) {
  return <span className="agent-chip" data-testid={`agent-chip-${name}`}><i className="agent-dot" />{name}</span>;
}

function RequestCard({ request }: { request: HermesRequest }) {
  return (
    <Link href={`/requests/${request.id}`} className="request-row" data-testid={`request-card-${request.id}`}>
      <div>
        <div className="request-title">{request.title}</div>
        <div className="request-body">{request.body}</div>
        <div className="row-meta"><StatusBadge status={request.status} testId={`request-status-${request.id}`} /><AgentChip name={request.assignee} /><span className="metric">{request.tenant}</span></div>
      </div>
      <div className="row-trailing"><span className="row-date">{formatDate(request.createdAt)}</span><ChevronRight size={15} color="#64707b" /></div>
    </Link>
  );
}

function RequestsPage({ data, refresh, runAction }: { data: WorkspaceData; refresh: () => void; runAction: (action: () => Promise<unknown>, message: string) => Promise<void> }) {
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState<HermesRequestStatus | 'all'>('all');
  const [agent, setAgent] = useState('all');
  const [dialog, setDialog] = useState(false);
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const canCreate = data.capabilities.requests.create;
  const filtered = useMemo(() => data.requests.filter((request) => {
    const term = search.toLowerCase().trim();
    return (status === 'all' || request.status === status)
      && (agent === 'all' || request.assignee === agent)
      && (!term || `${request.title} ${request.body} ${request.id} ${request.tenant}`.toLowerCase().includes(term));
  }), [data.requests, search, status, agent]);
  const create = async (event: FormEvent) => {
    event.preventDefault();
    if (!title.trim() || !body.trim() || !canCreate) return;
    await runAction(() => demoActions.createRequest({ title, body }), 'Request added to triage');
    setTitle(''); setBody(''); setDialog(false); refresh();
  };
  return (
    <div className="content">
      <PageHead eyebrow="Work inventory · demo data" title="Requests" description="Every assignment, visible from intake through completion. All records below are local sample data." >
        <button className="btn btn-primary" onClick={() => setDialog(true)} disabled={!canCreate} data-testid="button-create-request"><Plus size={15} /> New request</button>
      </PageHead>
      <div className="toolbar">
        <div className="searchbox"><Search size={15} /><input className="input" type="search" placeholder="Search requests…" value={search} onChange={(event) => setSearch(event.target.value)} aria-label="Search requests" data-testid="input-search-requests" /></div>
        <div style={{ display: 'flex', gap: 5, overflowX: 'auto', maxWidth: '100%' }} aria-label="Filter by status">
          <button className={`filter-chip ${status === 'all' ? 'selected' : ''}`} onClick={() => setStatus('all')} data-testid="filter-status-all">All</button>
          {requestStatuses.map((item) => <button key={item} className={`filter-chip ${status === item ? 'selected' : ''}`} onClick={() => setStatus(item)} data-testid={`filter-status-${item}`}>{item}</button>)}
        </div>
        <select className="select" aria-label="Filter by agent" value={agent} onChange={(event) => setAgent(event.target.value)} style={{ width: 160 }} data-testid="select-agent-filter">
          <option value="all">All agents</option>
          {data.agents.map((item) => <option key={item.name} value={item.name}>{item.name}</option>)}
        </select>
        <span className="metric"><Filter size={12} style={{ verticalAlign: 'middle' }} /> {filtered.length} RECORDS</span>
      </div>
      {filtered.length ? <div className="request-list">{filtered.map((request) => <RequestCard key={request.id} request={request} />)}</div> : (
        <div className="empty-state"><Search size={19} /><strong>No matching requests</strong><p>Try another status, agent, or search term.</p></div>
      )}
      {dialog && <div className="dialog-backdrop" role="presentation" onMouseDown={(event) => event.target === event.currentTarget && setDialog(false)}>
        <form className="dialog" onSubmit={create} aria-labelledby="create-title">
          <div className="dialog-head"><div><div className="eyebrow">New intake · local demo</div><h2 className="dialog-title" id="create-title">Add a request</h2></div><button type="button" className="btn btn-quiet btn-sm" onClick={() => setDialog(false)} aria-label="Close dialog" data-testid="button-close-create"><X size={16} /></button></div>
          <div className="field"><label htmlFor="request-title">Title</label><input id="request-title" autoFocus required maxLength={120} className="input" value={title} onChange={(event) => setTitle(event.target.value)} placeholder="What needs to get done?" data-testid="input-request-title" /></div>
          <div className="field"><label htmlFor="request-body">Description</label><textarea id="request-body" required className="textarea" value={body} onChange={(event) => setBody(event.target.value)} placeholder="Add context, constraints, and a useful next step." data-testid="input-request-body" /></div>
          <div className="tiny muted">New requests enter <span className="mono">triage</span>. Demo data stays in this browser session.</div>
          <div className="dialog-actions"><button type="button" className="btn" onClick={() => setDialog(false)} data-testid="button-cancel-create">Cancel</button><button type="submit" className="btn btn-primary" disabled={!canCreate || !title.trim() || !body.trim()} data-testid="button-submit-request"><Plus size={14} /> Add to triage</button></div>
        </form>
      </div>}
    </div>
  );
}

function BoardPage({ requests }: { requests: HermesRequest[] }) {
  const groupedRunning = useMemo(() => {
    const groups = new Map<string, HermesRequest[]>();
    requests.filter((request) => request.status === 'running').forEach((request) => {
      const key = request.assignee;
      groups.set(key, [...(groups.get(key) ?? []), request]);
    });
    return groups;
  }, [requests]);
  return (
    <div className="content">
      <PageHead eyebrow="Flow state · demo data" title="Board" description="The whole queue, including quiet work and blocked work. Running assignments are grouped by agent." />
      <div className="toolbar"><span className="env-pill"><span className="env-dot" style={{ background: '#d99a67', boxShadow: 'none' }} /> LOCAL SAMPLE BOARD</span><span className="metric">{requests.length} REQUESTS ACROSS {requestStatuses.length} STATES</span></div>
      <div className="board" data-testid="board-kanban">
        {requestStatuses.map((status) => {
          const items = requests.filter((request) => request.status === status);
          return <section className="board-col" key={status} data-testid={`board-column-${status}`}>
            <div className="column-head"><div className="column-name"><i className={`status-dot status-${status}`} />{status}</div><span className="column-count">{items.length}</span></div>
            <div className="board-stack">
              {status === 'running' ? Array.from(groupedRunning.entries()).map(([name, group]) => (
                <div className="running-group" key={name}><div className="running-label">{name}</div>{group.map((request) => <BoardCard key={request.id} request={request} />)}</div>
              )) : items.map((request) => <BoardCard key={request.id} request={request} />)}
              {!items.length && <div className="tiny muted" style={{ padding: '11px 4px' }}>No requests here</div>}
            </div>
          </section>;
        })}
      </div>
    </div>
  );
}

function BoardCard({ request }: { request: HermesRequest }) {
  return <Link href={`/requests/${request.id}`} className="board-card" data-testid={`board-request-${request.id}`}>
    <h3>{request.title}</h3><p>{request.body}</p><AgentChip name={request.assignee} />
  </Link>;
}

function AgentsPage({ agents, requests, capabilities }: { agents: HermesAgent[]; requests: HermesRequest[]; capabilities: HermesCapabilities }) {
  return (
    <div className="content">
      <PageHead eyebrow="Local team · demo data" title="Agents" description="A readable roster of the local agent team. Availability and activity are sample state, not a live signal." />
      <div className="toolbar"><span className="cache-pill" data-testid="status-agent-data">STATUS · {capabilities.agents.status ? 'SUPPORTED IN DEMO' : 'UNAVAILABLE'}</span><span className="metric">{agents.length} TEAM PROFILES</span></div>
      <div className="agent-grid">
        {agents.map((agent) => {
          const assignment = agent.currentRequestId ? requests.find((request) => request.id === agent.currentRequestId) : null;
          const activity = requests.filter((request) => request.assignee === agent.name);
          return <article className="agent-card" key={agent.name} data-testid={`agent-card-${agent.name}`}>
            <div className="agent-card-head"><div className="agent-icon"><Bot size={17} /></div><div><h3>{agent.name}</h3><div className="agent-role">{agent.role}</div></div></div>
            <p className="agent-desc">{agent.description}</p>
            <div className={`availability ${agent.availability === 'busy' ? 'busy' : ''}`} data-testid={`agent-availability-${agent.name}`}><span className="status-dot" />{agent.availability.toUpperCase()} · DEMO</div>
            <div style={{ marginTop: 15 }}>
              <div className="key-value"><span>Current assignment</span><span>{assignment ? <Link href={`/requests/${assignment.id}`} style={{ color: '#e8b66f', textDecoration: 'none' }} data-testid={`agent-assignment-${agent.name}`}>{assignment.title}</Link> : 'None'}</span></div>
              <div className="key-value"><span>Visible activity</span><span data-testid={`agent-activity-${agent.name}`}>{capabilities.agents.activity ? `${activity.length} request${activity.length === 1 ? '' : 's'}` : 'Unavailable'}</span></div>
              {activity.slice(0, 2).map((request) => <div className="key-value" key={request.id}><span>{request.id}</span><span><StatusBadge status={request.status} testId={`agent-activity-status-${request.id}`} /></span></div>)}
            </div>
          </article>;
        })}
      </div>
    </div>
  );
}

function OutputsPage({ outputs, requests, capabilities }: { outputs: HermesOutput[]; requests: HermesRequest[]; capabilities: HermesCapabilities }) {
  return (
    <div className="content">
      <PageHead eyebrow="Work products · demo data" title="Outputs" description="Drafts produced by the local mock team. Previews are illustrative sample copy; nothing is published from this console." />
      <div className="toolbar"><span className="env-pill"><FileText size={12} /> {outputs.length} LOCAL DRAFTS</span><span className="cache-pill" data-testid="status-publish-disabled">PUBLISHING · NOT AVAILABLE</span></div>
      <div className="output-grid">
        {outputs.map((output) => {
          const request = requests.find((item) => item.id === output.requestId);
          const canPreview = capabilities.outputs.preview;
          return <article className="output-card" key={output.id} data-testid={`output-card-${output.id}`}>
            <div className="output-preview" data-testid={`output-preview-${output.id}`}>
              <div className="preview-kicker">Hermes draft · preview only</div>
              <div className="preview-title">{output.title}</div>
              <div className="preview-copy">{canPreview ? output.preview.split('\n')[0] : 'Preview is not supported by this adapter.'}</div>
            </div>
            <div className="output-content">
              <div className="output-title">{output.title}</div>
              <div className="output-meta">PRODUCED BY {output.producingAgent.toUpperCase()} · {output.status.toUpperCase()}</div>
              <div className="output-foot">
                {request ? <Link href={`/requests/${request.id}`} className="btn btn-sm" data-testid={`output-request-${output.id}`}>Related request <ArrowUpRight size={12} /></Link> : <span className="tiny muted">No related request</span>}
                <span className="status-badge status-review">DRAFT</span>
              </div>
            </div>
          </article>;
        })}
      </div>
      {!capabilities.outputs.approve && <p className="tiny muted" style={{ marginTop: 16 }}>Approval is not supported by this adapter. No publish action is available.</p>}
    </div>
  );
}

function RequestDetailPage({
  id, agents, outputs, capabilities, refreshKey, refresh, runAction,
}: {
  id?: string; agents: HermesAgent[]; outputs: HermesOutput[]; capabilities: HermesCapabilities; refreshKey: string; refresh: () => void;
  runAction: (action: () => Promise<unknown>, message: string) => Promise<void>;
}) {
  const [request, setRequest] = useState<HermesRequest | null>(null);
  const [runs, setRuns] = useState<HermesRun[]>([]);
  const [loading, setLoading] = useState(true);
  const [comment, setComment] = useState('');
  const [assignee, setAssignee] = useState('');
  useEffect(() => {
    let active = true;
    setLoading(true);
    Promise.all([adapter.getRequest(id ?? ''), adapter.listRuns(id ?? '')]).then(([nextRequest, nextRuns]) => {
      if (active) { setRequest(nextRequest); setRuns(nextRuns); setAssignee(nextRequest?.assignee ?? 'default'); }
    }).finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [id, refreshKey]);
  const relatedOutputs = outputs.filter((output) => output.requestId === id);
  if (loading) return <div className="content"><LoadingState /></div>;
  if (!request) return <div className="content"><EmptyPanel icon={<AlertCircle size={20} />} title="Request not found" copy="This record is not present in the local demo dataset." /><Link href="/" className="btn" style={{ marginTop: 16 }}><ArrowLeft size={14} /> Back to requests</Link></div>;
  const submitComment = async (event: FormEvent) => {
    event.preventDefault();
    if (!comment.trim() || !capabilities.requests.comment) return;
    await runAction(() => demoActions.addComment(request.id, comment), 'Comment added');
    setComment('');
    refresh();
  };
  const reassign = async (event: FormEvent) => {
    event.preventDefault();
    if (!capabilities.requests.reassign) return;
    await runAction(() => demoActions.reassignRequest(request.id, assignee), 'Assignment updated');
  };
  const block = request.status === 'blocked'
    ? () => demoActions.unblockRequest(request.id)
    : () => demoActions.blockRequest(request.id);
  return (
    <div className="content">
      <Link href="/" className="btn btn-quiet btn-sm" style={{ marginBottom: 17 }} data-testid="link-back-requests"><ArrowLeft size={13} /> All requests</Link>
      <PageHead eyebrow={`Request ${request.id} · ${request.tenant}`} title={request.title} description={`Created ${formatDate(request.createdAt)} · Local demo record`}>
        <StatusBadge status={request.status} />
      </PageHead>
      <div className="grid-2">
        <div className="stack">
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Assignment brief</div><span className="tiny mono muted">DESCRIPTION</span></div>
            <div className="panel-content"><div className="detail-description" data-testid="text-request-description">{request.body}</div></div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Comments <span className="metric">({request.comments.length})</span></div><MessageSquare size={15} color="#78838e" /></div>
            <div className="panel-content">
              {request.comments.length ? request.comments.map((item) => <div className="comment" key={item.id} data-testid={`comment-${item.id}`}>
                <div className="comment-avatar">{item.author.split(' ').map((part) => part[0]).join('').slice(0, 2).toUpperCase()}</div>
                <div><div className="comment-by">{item.author} <span className="muted mono" style={{ fontWeight: 400, marginLeft: 7 }}>{formatDate(item.createdAt)}</span></div><div className="comment-copy">{item.body}</div></div>
              </div>) : <div className="tiny muted" style={{ padding: '2px 0 14px' }}>No comments yet. Add context for the next person.</div>}
              <form onSubmit={submitComment} style={{ borderTop: '1px solid #2a3138', paddingTop: 13 }}>
                <label htmlFor="comment-input" className="section-label" style={{ display: 'block' }}>Add a note</label>
                <textarea id="comment-input" className="textarea" value={comment} onChange={(event) => setComment(event.target.value)} placeholder="Leave a useful update…" disabled={!capabilities.requests.comment} data-testid="input-comment" />
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginTop: 9 }}><span className="tiny muted">{capabilities.requests.comment ? 'Local demo comment' : 'Commenting unsupported'}</span><button className="btn btn-sm btn-primary" type="submit" disabled={!capabilities.requests.comment || !comment.trim()} data-testid="button-submit-comment"><MessageSquare size={12} /> Add comment</button></div>
              </form>
            </div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Execution history</div><span className="tiny mono muted">{capabilities.execution.history ? `${runs.length} RUNS` : 'UNAVAILABLE'}</span></div>
            <div className="panel-content">
              {!capabilities.execution.history ? <div className="tiny muted">Execution history is not supported by the active adapter.</div> : runs.length ? runs.map((run) => <RunRow key={run.id} run={run} />) : <div className="tiny muted">No execution runs recorded for this request.</div>}
              {!capabilities.execution.cancel && <div className="tiny muted" style={{ marginTop: 9 }}>Run cancellation is unsupported in this demo.</div>}
            </div>
          </section>
        </div>
        <aside className="stack">
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Controls</div><ShieldAlert size={14} color="#d8ad71" /></div>
            <div className="panel-content">
              <form onSubmit={reassign}>
                <label className="section-label" htmlFor="reassign-agent">ASSIGNEE</label>
                <div style={{ display: 'flex', gap: 7 }}>
                  <select id="reassign-agent" className="select" value={assignee} onChange={(event) => setAssignee(event.target.value)} disabled={!capabilities.requests.reassign} data-testid="select-reassign-agent">
                    {agents.map((agent) => <option key={agent.name} value={agent.name}>{agent.name} · {agent.role}</option>)}
                  </select>
                  <button className="btn btn-sm" type="submit" disabled={!capabilities.requests.reassign || assignee === request.assignee} data-testid="button-reassign">Assign</button>
                </div>
              </form>
              <div style={{ height: 1, background: '#2b333b', margin: '16px 0' }} />
              <div className="section-label">WORKFLOW</div>
              <div style={{ display: 'grid', gap: 8 }}>
                {request.status === 'blocked' ? (
                  <button className="btn" onClick={() => void runAction(block, 'Request unblocked')} disabled={!capabilities.requests.block} data-testid="button-unblock"><CheckCircle2 size={14} /> Unblock request</button>
                ) : (
                  <button className="btn" onClick={() => void runAction(block, 'Request blocked')} disabled={!capabilities.requests.block || request.status === 'done' || request.status === 'archived'} data-testid="button-block"><ShieldAlert size={14} /> Block request</button>
                )}
                <button className="btn btn-primary" onClick={() => void runAction(() => demoActions.completeRequest(request.id), 'Request marked complete')} disabled={!capabilities.requests.complete || request.status === 'done' || request.status === 'archived'} data-testid="button-complete"><Check size={14} /> Mark complete</button>
              </div>
              {(!capabilities.requests.block || !capabilities.requests.complete) && <div className="tiny muted" style={{ marginTop: 10 }}>Unsupported controls are disabled by adapter capabilities.</div>}
            </div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Attachments</div><span className="metric">{request.attachments.length}</span></div>
            <div className="panel-content">
              {request.attachments.length ? request.attachments.map((item) => <div className="run-row" key={item.id} data-testid={`attachment-${item.id}`}><div style={{ display: 'flex', alignItems: 'center', gap: 9 }}><FileText size={14} color="#92aaa2" /><div><div className="run-title">{item.name}</div><div className="run-time">{item.kind.toUpperCase()} {item.sizeLabel ? `· ${item.sizeLabel}` : ''}</div></div></div><Archive size={13} color="#687580" /></div>) : <div className="tiny muted">No attachments on this request.</div>}
            </div>
          </section>
          <section className="panel">
            <div className="panel-heading"><div className="panel-title">Related outputs</div><span className="metric">{relatedOutputs.length}</span></div>
            <div className="panel-content">
              {relatedOutputs.length ? relatedOutputs.map((output) => <div className="output-row" key={output.id} data-testid={`related-output-${output.id}`}><div><div className="run-title">{output.title}</div><div className="run-time">{output.producingAgent} · {output.status} · preview only</div></div><span className="status-badge status-review">DRAFT</span></div>) : <div className="tiny muted">No outputs linked to this request.</div>}
              {!capabilities.outputs.preview && <div className="tiny muted" style={{ marginTop: 8 }}>Output previews are unsupported.</div>}
            </div>
          </section>
        </aside>
      </div>
    </div>
  );
}

function RunRow({ run }: { run: HermesRun }) {
  return <div className="run-row" data-testid={`run-${run.id}`}>
    <div style={{ display: 'flex', alignItems: 'center', gap: 9 }}><Clock3 size={14} color={run.status === 'running' ? '#e7b36b' : '#81928e'} /><div><div className="run-title">{run.status === 'running' ? 'Execution in progress' : `Execution ${run.status}`}</div><div className="run-time">STARTED {formatDate(run.startedAt)}{run.finishedAt ? ` · FINISHED ${formatDate(run.finishedAt)}` : ' · NO FINISH TIME'}</div></div></div>
    <span className={`status-badge status-${run.status === 'running' ? 'running' : run.status === 'succeeded' ? 'done' : 'blocked'}`}>{run.status}</span>
  </div>;
}

function OfficePage() {
  return <div className="content">
    <PageHead eyebrow="Future workspace · demo" title="Office" description="A deliberate placeholder, not a simulated live agent floor." />
    <section className="office-card" data-testid="office-phase-placeholder">
      <span className="phase">Phase 06 · Not implemented</span>
      <h2 className="office-title">The office is still a floor plan.</h2>
      <p className="office-copy">This view will eventually make agent activity spatial and glanceable. For now, the real source of truth in this demo is the Requests board and the explicit local agent roster.</p>
      <div className="placeholder-grid">
        <div className="placeholder-block"><span>Next up</span><strong>Presence model</strong></div>
        <div className="placeholder-block"><span>Needs</span><strong>Event stream capability</strong></div>
        <div className="placeholder-block"><span>Today</span><strong>No live connection</strong></div>
      </div>
    </section>
  </div>;
}

function EmptyPanel({ icon, title, copy }: { icon: ReactNode; title: string; copy: string }) {
  return <div className="empty-state">{icon}<strong>{title}</strong><p>{copy}</p></div>;
}

function LoadingState() {
  return <div className="content" aria-label="Loading demo data"><div className="eyebrow">LOCAL ADAPTER</div><div style={{ height: 20 }} /><div className="loading-skeleton" /><div style={{ height: 9 }} /><div className="loading-skeleton" /><div style={{ height: 9 }} /><div className="loading-skeleton" /></div>;
}

function ErrorState({ message, onRetry }: { message: string; onRetry: () => void }) {
  return <div className="content"><EmptyPanel icon={<AlertCircle size={20} />} title="Adapter data unavailable" copy={message} /><button className="btn" onClick={onRetry} style={{ marginTop: 14 }} data-testid="button-retry"><Activity size={13} /> Retry</button></div>;
}

function NotFoundPage() {
  return <div className="content"><EmptyPanel icon={<AlertCircle size={20} />} title="Page not found" copy="This Mission Control route does not exist." /><Link href="/" className="btn" style={{ marginTop: 15 }}>Back to requests</Link></div>;
}

function formatDate(value: string) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return new Intl.DateTimeFormat('en', { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZone: 'UTC' }).format(date);
}

export default App;
