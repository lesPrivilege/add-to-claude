import { importBrowserResponse } from './chatgpt-response.js';
import { validateConversation, verificationStatus } from './model.js';
import { labelText, projectConversation } from './projection.js';
import { sha256Hex } from './sha256.js';
import { utf8ByteLength } from './utf8.js';

export const MAX_MARKDOWN = 16 * 1024 * 1024;

/**
 * The hand-off text for a model, or for some of its turns (`turnIds`, with a scope `note`), plus what
 * the app needs to point file lines at local copies. Line numbers are those of this text.
 */
export function handoff(model, options) {
  return prepareHandoff(validateConversation(model), options);
}

/** The bridge projects only models already validated by capture. */
export function prepareHandoff(model, { turnIds, note, includeTurnList = false } = {}) {
  const lines = {};
  const markdown = projectConversation(model, lines, {
    turnIds,
    note,
    hashTurn: includeTurnList ? sha256Hex : undefined,
  });
  const { selection } = lines;
  if (utf8ByteLength(markdown) > MAX_MARKDOWN)
    throw new Error('This conversation exceeds the 16 MiB context limit.');
  const { turns, attachments, verification } = selection;
  const fileChecks = new Map();
  const generalChecks = [];
  const attachmentLocators = new Set(attachments.map((file) => file.sourceLocator));
  const checks = new Map();
  for (const issue of verification.issues) {
    checks.set(issue.code, (checks.get(issue.code) ?? 0) + 1);
    const { sourceLocator, code } = issue;
    if (!code.startsWith('attachment-') || !attachmentLocators.has(sourceLocator)) {
      generalChecks.push(issue);
    } else if (!fileChecks.has(sourceLocator)) {
      fileChecks.set(sourceLocator, issue);
    } else if (fileChecks.get(sourceLocator).message !== issue.message) {
      // A file line can clear only the first check's message. Keep any other reason partial.
      generalChecks.push(issue);
    }
  }
  const unresolvedMessages = new Set(generalChecks.map((issue) => issue.message));
  return {
    markdown,
    title: model.source.title,
    turns: model.turns.length,
    selectedTurns: turns.length,
    files: attachments.length,
    turnBounds: lines.turnBounds,
    // For each file: the page's id for it (file id or sandbox path) and its message, to fetch it;
    // the line numbers of its file line and of its "download this file" check, to point them at a copy.
    attachments: attachments.map((file) => {
      const check = fileChecks.get(file.sourceLocator);
      return {
        key: file.id,
        id: file.id.slice(file.id.indexOf(':') + 1),
        name: file.name,
        label: labelText(file.name),
        turn: selection.positions.get(file.turnId) ?? 0,
        messageId: file.messageId ?? '',
        line: lines.files.get(file.id),
        check:
          check && !unresolvedMessages.has(check.message) ? lines.checks.get(check.message) : -1,
      };
    }),
    // Whether the hand-off would be verified if every file were available locally.
    verifiedWithFiles:
      verification.status === 'partial' &&
      (fileChecks.size > 0 || attachments.some((file) => file.status !== 'available')) &&
      verificationStatus(model.source, turns, generalChecks, []) === 'verified',
    verification: verification.status,
    issues: [...new Set(verification.issues.map((issue) => issue.message))].slice(0, 5),
    // How many of each content check, by code only: what diagnostics may record about the text.
    checks: Object.fromEntries(checks),
    ...(lines.turnList ? { turnList: lines.turnList } : {}),
  };
}

/** The validated model of one observed conversation response. */
export function compileModel(packet) {
  return importBrowserResponse(packet.body, packet);
}

/** One observed conversation response to the Markdown handed to a composer, plus what the panel shows. */
export function compile(packet, model) {
  return prepareHandoff(model === undefined ? compileModel(packet) : validateConversation(model), {
    includeTurnList: true,
  });
}
