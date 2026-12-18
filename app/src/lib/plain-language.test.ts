import { describe, expect, it } from 'vitest';
import {
  activityTypeLabel,
  agentAvailabilityLabel,
  agentStateLabel,
  cleanDocumentFilename,
  connectionStatusLabel,
  deriveDocumentTitle,
  derivePlainDocumentSummary,
  documentStatusLabel,
  feedStatusLabel,
  notificationTypeLabel,
  parseDocumentText,
  runStatusLabel,
  taskStatusLabel,
} from './plain-language';

describe('plain-language labels', () => {
  it('uses everyday words for task states', () => {
    const labels = [
      taskStatusLabel('triage'),
      taskStatusLabel('todo'),
      taskStatusLabel('ready'),
      taskStatusLabel('running'),
      taskStatusLabel('blocked'),
      taskStatusLabel('review'),
      taskStatusLabel('done'),
      taskStatusLabel('archived'),
    ];

    expect(labels).toEqual([
      'Needs sorting',
      'Not started',
      'Ready to start',
      'Working',
      'Stuck',
      'Waiting for review',
      'Done',
      'Put away',
    ]);
    expect(labels.join(' ')).not.toMatch(
      /\b(triage|todo|running|blocked|archived|kanban|provenance|dispatch|tenant|bridge|snapshot|cursor|sequence)\b/i,
    );
    expect(taskStatusLabel('unrecognized')).toBe('Other status');
  });

  it('describes connection, feed, run, notification, and agent states plainly', () => {
    expect(connectionStatusLabel('live')).toBe('Connected');
    expect(connectionStatusLabel('cached')).toBe('Saved copy');
    expect(feedStatusLabel('live')).toBe('Up to date');
    expect(feedStatusLabel('offline')).toBe('Unavailable');
    expect(runStatusLabel('succeeded')).toBe('Finished');
    expect(notificationTypeLabel('approval-required')).toBe(
      'Needs your review',
    );
    expect(agentAvailabilityLabel('busy')).toBe('Working');
    expect(agentStateLabel('working')).toBe('Working');
    expect(agentStateLabel('blocked')).toBe('Blocked');
    expect(agentStateLabel('idle')).toBe('Idle');
    expect(agentStateLabel(undefined)).toBe('Not reported');
    expect(documentStatusLabel('approved')).toBe('Approved');
    const firstLevelLabels = [
      connectionStatusLabel('live'),
      feedStatusLabel('cached'),
      runStatusLabel('queued'),
      notificationTypeLabel('blocked'),
      agentAvailabilityLabel('offline'),
      documentStatusLabel('draft'),
      activityTypeLabel('task_archived'),
      activityTypeLabel('run_started'),
    ].join(' ');
    expect(firstLevelLabels).not.toMatch(
      /\b(live|cached|offline|bridge|cursor|sequence|blocked|triage|archived|provenance|dispatch|tenant|kanban)\b/i,
    );
  });
});

describe('document titles and plain summaries', () => {
  it('prefers a document heading when loaded content includes one', () => {
    expect(
      deriveDocumentTitle({
        filename: 'folder/final-report.md',
        taskTitle: 'Prepare the report',
        agentName: 'Writer',
        loadedContent: '# A clear report title\n\n## Full document\nText.',
      }),
    ).toBe('A clear report title');
  });

  it('falls back to task and agent, then to cleaned filename words', () => {
    expect(
      deriveDocumentTitle({
        filename: 'folder/final-report.md',
        taskTitle: 'Prepare the report',
        agentName: 'Writer',
      }),
    ).toBe('Prepare the report · Writer');
    expect(deriveDocumentTitle({ filename: 'folder/final_report-v2.md' })).toBe(
      'Final report v2',
    );
    expect(cleanDocumentFilename('.hidden')).toBe('Hidden');
  });

  it('parses all fields in an “In plain terms” section', () => {
    expect(
      parseDocumentText(`# Review notes

## In plain terms
### What this is
A review of the final draft.
### What I did
Checked the claims and links.
### What it means
The draft is ready for the next step.
### Needs you?
Approve the draft.

## Full document
Raw text stays available.`),
    ).toEqual({
      titleHeading: 'Review notes',
      hasPlainSummaryHeader: true,
      plainSummary: {
        whatThisIs: 'A review of the final draft.',
        whatIDid: 'Checked the claims and links.',
        whatItMeans: 'The draft is ready for the next step.',
        needsYou: 'Approve the draft.',
      },
    });
  });

  it('keeps a partial summary partial and reports when the header is absent', () => {
    expect(
      parseDocumentText(
        '## In plain terms\n### What this is\nA saved outline.',
      ),
    ).toEqual({
      titleHeading: null,
      hasPlainSummaryHeader: true,
      plainSummary: { whatThisIs: 'A saved outline.' },
    });
    expect(
      parseDocumentText('# A document\n\nThis is the opening paragraph.'),
    ).toEqual({
      titleHeading: 'A document',
      hasPlainSummaryHeader: false,
      plainSummary: null,
    });
    expect(parseDocumentText(null)).toEqual({
      titleHeading: null,
      hasPlainSummaryHeader: false,
      plainSummary: null,
    });
  });

  it('fills only summary fields supported by document content and task details', () => {
    const summary = derivePlainDocumentSummary({
      filename: 'handoff.md',
      taskTitle: 'Prepare the handoff',
      taskStatus: 'review',
      agentName: 'Writer',
      content: `# Handoff

The guide explains what the next person should check.

## In plain terms
### What this is
A guide for the next person.
### Needs you?
Review the final wording.`,
    });

    expect(summary).toEqual({
      whatThisIs: 'A guide for the next person.',
      whatIDid: 'The document was created by Writer.',
      whatItMeans:
        'The document says: The guide explains what the next person should check.',
      needsYou:
        'The task is waiting for review. Document summary: Review the final wording.',
    });
  });

  it('uses task status for Needs you and says when available details cannot answer', () => {
    expect(
      derivePlainDocumentSummary({
        filename: 'brief.txt',
        taskTitle: 'Write a brief',
        taskStatus: 'blocked',
        agentName: 'Writer',
      }).needsYou,
    ).toBe(
      'The task is stuck; the available details don’t say whether you need to act.',
    );

    expect(
      derivePlainDocumentSummary({
        filename: 'brief.txt',
        taskTitle: 'Write a brief',
        taskStatus: null,
        agentName: null,
      }),
    ).toEqual({
      whatThisIs: 'A document for “Write a brief”.',
      whatIDid: 'The available details don’t say who created this document.',
      whatItMeans:
        'The available document text doesn’t explain what this means.',
      needsYou: 'The available details don’t say whether you need to act.',
    });

    expect(
      derivePlainDocumentSummary({
        filename: 'brief.txt',
        taskTitle: 'Write a brief',
        agentName: 'Writer',
        content: '# Reader guide\n\nThe guide gives the reader a first step.',
      }).whatThisIs,
    ).toBe('A document titled “Reader guide”.');
  });
});
