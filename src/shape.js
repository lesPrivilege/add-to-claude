import { citationSources } from './export-citations.js';
import { readableMarkdown } from './chatgpt-markup.js';
import { isInternalMessage } from './message-visibility.js';
import { toMappingConversation } from './paged-conversation.js';

const roles = ['user', 'assistant', 'tool', 'system', 'developer'];
const contentTypes = [
  'text',
  'multimodal_text',
  'code',
  'execution_output',
  'thoughts',
  'reasoning_recap',
  'model_editable_context',
  'user_editable_context',
  'tether_browsing_display',
  'tether_quote',
];
const statuses = ['in_progress', 'finished_successfully', 'finished_with_error', 'incomplete'];
const recipients = ['all', 'python', 'web', 'web.run', 'browser', 'image_gen', 'canmore', 'bio'];
const channels = ['analysis', 'commentary', 'final'];
const referenceTypes = [
  'webpage',
  'webpage_extended',
  'grouped_webpages',
  'search_result',
  'search_result_group',
  'image_group',
  'image',
  'file',
  'file_citation',
  'oai_citation',
  'citation',
];
const booleans = [true, false];
const weights = [0, 1];
const fields = new Set([
  'attachments',
  'citations',
  'content_references',
  'is_visually_hidden_from_conversation',
  'message_type',
  'model_slug',
  'default_model_slug',
  'request_id',
  'finish_details',
  'search_result_groups',
  'search_results',
  'parent_id',
  'recipient',
  'channel',
  'url',
  'title',
  'snippet',
  'source',
  'type',
  'matched_text',
  'start_idx',
  'end_idx',
  'refs',
  'ref_id',
  'items',
  'entries',
  'attribution',
  'thumbnail_url',
  'images',
  'published_at',
]);

const fixed = (value, allowed) =>
  value === undefined || value === null || value === ''
    ? '-'
    : allowed.includes(value)
      ? String(value)
      : 'other';

// Field names are page-controlled too. Only report the names we already recognize.
function fieldList(keys, label = (key) => key) {
  const known = keys.filter((key) => fields.has(key));
  const labels = known.sort().map(label);
  if (keys.length > known.length) labels.push(`other-fields:${keys.length - known.length}`);
  return labels.join(',');
}

// A record's field names, with those of the records a list field holds: `items[url,title]`.
function fieldNames(record) {
  return fieldList(Object.keys(record), (key) => {
    const value = record[key];
    if (!Array.isArray(value)) return key;
    const inner = new Set();
    for (const item of value)
      if (item && typeof item === 'object') for (const name of Object.keys(item)) inner.add(name);
    return inner.size ? `${key}[${fieldList([...inner])}]` : key;
  });
}

// Under a message's line: the shape of each kind of source it holds, and how its images resolve.
function sourceLines(message, index) {
  const metadata = message.metadata ?? {};
  const references = Array.isArray(metadata.content_references) ? metadata.content_references : [];
  const kinds = new Map();
  for (const reference of references) {
    if (!reference || typeof reference !== 'object') continue;
    const line = `${index + 1} source ${fixed(reference.type, referenceTypes)} ${fieldNames(reference)}`;
    kinds.set(line, (kinds.get(line) ?? 0) + 1);
  }
  const lines = [...kinds].map(([line, count]) => `${line} x${count}`);
  const parts = Array.isArray(message.content?.parts)
    ? message.content.parts.filter((part) => typeof part === 'string')
    : [];
  if (!parts.some((part) => part.includes('<AsyncImage'))) return lines;
  const { images } = readableMarkdown(parts.join('\n\n'));
  if (images.length) {
    const { sourceById } = citationSources(metadata, '');
    const resolved = images.filter((ref) => sourceById.has(ref)).length;
    lines.push(`${index + 1} images ${images.length} with-source ${resolved}`);
  }
  return lines;
}

/**
 * The selected branch's messages, root first, one line each with only their structural fields and
 * whether the importer leaves them out, then the field names of their sources. Diagnostics carry it
 * so a change in ChatGPT's data that hides or folds turns, or moves sources, shows without any of the
 * conversation's text.
 */
export function describeShape(body) {
  const raw = JSON.parse(body);
  return describeConversationShape(toMappingConversation(raw?.conversation ?? raw));
}

export function describeConversationShape(conversation) {
  const mapping = conversation?.mapping;
  if (!mapping || typeof mapping !== 'object') return ['no mapping'];
  const path = [];
  const seen = new Set();
  for (
    let id = conversation.current_node;
    mapping[id] && !seen.has(id) && path.length < 2000;
    id = mapping[id].parent
  ) {
    seen.add(id);
    if (mapping[id].message) path.push(mapping[id].message);
  }
  return path
    .reverse()
    .flatMap((message, index) => [
      [
        index + 1,
        isInternalMessage(message) ? 'LEFT OUT' : 'turn',
        fixed(message.author?.role, roles),
        fixed(message.content?.content_type, contentTypes),
        fixed(message.status, statuses),
        `end=${fixed(message.end_turn, booleans)}`,
        `to=${fixed(message.recipient, recipients)}`,
        `ch=${fixed(message.channel, channels)}`,
        `w=${fixed(message.weight, weights)}`,
        `hidden=${message.metadata?.is_visually_hidden_from_conversation === true}`,
        `meta=${fieldList(Object.keys(message.metadata ?? {})) || '-'}`,
      ].join(' '),
      ...sourceLines(message, index),
    ]);
}
