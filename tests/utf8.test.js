import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { bundle } from '../scripts/build-webkit.js';
import { createPageObserverScript } from '../src/page-observer.js';
import { utf8ByteLength } from '../src/utf8.js';

test('utf8ByteLength matches TextEncoder across ASCII, CJK, emoji pairs, and lone surrogates', () => {
  const encoder = new TextEncoder();
  const samples = [
    '',
    'hello world',
    '中文 ✓ — Markdown',
    '😀🚀👩‍💻',
    'a'.repeat(16 * 1024 - 1) + '😀' + '中'.repeat(16 * 1024),
    'a'.repeat(16 * 1024 - 1) + '\uD800b' + '中'.repeat(16 * 1024),
    'a\uD800b',
    'a\uDC00b',
    '\uD83D',
    '\u0080\u07FF\u0800\uFFFF',
  ];
  for (const sample of samples) {
    assert.equal(
      utf8ByteLength(sample),
      encoder.encode(sample).byteLength,
      `mismatch for ${JSON.stringify(sample)}`,
    );
  }
});

test('bridge exposes visibility pause/resume and unsent draft detection', async () => {
  const posted = [];
  const listeners = new Map();
  let draftText = '';
  class SyncMessageChannel {
    constructor() {
      const port1 = {};
      const port2 = {};
      port1.postMessage = (data) => port2.onmessage?.({ data });
      port2.postMessage = (data) => port1.onmessage?.({ data });
      this.port1 = port1;
      this.port2 = port2;
    }
  }
  const context = vm.createContext({
    TextEncoder,
    TextDecoder,
    URL,
    Headers,
    Request,
    MessageChannel: SyncMessageChannel,
    Event: class Event {
      constructor(type) {
        this.type = type;
      }
    },
    setTimeout,
    clearTimeout,
    console,
  });
  const form = { querySelector: () => null, querySelectorAll: () => [] };
  const editor = {
    tagName: 'TEXTAREA',
    get value() {
      return draftText;
    },
    closest: () => form,
    querySelector: () => null,
  };
  context.document = {
    hidden: false,
    querySelector: () => ({ querySelector: () => editor, querySelectorAll: () => [] }),
    addEventListener: () => {},
  };
  context.location = {
    href: 'https://chatgpt.com/c/one',
    origin: 'https://chatgpt.com',
    pathname: '/c/one',
  };
  context.history = {
    pushState: (_s, _t, url) => {
      const next = new URL(url, context.location.href);
      context.location.href = next.href;
      context.location.pathname = next.pathname;
    },
    replaceState: () => {},
  };
  context.fetch = async () => ({
    status: 200,
    url: context.location.href,
    headers: new Headers({ 'content-type': 'application/json' }),
    clone() {
      return this;
    },
  });
  context.addEventListener = (type, fn) => {
    if (!listeners.has(type)) listeners.set(type, new Set());
    listeners.get(type).add(fn);
  };
  context.removeEventListener = (type, fn) => listeners.get(type)?.delete(fn);
  context.dispatchEvent = (event) => {
    for (const fn of listeners.get(event.type) ?? []) fn(event);
  };
  context.postMessage = (data, origin, ports) => {
    for (const fn of listeners.get('message') ?? []) {
      fn({ source: context, origin, data, ports });
    }
  };
  context.webkit = { messageHandlers: { handoff: { postMessage: (msg) => posted.push(msg) } } };
  vm.runInContext('globalThis.window = globalThis; globalThis.top = globalThis;', context);

  vm.runInContext(createPageObserverScript(), context);
  vm.runInContext(await bundle(), context);
  assert.equal(vm.runInContext('typeof addToClaudeSetPanelVisible', context), 'function');
  assert.equal(vm.runInContext('addToClaudeDraftState()', context), 'empty');
  draftText = '   unsent question  ';
  assert.equal(vm.runInContext('addToClaudeDraftState()', context), 'draft');
  draftText = '   \n\t ';
  assert.equal(vm.runInContext('addToClaudeDraftState()', context), 'empty');
  vm.runInContext('addToClaudeSetPanelVisible(false); addToClaudeSetPanelVisible(true);', context);
});
