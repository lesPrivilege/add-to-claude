import { originalSource, unassignedSource } from './chatgpt-response.js';
import { LIMITS, safeUrl } from './model.js';
import { utf8ByteLength } from './utf8.js';

const roleSelector = '[data-message-author-role="user"], [data-message-author-role="assistant"]';
const mediaSelector = 'img, canvas, video, svg[role="img"], svg[aria-label]';
const invisible = '[hidden], [inert], [aria-hidden="true"], .sr-only';
const excluded = `script, style, template, noscript, iframe, form, input, textarea, select, [contenteditable="true"], ${invisible}, [role="toolbar"], [data-testid*="copy"], [data-testid^="voice-"]`;
const streamingSelector =
  'button[data-testid="stop-button"], button[aria-label="Stop generating"], [data-is-streaming="true"]';
export function hasLiveReply(chat) {
  const visibility = new WeakMap();
  return [...chat.querySelectorAll(streamingSelector)].some(
    (node) => !hiddenInTree(node, visibility, invisible),
  );
}

const identifier = /^[A-Za-z0-9_-]{1,200}$/u;
const clean = (text) => text.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/gu, '');
const escape = (text) =>
  text
    .replace(/[&<>]/gu, (char) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' })[char])
    .replace(/[\\[`\]*_~#|!]/gu, '\\$&');

function hidden(element, filter = excluded) {
  if (element.matches(filter)) return true;
  const style = getComputedStyle(element);
  return (
    style.display === 'none' ||
    style.visibility === 'hidden' ||
    style.visibility === 'collapse' ||
    style.contentVisibility === 'hidden' ||
    style.opacity === '0'
  );
}

function hiddenInTree(element, visibility, filter = excluded) {
  for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
    let skip = visibility.get(ancestor);
    if (skip === undefined) {
      skip = hidden(ancestor, filter);
      visibility.set(ancestor, skip);
    }
    if (skip) return true;
  }
  return false;
}

function fence(text, character, minimum) {
  let length = minimum;
  for (const run of text.matchAll(character === '`' ? /`+/gu : /~+/gu))
    length = Math.max(length, run[0].length + 1);
  return character.repeat(length);
}

function readableLink(node, page) {
  const href = node.getAttribute(node.localName === 'img' ? 'src' : 'href');
  if (!href) return null;
  let parsed;
  try {
    parsed = new URL(href, page);
  } catch {
    return null;
  }
  const url = parsed && safeUrl(parsed.href);
  // Download URLs can carry a temporary signature. Keep them in the WebKit download path.
  if (
    !url ||
    parsed.hostname.endsWith('.oaiusercontent.com') ||
    (parsed.origin === location.origin && parsed.pathname.startsWith('/backend-api/')) ||
    (node.localName === 'img' &&
      [...parsed.searchParams.keys()].some((key) =>
        /^(?:sig|signature|token|access_token|x-amz-signature|x-goog-signature)$/iu.test(key),
      ))
  )
    return null;
  return url;
}

function serialize(element, page, budget) {
  const links = new Set();
  const plain = [];
  let bytes = 0,
    visited = 0;
  const read = (node, depth = 0, raw = false) => {
    if (++visited > LIMITS.maxNodes || depth > 128)
      throw new RangeError('Rendered turn is too large.');
    if (node.nodeType === Node.TEXT_NODE) {
      bytes += node.length;
      if (bytes > LIMITS.maxTextBytes) throw new RangeError('Rendered turn is too large.');
      const text = clean(node.data);
      plain.push(text);
      return raw
        ? text
        : escape(text)
            .replace(/\s+/gu, ' ')
            .replace(/^([ \t]*)([-+>]|\d+\.)(?=\s)/u, '$1\\$2');
    }
    if (node.nodeType !== Node.ELEMENT_NODE || (node !== element && hidden(node))) return '';
    const tag = node.localName;
    const children = (verbatim = raw) => {
      const parts = [];
      for (const child of node.childNodes) parts.push(read(child, depth + 1, verbatim));
      return parts.join('');
    };
    const boundary = () => plain.push(' ');
    if (tag === 'br') {
      boundary();
      return '\n';
    }
    if (node.matches(mediaSelector)) {
      const label = clean(
        node.getAttribute('alt') ||
          node.getAttribute('aria-label') ||
          (tag === 'svg' ? (node.querySelector('title')?.textContent ?? '') : ''),
      ).trim();
      if (label) plain.push(' ', label, ' ');
      const url = tag === 'img' ? readableLink(node, page) : null;
      if (url && links.size < 1000) {
        links.add(url);
        return `[${escape(label || 'Image')}](<${url.replace(/[<>]/gu, encodeURIComponent)}>)`;
      }
      if (!label) {
        const placeholder = tag === 'svg' ? 'Image' : 'Visible media';
        plain.push(' ', placeholder, ' ');
        return placeholder;
      }
      return escape(label);
    }
    if (tag === 'pre') {
      boundary();
      // ChatGPT can add a language label and toolbar around the code within the pre.
      const code = node.querySelector('code');
      const text = code ? read(code, depth + 1, true) : children(true);
      boundary();
      const language =
        /(?:^|\s)language-([A-Za-z0-9_+.#-]{1,64})(?:\s|$)/u.exec(code?.className ?? '')?.[1] ?? '';
      const marker = fence(text, '~', 3);
      return `\n\n${marker}${language}\n${text}${text.endsWith('\n') ? '' : '\n'}${marker}\n\n`;
    }
    if (tag === 'code' && !raw) {
      const text = children(true);
      const marker = fence(text, '`', 1);
      return `${marker} ${text} ${marker}`;
    }
    if (tag === 'tr') {
      boundary();
      const cells = [];
      for (const cell of node.children)
        if (['td', 'th'].includes(cell.localName) && !hidden(cell)) {
          cells.push(
            read(cell, depth + 1)
              .trim()
              .replace(/\s*\n\s*/gu, ' '),
          );
          boundary();
        }
      return cells.length ? `| ${cells.join(' | ')} |\n` : '';
    }
    if (tag === 'table') {
      const rows = children()
        .trim()
        .split('\n')
        .filter((line) => line.startsWith('|'));
      if (!rows.length) return '';
      const width = node.rows[0]?.cells.length ?? 1;
      const rule = `| ${Array(width).fill('---').join(' | ')} |`;
      if (node.rows[0]?.querySelector('th')) rows.splice(1, 0, rule);
      else rows.unshift(`| ${Array(width).fill(' ').join(' | ')} |`, rule);
      return `\n\n${rows.join('\n')}\n\n`;
    }
    if (tag === 'a' && !raw) {
      const label = children().trim();
      const url = readableLink(node, page);
      if (!url || !label) return label;
      if (links.size < 1000) links.add(url);
      return `[${label}](<${url.replace(/[<>]/gu, encodeURIComponent)}>)`;
    }
    if (tag === 'details' && !node.open) {
      const summary = [...node.children].find((child) => child.localName === 'summary');
      return summary ? read(summary, depth + 1) : '';
    }
    const block =
      /^(?:h[1-6]|p|div|article|section|li|ul|ol|blockquote|details|summary|figcaption|caption)$/u.test(
        tag,
      );
    if (block) boundary();
    let value = children();
    if (block) boundary();
    if (raw) return value;
    if (['strong', 'b'].includes(tag) && value.trim()) return `**${value}**`;
    if (['em', 'i'].includes(tag) && value.trim()) return `*${value}*`;
    if (!block || !value.trim()) return value;
    value = value.trim();
    if (/^h[1-6]$/u.test(tag)) value = `${'#'.repeat(Number(tag[1]))} ${value}`;
    if (tag === 'blockquote')
      value = value
        .split('\n')
        .map((line) => `> ${line}`)
        .join('\n');
    if (tag === 'li') {
      const parent = node.parentElement;
      const previous = node.previousElementSibling;
      const number = previous?.localName === 'li' ? 1 : Math.max(1, parent?.start || 1);
      const marker = parent?.localName === 'ol' ? `${number}.` : '-';
      return `${marker} ${value.replaceAll('\n', '\n    ')}\n`;
    }
    return `\n\n${value}\n\n`;
  };
  const markdown = read(element).trim();
  const text = plain.join('').trim();
  budget.count -= utf8ByteLength(markdown);
  return { markdown, text, links: [...links] };
}

// Captures only the currently mounted chat. Cache per message node and schedule a quiet read,
// so tokens and page chrome do not repeatedly serialize the whole reply or its history.
export function watchChatGPTDom(
  onSnapshot,
  networkReplying,
  { onDomChanged = () => {}, currentURL = () => location.href } = {},
) {
  if (
    typeof document === 'undefined' ||
    typeof MutationObserver === 'undefined' ||
    location.protocol !== 'https:' ||
    !['chatgpt.com', 'chat.openai.com'].includes(location.hostname)
  )
    return {
      schedule() {},
      pause() {},
      resume() {},
      startReply() {},
      retry() {},
      read() {},
      media() {
        return [];
      },
    };
  let cache = new WeakMap(),
    timer,
    quietUntil = 0,
    sawStreaming = false,
    observing = false,
    paused = false,
    selected,
    previous,
    revision = 0,
    previousRows = [];
  const owner = new WeakMap();
  const main = () => document.querySelector('main, [role="main"]');
  const pageKey = () => {
    const url = new URL(currentURL());
    return url.origin + url.pathname;
  };
  const bindRow = (row, page) => {
    const id = row.getAttribute('data-message-id') ?? '';
    if (owner.get(row)?.id !== id) owner.set(row, { page, id });
  };
  const bind = () => {
    const page = pageKey();
    const rows = main()?.querySelectorAll(roleSelector) ?? [];
    for (let index = 0; index < Math.min(rows.length, LIMITS.maxTurns); index++) {
      bindRow(rows[index], page);
    }
  };
  // A React view can retain the previous route's DOM briefly after the URL changes.
  // Bind a node and its message ID to the route where it was first observed.
  const sameRow = (row, id) => {
    const seen = owner.get(row);
    return seen?.id === id ? seen.page : undefined;
  };
  const capture = ({
    requested = false,
    allowUnassigned = false,
    probeOnly = false,
    retry = false,
  } = {}) => {
    let source;
    let unassigned = false;
    try {
      source = originalSource(currentURL());
    } catch {
      if (!allowUnassigned) return;
      source = unassignedSource(currentURL());
      if (!source) return;
      unassigned = true;
    }
    if (source.pageUrl !== selected) {
      selected = source.pageUrl;
      cache = new WeakMap();
      previous = undefined;
      previousRows = [];
      sawStreaming = false;
    }
    const chat = main();
    if (!chat) return;
    const networkPending = networkReplying();
    const live = hasLiveReply(chat);
    if (networkPending && live) sawStreaming = true;
    const streaming = live || (networkPending && !sawStreaming);
    if (probeOnly || (streaming && !requested)) return;
    const visibility = new WeakMap();
    const rows = [...chat.querySelectorAll(roleSelector)];
    const budget = { count: LIMITS.maxTextBytes };
    const turns = [],
      ids = new Set();
    let truncated = false,
      stale = false;
    for (const [index, row] of rows.entries()) {
      if (index >= LIMITS.maxTurns) {
        truncated = true;
        break;
      }
      if (row.parentElement?.closest(roleSelector)) continue;
      const id = row.getAttribute('data-message-id') ?? '';
      const seen = sameRow(row, id);
      if (seen && seen !== selected) {
        stale = true;
        continue;
      }
      owner.set(row, { page: selected, id });
      if (hiddenInTree(row, visibility)) continue;
      const sourceMessageId = identifier.test(id) ? id : undefined;
      if (sourceMessageId && ids.has(sourceMessageId)) continue;
      try {
        let body = cache.get(row);
        if (body) budget.count -= body.bytes;
        else {
          const before = budget.count;
          body = serialize(row, selected, budget);
          body.bytes = before - budget.count;
          cache.set(row, body);
        }
        if (budget.count < 0) throw new RangeError('Rendered chat is too large.');
        if (!body.markdown) continue;
        if (sourceMessageId) ids.add(sourceMessageId);
        turns.push({
          id: sourceMessageId ?? `visible:${index + 1}`,
          sourceMessageId,
          role: row.getAttribute('data-message-author-role'),
          renderedIndex: index,
          sourceLocators: [`page.turns[${index}]`],
          contentFidelity: 'rendered-text',
          ...body,
        });
      } catch {
        truncated = true;
        break;
      }
    }
    // During navigation, a mixture of outgoing and incoming DOM is not a stable snapshot.
    if (stale) return;
    previousRows = rows;
    const title = clean(document.title).trim().slice(0, 500) || 'ChatGPT conversation';
    const next = { source, title, turns, streaming, networkPending, truncated };
    if (unassigned) {
      const first = turns[0];
      if (first?.role !== 'user' || !first.sourceMessageId) return;
      const prompt = rows[first.renderedIndex];
      // The URL can outlive several first prompts. Keep the capture tied to this prompt and main view.
      next.anchorIsCurrent = (confirmOnlyPrompt = false) => {
        if (
          pageKey() !== source.pageUrl ||
          !prompt.isConnected ||
          main() !== chat ||
          !chat.contains(prompt) ||
          !prompt.matches('[data-message-author-role="user"]') ||
          prompt.getAttribute('data-message-id') !== first.sourceMessageId
        )
          return false;
        if (!confirmOnlyPrompt) return true;
        const visible = new WeakMap();
        const prompts = chat.querySelectorAll('[data-message-author-role="user"]');
        if (prompts.length > LIMITS.maxTurns || hiddenInTree(prompt, visible)) return false;
        for (const other of prompts) {
          if (
            other !== prompt &&
            !other.parentElement?.closest(roleSelector) &&
            !hiddenInTree(other, visible)
          )
            return false;
        }
        return true;
      };
      if (!next.anchorIsCurrent(true)) return;
    }
    if (requested) return next;
    if (retry && !turns.length) return;
    const sameTurns =
      previous?.source.pageUrl === selected &&
      previous.truncated === truncated &&
      previous.turns.length === turns.length &&
      turns.every((turn, index) => {
        const last = previous.turns[index];
        return (
          turn.id === last.id &&
          turn.role === last.role &&
          turn.markdown === last.markdown &&
          turn.renderedIndex === last.renderedIndex
        );
      });
    const unchanged =
      sameTurns &&
      previous.title === title &&
      previous.streaming === streaming &&
      previous.networkPending === networkPending;
    if ((!retry && unchanged) || (!turns.length && !previous?.turns.length)) return;
    if (!sameTurns) revision++;
    previous = { ...next, revision };
    return onSnapshot(previous, retry);
  };
  const quietPeriod = 400;
  const check = () => {
    timer = undefined;
    const remaining = quietUntil - performance.now();
    if (remaining <= 0) {
      capture();
      return;
    }
    // During a burst, only look for the stop control, at most once per quiet period.
    // Seeing it once lets a settled DOM fall back when the observer's transport is still open.
    if (networkReplying() && !sawStreaming) capture({ probeOnly: true });
    const delay = networkReplying() && !sawStreaming ? quietPeriod : remaining;
    timer = setTimeout(check, delay);
  };
  const schedule = () => {
    if (paused) return;
    quietUntil = performance.now() + quietPeriod;
    timer ??= setTimeout(check, quietPeriod);
  };
  const observer = new MutationObserver((changes) => {
    let relevant = false;
    let page;
    const seenWrappers = new Set();
    for (const change of changes) {
      const element =
        change.target.nodeType === Node.ELEMENT_NODE ? change.target : change.target.parentElement;
      const row = element?.closest(roleSelector);
      if (row) {
        bindRow(row, (page ??= pageKey()));
        cache.delete(row);
        relevant = true;
      } else if (change.type === 'childList') {
        const affectsChat = (node) =>
          node.nodeType === Node.ELEMENT_NODE &&
          (node.matches(`main, [role="main"], ${roleSelector}, ${streamingSelector}, title`) ||
            node.querySelector(`main, [role="main"], ${roleSelector}, ${streamingSelector}`));
        if ([...change.addedNodes, ...change.removedNodes].some(affectsChat)) {
          relevant = true;
          page ??= pageKey();
          for (const node of change.addedNodes) {
            if (node.nodeType !== Node.ELEMENT_NODE) continue;
            if (node.matches(roleSelector) && node.closest('main, [role="main"]'))
              bindRow(node, page);
            for (const child of node.querySelectorAll(roleSelector))
              if (child.closest('main, [role="main"]')) bindRow(child, page);
          }
        }
      } else if (element && !seenWrappers.has(element)) {
        seenWrappers.add(element);
        const attr = change.attributeName;
        // High-frequency style/class tweaks on outer scroll/layout wrappers during streaming should
        // not wipe cached rows unless the wrapper actually hides them or carries the stop control.
        const isStyleOrClass = attr === 'class' || attr === 'style';
        const wrapsRows =
          previousRows.length > 0 && previousRows.some((old) => element.contains(old));
        if (
          element.matches(`[data-message-author-role], ${streamingSelector}`) ||
          element.closest('main, [role="main"]') ||
          wrapsRows
        ) {
          if (wrapsRows && (!isStyleOrClass || hidden(element))) {
            for (const old of previousRows) if (element.contains(old)) cache.delete(old);
          }
          if (
            !isStyleOrClass ||
            element.matches(streamingSelector) ||
            (wrapsRows && hidden(element)) ||
            element.querySelector(streamingSelector)
          )
            relevant = true;
        }
      }
    }
    if (relevant) {
      onDomChanged();
      schedule();
    }
  });
  const observerOptions = {
    childList: true,
    subtree: true,
    characterData: true,
    attributes: true,
    attributeFilter: [
      'data-message-id',
      'data-message-author-role',
      'data-is-streaming',
      'data-testid',
      'hidden',
      'aria-hidden',
      'aria-label',
      'href',
      'inert',
      'class',
      'style',
      'src',
      'srcset',
      'alt',
      'open',
    ],
  };
  const startObserving = () => {
    if (observing || paused) return;
    observing = true;
    observer.observe(document, observerOptions);
  };
  const stopObserving = () => {
    if (observing) {
      observing = false;
      observer.disconnect();
    }
    if (timer !== undefined) {
      clearTimeout(timer);
      timer = undefined;
    }
    previousRows = [];
    cache = new WeakMap();
  };
  addEventListener('add-to-claude:before-navigation', () => {
    bind();
    previousRows = [];
  });
  addEventListener('add-to-claude:assigned-conversation', () => {
    const page = pageKey();
    for (const row of main()?.querySelectorAll(roleSelector) ?? []) {
      const seen = owner.get(row);
      if (seen && /^\/(?:g\/[A-Za-z0-9_-]+\/?)?$/u.test(new URL(seen.page).pathname))
        owner.set(row, { ...seen, page });
    }
    schedule();
  });
  addEventListener('pagehide', () => {
    stopObserving();
    previous = undefined;
  });
  const resume = () => {
    if (paused) return;
    startObserving();
    schedule();
  };
  addEventListener('pageshow', (event) => {
    if (event.persisted) previous = undefined;
    resume();
  });
  resume();
  const media = (page, turns) => {
    if (page !== selected || !innerWidth || !innerHeight) return [];
    const byMessage = new Map();
    for (const [index, turn] of turns.entries())
      for (const id of turn.sourceMessageIds ?? [turn.sourceMessageId ?? turn.id])
        byMessage.set(id, { turn: index + 1, role: turn.role });
    const captures = [];
    const visibility = new WeakMap();
    const rows = previousRows.length
      ? previousRows
      : [...(main()?.querySelectorAll(roleSelector) ?? [])];
    for (const row of rows) {
      const id = row.getAttribute('data-message-id') ?? '';
      const owner = byMessage.get(id);
      if (
        !row.isConnected ||
        sameRow(row, id) !== page ||
        !owner ||
        hiddenInTree(row, visibility) ||
        owner.role !== row.getAttribute('data-message-author-role')
      )
        continue;
      const visuals = row.querySelectorAll(mediaSelector);
      for (const [index, node] of Array.from(visuals).entries()) {
        if (
          hiddenInTree(node, visibility) ||
          (node.localName === 'img' && (!node.complete || !node.naturalWidth))
        )
          continue;
        const bounds = node.getBoundingClientRect();
        let { left, top, right, bottom } = bounds;
        for (let parent = node.parentElement; parent; parent = parent.parentElement) {
          const style = getComputedStyle(parent);
          const clipsX = /^(?:hidden|clip|auto|scroll)$/u.test(style.overflowX);
          const clipsY = /^(?:hidden|clip|auto|scroll)$/u.test(style.overflowY);
          if (!clipsX && !clipsY) continue;
          const rect = parent.getBoundingClientRect();
          if (clipsX) [left, right] = [Math.max(left, rect.left), Math.min(right, rect.right)];
          if (clipsY) [top, bottom] = [Math.max(top, rect.top), Math.min(bottom, rect.bottom)];
        }
        [left, top, right, bottom] = [
          Math.max(0, left),
          Math.max(0, top),
          Math.min(innerWidth, right),
          Math.min(innerHeight, bottom),
        ];
        if (right - left < 24 || bottom - top < 24) continue;
        const hit = document.elementFromPoint((left + right) / 2, (top + bottom) / 2);
        if (!hit || !node.contains(hit)) continue;
        const round = (value) => Math.round(value * 10000) / 10000;
        captures.push({
          turn: owner.turn,
          message: id,
          visual: index + 1,
          x: round(left / innerWidth),
          y: round(top / innerHeight),
          width: round((right - left) / innerWidth),
          height: round((bottom - top) / innerHeight),
        });
        if (captures.length === 24) return captures;
      }
    }
    return captures;
  };
  return {
    schedule,
    pause() {
      paused = true;
      stopObserving();
    },
    resume() {
      paused = false;
      resume();
    },
    startReply() {
      sawStreaming = false;
    },
    retry() {
      // Stop can disappear before the final render. Let the scheduled capture settle first.
      if (performance.now() < quietUntil) return;
      cache = new WeakMap();
      return capture({ retry: true });
    },
    read(allowUnassigned = false) {
      cache = new WeakMap();
      return capture({ requested: true, allowUnassigned });
    },
    media,
  };
}
