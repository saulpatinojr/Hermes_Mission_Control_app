export type PlainDocumentSummary = {
  whatThisIs?: string;
  whatIDid?: string;
  whatItMeans?: string;
  needsYou?: string;
};

export type ParsedDocumentText = {
  titleHeading: string | null;
  hasPlainSummaryHeader: boolean;
  plainSummary: PlainDocumentSummary | null;
};

export type DocumentPlainSummary = {
  whatThisIs: string;
  whatIDid: string;
  whatItMeans: string;
  needsYou: string;
};

const taskStatusCopy: Record<string, string> = {
  triage: 'Needs sorting',
  todo: 'Not started',
  ready: 'Ready to start',
  running: 'Working',
  blocked: 'Stuck',
  review: 'Waiting for review',
  done: 'Done',
  archived: 'Put away',
};

const feedStatusCopy: Record<string, string> = {
  live: 'Up to date',
  cached: 'Saved copy',
  offline: 'Unavailable',
  demo: 'Demo data',
  disabled: 'Not available for this connection',
};

export function taskStatusLabel(status: string): string {
  return taskStatusCopy[status] ?? 'Other status';
}

export function connectionStatusLabel(status: string): string {
  if (status === 'live') return 'Connected';
  return feedStatusCopy[status] ?? 'Status unavailable';
}

export function feedStatusLabel(status: string): string {
  return feedStatusCopy[status] ?? 'Status unavailable';
}

export function runStatusLabel(status: string): string {
  switch (status) {
    case 'queued':
      return 'Waiting';
    case 'running':
      return 'Working';
    case 'succeeded':
      return 'Finished';
    case 'failed':
      return 'Failed';
    case 'cancelled':
      return 'Stopped';
    default:
      return 'Status unavailable';
  }
}

export function documentStatusLabel(status: string): string {
  switch (status) {
    case 'draft':
      return 'Draft';
    case 'ready':
      return 'Ready';
    case 'approved':
      return 'Approved';
    default:
      return 'Status unavailable';
  }
}

export function notificationTypeLabel(type: string): string {
  switch (type) {
    case 'completed':
      return 'Finished';
    case 'failed':
      return 'Work failed';
    case 'blocked':
      return 'Stuck';
    case 'approval-required':
      return 'Needs your review';
    default:
      return 'Work update';
  }
}

export function agentAvailabilityLabel(status: string): string {
  switch (status) {
    case 'available':
      return 'Available';
    case 'busy':
      return 'Working';
    case 'offline':
      return 'Unavailable';
    default:
      return 'Status unavailable';
  }
}

export function agentStateLabel(state: string | null | undefined): string {
  switch (state) {
    case 'working':
      return 'Working';
    case 'blocked':
      return 'Blocked';
    case 'idle':
      return 'Idle';
    default:
      return 'Not reported';
  }
}

export function activityTypeLabel(type: string): string {
  const normalized = type
    .trim()
    .toLocaleLowerCase()
    .replace(/[\s.-]+/g, '_');
  switch (normalized) {
    case 'task_created':
      return 'Task created';
    case 'task_updated':
      return 'Task updated';
    case 'task_assigned':
      return 'Agent assigned';
    case 'task_blocked':
      return 'Task marked stuck';
    case 'task_unblocked':
      return 'Task marked ready';
    case 'task_completed':
      return 'Task finished';
    case 'task_archived':
      return 'Task put away';
    case 'comment_created':
      return 'Comment added';
    case 'run_started':
      return 'Work started';
    case 'run_completed':
    case 'run_succeeded':
      return 'Work finished';
    case 'run_failed':
      return 'Work failed';
    default:
      return 'Activity update';
  }
}

export function cleanDocumentFilename(filename: string): string {
  const leaf = filename.split(/[\\/]/).filter(Boolean).at(-1) ?? '';
  const extensionIndex = leaf.lastIndexOf('.');
  const withoutExtension =
    extensionIndex > 0 ? leaf.slice(0, extensionIndex) : leaf;
  const words = withoutExtension
    .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
    .replace(/[_\-.]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (!words) return 'Untitled document';
  return words[0]!.toLocaleUpperCase() + words.slice(1);
}

export function deriveDocumentTitle(input: {
  filename: string;
  taskTitle?: string | null;
  agentName?: string | null;
  loadedContent?: string | null;
}): string {
  const heading = parseDocumentText(input.loadedContent).titleHeading;
  if (heading) return heading;

  const taskTitle = input.taskTitle?.trim();
  const agentName = input.agentName?.trim();
  if (taskTitle && agentName) return `${taskTitle} · ${agentName}`;
  if (taskTitle) return taskTitle;
  return cleanDocumentFilename(input.filename);
}

export function derivePlainDocumentSummary(input: {
  filename: string;
  taskTitle?: string | null;
  taskStatus?: string | null;
  agentName?: string | null;
  content?: string | null;
}): DocumentPlainSummary {
  const parsed = parseDocumentText(input.content);
  const title = deriveDocumentTitle({
    filename: input.filename,
    taskTitle: input.taskTitle,
    agentName: input.agentName,
    loadedContent: input.content,
  });
  const firstParagraph = firstMeaningfulParagraph(input.content);
  const taskStatus = input.taskStatus?.trim().toLocaleLowerCase();
  const statusLabel = taskStatus ? taskStatusLabel(taskStatus) : null;
  const taskNeed =
    taskStatus === 'review'
      ? 'The task is waiting for review.'
      : taskStatus === 'blocked'
        ? 'The task is stuck; the available details don’t say whether you need to act.'
        : statusLabel
          ? `The task is marked ${statusLabel}; its status doesn’t say whether you need to act.`
          : null;
  const needsYou = parsed.plainSummary?.needsYou;

  return {
    whatThisIs:
      parsed.plainSummary?.whatThisIs ??
      (parsed.titleHeading
        ? `A document titled “${parsed.titleHeading}”.`
        : input.taskTitle?.trim()
          ? `A document for “${input.taskTitle.trim()}”.`
          : title !== 'Untitled document'
            ? `The file is titled “${title}”.`
            : 'The available details don’t say what this document is about.'),
    whatIDid:
      parsed.plainSummary?.whatIDid ??
      (input.agentName?.trim()
        ? `The document was created by ${input.agentName.trim()}.`
        : 'The available details don’t say who created this document.'),
    whatItMeans:
      parsed.plainSummary?.whatItMeans ??
      (firstParagraph
        ? `The document says: ${firstParagraph}`
        : 'The available document text doesn’t explain what this means.'),
    needsYou: taskNeed
      ? `${taskNeed}${needsYou ? ` Document summary: ${needsYou}` : ''}`
      : (needsYou ??
        'The available details don’t say whether you need to act.'),
  };
}

export function parseDocumentText(
  source: string | null | undefined,
): ParsedDocumentText {
  if (!source?.trim()) {
    return {
      titleHeading: null,
      hasPlainSummaryHeader: false,
      plainSummary: null,
    };
  }

  const lines = source.slice(0, 65_536).replace(/\r\n?/g, '\n').split('\n');
  const firstContent = lines.findIndex((line) => line.trim());
  let frontMatterEnd = -1;
  if (firstContent >= 0 && lines[firstContent]!.trim() === '---') {
    frontMatterEnd = lines.findIndex(
      (line, index) => index > firstContent && line.trim() === '---',
    );
  }

  let titleHeading: string | null = null;
  let inCodeFence = false;
  let inPlainSummary = false;
  let hasPlainSummaryHeader = false;
  let currentField: keyof PlainDocumentSummary | null = null;
  let fieldLines: string[] = [];
  const summary: PlainDocumentSummary = {};

  const saveField = () => {
    if (!currentField) return;
    const value = cleanMarkdownText(fieldLines.join(' '));
    if (value) summary[currentField] = value;
    fieldLines = [];
  };

  const setField = (field: keyof PlainDocumentSummary, value = '') => {
    saveField();
    currentField = field;
    fieldLines = value ? [value] : [];
  };

  for (let index = 0; index < lines.length; index += 1) {
    if (index <= frontMatterEnd) continue;
    const line = lines[index]!.trim();
    if (line.startsWith('```') || line.startsWith('~~~')) {
      inCodeFence = !inCodeFence;
      continue;
    }
    if (inCodeFence || !line) {
      if (inPlainSummary && currentField) fieldLines.push('');
      continue;
    }

    const heading = line.match(/^#{1,6}\s+(.+?)\s*#*$/)?.[1]?.trim();
    const boldLabel = /^\*\*[^*]+\*\*:?$/.test(line)
      ? line.replace(/^\*\*|\*\*:?$/g, '').trim()
      : null;
    const plainHeader = /^in plain terms:?$/i.test(cleanMarkdownText(line));
    const label =
      heading ?? boldLabel ?? (plainHeader ? 'In plain terms' : null);
    if (label && isPlainSummaryHeader(label)) {
      saveField();
      currentField = null;
      inPlainSummary = true;
      hasPlainSummaryHeader = true;
      continue;
    }
    if (label && inPlainSummary) {
      const field = summaryField(label);
      if (field) {
        setField(field);
        continue;
      }
      if (heading && !summaryField(label)) {
        saveField();
        currentField = null;
        inPlainSummary = false;
      }
    }

    if (!titleHeading && heading && !isGenericDocumentHeading(heading)) {
      titleHeading = cleanMarkdownText(heading) || null;
    }

    if (inPlainSummary) {
      const inline = cleanMarkdownText(line).match(
        /^(What this is|What I did|What the agent did|What it means|Needs you\??)\s*:\s*(.*)$/i,
      );
      if (inline) {
        const field = summaryField(inline[1]!);
        if (field) setField(field, inline[2] ?? '');
      } else if (currentField) {
        fieldLines.push(line);
      }
    }
  }
  saveField();

  const plainSummary = Object.keys(summary).length ? summary : null;
  return { titleHeading, hasPlainSummaryHeader, plainSummary };
}

function firstMeaningfulParagraph(
  source: string | null | undefined,
): string | null {
  if (!source?.trim()) return null;
  const lines = source.slice(0, 65_536).replace(/\r\n?/g, '\n').split('\n');
  let inCodeFence = false;
  let inPlainSummary = false;
  let inFrontMatter = false;
  let seenContent = false;
  let paragraph: string[] = [];
  const flush = () => {
    const value = cleanMarkdownText(paragraph.join(' '));
    paragraph = [];
    if (!value || isGenericDocumentHeading(value)) return null;
    return value.slice(0, 420);
  };

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!seenContent && line) {
      seenContent = true;
      inFrontMatter = line === '---';
      if (inFrontMatter) continue;
    }
    if (inFrontMatter) {
      if (line === '---') inFrontMatter = false;
      continue;
    }
    if (line.startsWith('```') || line.startsWith('~~~')) {
      inCodeFence = !inCodeFence;
      continue;
    }
    if (inCodeFence) continue;
    if (!line) {
      const value = flush();
      if (value) return value;
      continue;
    }
    const heading = line.match(/^#{1,6}\s+(.+?)\s*#*$/)?.[1]?.trim();
    const label =
      heading ??
      (/^\*\*[^*]+\*\*:?$/.test(line)
        ? line.replace(/^\*\*|\*\*:?$/g, '').trim()
        : null);
    const plainHeader = /^in plain terms:?$/i.test(cleanMarkdownText(line));
    if (plainHeader || (label && isPlainSummaryHeader(label))) {
      inPlainSummary = true;
      const value = flush();
      if (value) return value;
      continue;
    }
    if (inPlainSummary) {
      const fieldHeading = heading && summaryField(heading);
      const inlineField = cleanMarkdownText(line).match(
        /^(What this is|What I did|What the agent did|What it means|Needs you\??)\s*:/i,
      );
      if (fieldHeading || inlineField) continue;
      if (heading) {
        inPlainSummary = false;
        const value = flush();
        if (value) return value;
        continue;
      }
      continue;
    }
    if (heading) {
      const value = flush();
      if (value) return value;
      continue;
    }
    if (line.startsWith('---')) continue;
    paragraph.push(line);
  }
  return flush();
}

function summaryField(label: string): keyof PlainDocumentSummary | null {
  const normalized = label.replace(/[?:]/g, '').trim().toLocaleLowerCase();
  switch (normalized) {
    case 'what this is':
      return 'whatThisIs';
    case 'what i did':
    case 'what the agent did':
      return 'whatIDid';
    case 'what it means':
      return 'whatItMeans';
    case 'needs you':
      return 'needsYou';
    default:
      return null;
  }
}

function isPlainSummaryHeader(label: string): boolean {
  return (
    label.replace(/[*_:]/g, '').trim().toLocaleLowerCase() === 'in plain terms'
  );
}

function isGenericDocumentHeading(label: string): boolean {
  const normalized = label.trim().toLocaleLowerCase();
  return (
    normalized === 'in plain terms' ||
    normalized === 'full document' ||
    normalized === 'details' ||
    summaryField(label) !== null
  );
}

function cleanMarkdownText(value: string): string {
  return value
    .replace(/\*\*|__/g, '')
    .replace(/`/g, '')
    .replace(/^\s*[-*>]\s*/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}
