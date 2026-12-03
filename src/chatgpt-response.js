/** Original data from the selected page's own response. No requests or credentials. */
import { readExport } from './export-graph.js';
import { importBranch } from './import.js';
import { LIMITS } from './model.js';
import { toMappingConversation } from './paged-conversation.js';

const encoder = new TextEncoder();
const hosts = new Set(['chatgpt.com', 'chat.openai.com']);
const isChatGPT = (url) =>
  url.protocol === 'https:' &&
  hosts.has(url.hostname) &&
  !url.port &&
  !url.username &&
  !url.password;

export function originalSource(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new TypeError('Choose an open ChatGPT conversation.');
  }
  const match = /^\/(?:g\/[A-Za-z0-9_-]{1,200}\/)?c\/([A-Za-z0-9_-]{1,200})\/?$/u.exec(
    url.pathname,
  );
  if (!isChatGPT(url) || !match)
    throw new TypeError(
      'Original messages require an open ChatGPT conversation, not a shared-page preview.',
    );
  return {
    id: match[1],
    pageUrl: `${url.origin}${url.pathname}`,
    responseUrl: `${url.origin}/backend-api/conversation/${match[1]}`,
  };
}

/** The landing route can supply an explicit DOM snapshot before ChatGPT assigns a conversation id. */
export function unassignedSource(value) {
  const url = new URL(value);
  if (!isChatGPT(url) || !/^\/(?:g\/[A-Za-z0-9_-]{1,200}\/?){0,1}$/u.test(url.pathname))
    return null;
  return { id: 'unsaved', pageUrl: url.origin + url.pathname };
}

export function isSelectedResponse(value, pageUrl) {
  try {
    const expected = originalSource(pageUrl);
    const url = new URL(value);
    // The classic endpoint exactly, or the paged one for the same conversation (its query is
    // only page size and flags). No related endpoints, child frames, auth or other conversations.
    return (
      url.href === expected.responseUrl ||
      (url.origin + url.pathname ===
        expected.responseUrl.replace('/conversation/', '/conversations/') &&
        !url.hash)
    );
  } catch {
    return false;
  }
}

export function readBrowserResponse(body, { pageUrl, responseUrl, capturedAt, method = 'GET' }) {
  const selected = originalSource(pageUrl);
  const origin = new URL(pageUrl).origin;
  if (
    (method === 'GET' && !isSelectedResponse(responseUrl, pageUrl)) ||
    (method === 'POST' &&
      ![`${origin}/backend-api/conversation`, `${origin}/backend-api/f/conversation`].includes(
        responseUrl,
      )) ||
    !['GET', 'POST'].includes(method)
  )
    throw new TypeError('The response does not belong to the selected conversation.');
  if (typeof body !== 'string' || encoder.encode(body).byteLength > LIMITS.maxImportBytes)
    throw new RangeError('The conversation response exceeds the 64 MiB limit.');
  let raw;
  try {
    raw = JSON.parse(body);
  } catch {
    throw new TypeError('The selected page did not return a supported conversation JSON response.');
  }
  let stream;
  if (method === 'POST') {
    stream = raw;
    if (
      !stream ||
      !['observed-response', 'new-conversation', 'partial-history'].includes(stream.coverage) ||
      typeof stream.streamCompleted !== 'boolean' ||
      !Array.isArray(stream.requestMessageIds) ||
      stream.requestMessageIds.length > LIMITS.maxNodes
    )
      throw new TypeError('The observed stream has no valid coverage evidence.');
    raw = stream.conversation;
  }
  raw = toMappingConversation(raw);
  if (
    !raw ||
    Array.isArray(raw) ||
    typeof raw !== 'object' ||
    (raw.id ?? raw.conversation_id) !== selected.id ||
    (raw.id !== undefined && raw.conversation_id !== undefined && raw.id !== raw.conversation_id)
  )
    throw new TypeError('The response conversation ID does not match the selected page.');
  if (typeof raw.current_node !== 'string' || !raw.current_node)
    throw new TypeError('The response does not identify the currently selected branch.');
  const location = stream ? 'observed-stream.conversation' : 'response';
  const [conversation] = readExport(raw);
  const source = {
    id: selected.id,
    type: 'chatgpt-response',
    url: selected.pageUrl,
    locator: location,
    response: {
      url: responseUrl,
      capturedAt,
      observedNodes: Object.keys(raw.mapping).length,
      ...(stream
        ? {
            method,
            ...(stream.socket ? { webSocket: stream.socket } : {}),
            coverage: stream.coverage,
            streamCompleted: stream.streamCompleted,
            requestMessageIds: stream.requestMessageIds,
          }
        : {}),
    },
  };
  const issues = [];
  if (raw.has_more === true || raw.is_truncated === true || raw.next_cursor != null)
    issues.push({
      code: 'response-incomplete',
      message:
        'The page reports more conversation data. This response is not the complete selected branch.',
      sourceLocator: 'response',
    });
  if (raw.page_info?.has_previous_page === true)
    issues.push({
      code: 'earlier-turns-unloaded',
      message:
        'Earlier turns were not loaded by the page. Scroll to the top of the conversation, then Add again.',
      sourceLocator: 'response.page_info',
    });
  if (stream?.coverage === 'partial-history')
    issues.push({
      code: 'history-unobserved',
      message: 'Only this exchange was observed. Earlier conversation history was not available.',
      sourceLocator: location,
    });
  if (stream?.socket)
    issues.push({
      code: 'socket-replay-unverified',
      message:
        'WebSocket text was observed, but complete replay coverage is unverified. A terminal event alone cannot prove all messages were received.',
      sourceLocator: location,
    });
  if (stream && !stream.streamCompleted)
    issues.push({
      code: 'stream-incomplete',
      message:
        'The live answer has not been confirmed complete. Review the source before handing off.',
      sourceLocator: location,
    });
  return { conversation, model: importBranch(conversation, source, undefined, issues) };
}

export function importBrowserResponse(body, evidence) {
  return readBrowserResponse(body, evidence).model;
}
