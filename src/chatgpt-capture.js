import { validateConversation } from './model.js';

const visibleIssue = {
  code: 'visible-page-capture',
  message:
    'Text read from the visible page is unverified. Older turns, hidden sources, or the final reply may be missing.',
};

const pendingIssue = {
  code: 'visible-final-response-pending',
  message: 'The visible reply stopped before a final network response was observed.',
};

function visibleModel(snapshot, turns, original = null) {
  if (!turns.length) return null;
  const selectedLeaf = turns.at(-1).id;
  const { source, streaming, truncated } = snapshot;
  const retainedIds = new Set(turns.filter((turn) => turn.originalParts).map((turn) => turn.id));
  return validateConversation({
    schemaVersion: 1,
    source: {
      type: 'dom-snapshot',
      id: source.id,
      url: source.pageUrl,
      title: snapshot.title,
      locator: 'page.turns',
    },
    turns,
    branches: {
      selectedLeaf,
      availableLeaves: [{ id: selectedLeaf, turnCount: turns.length }],
      selection: 'explicit',
    },
    verification: {
      status: 'unverified',
      issues: [
        visibleIssue,
        ...(streaming
          ? [
              {
                code: 'visible-reply-streaming',
                message: 'The page was still showing a reply in progress at capture time.',
              },
            ]
          : []),
        ...(snapshot.networkPending && !streaming ? [pendingIssue] : []),
        ...(truncated
          ? [
              {
                code: 'visible-capture-limit',
                message:
                  'The visible conversation exceeds the capture limit. More rendered content may be missing.',
              },
            ]
          : []),
      ],
    },
    attachments: original?.attachments.filter((file) => retainedIds.has(file.turnId)) ?? [],
  });
}

function words(text) {
  return text.normalize('NFC').replace(/\s+/gu, ' ').trim();
}

function addRendered(turn, displayed) {
  const readable = turn.markdown
    .replace(/\]\(<?https?:[^\s)]+>?\)/giu, ']')
    .replace(/\[(?:[\d, ]+|\?)\]/gu, '')
    .replace(/[*_#~[\]]/gu, '')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');
  const original = words(readable);
  const sourceLinks = new Set(turn.citations.map(({ url }) => url));
  const extra = displayed.filter((row) => {
    const text = words(row.text);
    return (
      (text && !original.includes(text)) ||
      row.links.some((url) => !sourceLinks.has(url) && !turn.markdown.includes(url))
    );
  });
  if (!extra.length) return turn;
  return {
    ...turn,
    renderedMarkdown: extra.map((row) => row.markdown).join('\n\n'),
    sourceLocators: [...turn.sourceLocators, ...extra.flatMap((row) => row.sourceLocators)],
  };
}

/** Reconcile only by message identity and role. Page-only turns remain unverified. */
export function reconcileChatGPTCapture(original, snapshot, { keepOriginalBranch = false } = {}) {
  if (!snapshot?.turns.length) return original;
  if (!original?.turns.length) return visibleModel(snapshot, snapshot.turns);
  if (original.source.url !== snapshot.source.pageUrl) return original;

  const turnByMessage = new Map();
  for (const [index, turn] of original.turns.entries())
    for (const id of turn.sourceMessageIds ?? [turn.id]) turnByMessage.set(id, index);
  const groups = new Map();
  const visible = [];
  let previous = -1,
    conflict = false,
    unmatched = false;
  for (const row of snapshot.turns) {
    const index = turnByMessage.get(row.sourceMessageId);
    const turn = original.turns[index];
    if (!turn || turn.role !== row.role) {
      if (!row.sourceMessageId) continue;
      unmatched = true;
      visible.push({ row });
      continue;
    }
    if (index < previous || (index === previous && visible.at(-1)?.index !== index))
      conflict = true;
    previous = index;
    if (!groups.has(index)) groups.set(index, []);
    groups.get(index).push(row);
    if (visible.at(-1)?.index !== index) visible.push({ index });
  }

  if (!groups.size) {
    // Without stable message identity there is no evidence that these are additional turns.
    return !keepOriginalBranch && snapshot.turns.every((row) => row.sourceMessageId)
      ? visibleModel(snapshot, snapshot.turns)
      : original;
  }
  if (conflict) return keepOriginalBranch ? original : visibleModel(snapshot, snapshot.turns);
  const merged = original.turns.map((turn, index) =>
    groups.has(index) ? addRendered(turn, groups.get(index)) : turn,
  );
  if (unmatched && !snapshot.truncated && !keepOriginalBranch) {
    // Keep preceding history when the rendered window begins at a known anchor.
    // If the endings diverge, follow the branch actually displayed, without mixing two endings.
    const start = visible[0].index ?? 0;
    const ordered = [...merged.slice(0, start)];
    let previousIndex = start - 1;
    let gap = [];
    for (const { row, index } of visible) {
      if (row) {
        gap.push(row);
        continue;
      }
      ordered.push(...(gap.length ? gap : merged.slice(previousIndex + 1, index)), merged[index]);
      previousIndex = index;
      gap = [];
    }
    ordered.push(...(gap.length ? gap : merged.slice(previousIndex + 1)));
    if (new Set(ordered.map((turn) => turn.id)).size === ordered.length)
      return visibleModel(snapshot, ordered, original);
  }
  const issues = merged.flatMap((turn) =>
    turn.renderedMarkdown
      ? [
          {
            code: 'visible-turn-supplement',
            message:
              'A turn includes additional text read from the visible page. This part is unverified.',
            sourceLocator: turn.sourceLocators[0],
          },
        ]
      : [],
  );
  if (!issues.length) return original;
  if (snapshot.networkPending && !snapshot.streaming) issues.push(pendingIssue);
  return validateConversation({
    ...original,
    turns: merged,
    verification: {
      status: original.verification.status,
      issues: [...original.verification.issues, ...issues],
    },
  });
}
