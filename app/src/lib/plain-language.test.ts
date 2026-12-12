import { describe, expect, it } from 'vitest';
import {
  agentAvailabilityLabel,
  cleanDocumentFilename,
  connectionStatusLabel,
  deriveDocumentTitle,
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
    expect(labels.join(' ')).not.toMatch(/\b(triage|todo|running|blocked|archived|kanban|provenance|dispatch|tenant|bridge|snapshot|cursor|sequence)\b/i);
    expect(taskStatusLabel('unrecognized')).toBe('Other status');
  });

  it('describes connection, feed, run, notification, and agent states plainly', () => {
    expect(connectionStatusLabel('live')).toBe('Connected');
    expect(connectionStatusLabel('cached')).toBe('Saved copy');
    expect(feedStatusLabel('live')).toBe('Up to date');
    expect(feedStatusLabel('offline')).toBe('Unavailable');
    expect(runStatusLabel('succeeded')).toBe('Finished');
    expect(notificationTypeLabel('approval-required')).toBe('Needs your review');
    expect(agentAvailabilityLabel('busy')).toBe('Working');
    expect(`${connectionStatusLabel('live')} ${feedStatusLabel('live')}`).not.toMatch(/\blive\b/i);
  });
});

describe('document titles and plain summaries', () => {
  it('prefers a document heading when loaded content includes one', () => {
    expect(deriveDocumentTitle({
      filename: 'folder/final-report.md',
      taskTitle: 'Prepare the report',
      agentName: 'Writer',
      loadedContent: '# A clear report title\n\n## Full document\nText.',
    })).toBe('A clear report title');
  });

  it('falls back to task and agent, then to cleaned filename words', () => {
    expect(deriveDocumentTitle({
      filename: 'folder/final-report.md',
      taskTitle: 'Prepare the report',
      agentName: 'Writer',
    })).toBe('Prepare the report · Writer');
    expect(deriveDocumentTitle({ filename: 'folder/final_report-v2.md' })).toBe('Final report v2');
    expect(cleanDocumentFilename('.hidden')).toBe('Hidden');
  });

  it('parses all fields in an “In plain terms” section', () => {
    expect(parseDocumentText(`# Review notes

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
Raw text stays available.`)).toEqual({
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
    expect(parseDocumentText('## In plain terms\n### What this is\nA saved outline.')).toEqual({
      titleHeading: null,
      hasPlainSummaryHeader: true,
      plainSummary: { whatThisIs: 'A saved outline.' },
    });
    expect(parseDocumentText('# A document\n\nThis is the opening paragraph.')).toEqual({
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
});
