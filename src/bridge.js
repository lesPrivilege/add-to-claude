import { prepareHandoff } from './compile.js';
import { reconcileChatGPTCapture } from './chatgpt-capture.js';
import { hasLiveReply, watchChatGPTDom } from './chatgpt-dom.js';
import { readBrowserResponse } from './chatgpt-response.js';
import { LIMITS } from './model.js';
import { describeConversationShape } from './shape.js';

// Runs in the app's own WebKit content world. The page shares the DOM but cannot see this code or
// the native handler. The observer hands over one private port at document start, before any page
// script runs; only packets on that port are compiled, and only the result is passed on.
const handler = globalThis.webkit?.messageHandlers?.handoff;
if (handler && window === top && !globalThis.__addToClaudeBridge) {
  globalThis.__addToClaudeBridge = true;
  const currentPage = () => location.origin + location.pathname;
  let original = null;
  let snapshot = null;
  let supersededDomRevision = null;
  let last = null;
  let replyingPage = null;
  let imageExport = null;
  let imageExportSequence = 0;
  const discardExport = () => {
    imageExport = null;
  };
  const discardProvisional = () => {
    if (!last?.provisional) return;
    const { page, provisional } = last;
    last = null;
    displayed = false;
    handler.postMessage({ kind: 'visible-invalidated', page, provisional: provisional.token });
  };
  for (const event of ['add-to-claude:before-navigation', 'popstate', 'pagehide']) {
    addEventListener(event, discardExport);
    addEventListener(event, discardProvisional);
  }
  addEventListener('pagehide', () => {
    original = null;
    snapshot = null;
    last = null;
    displayed = false;
  });
  let displayed = false;
  addEventListener('pageshow', (event) => {
    if (event.persisted) displayed = false;
  });
  const selectPage = (page) => {
    if (original?.source.url !== page) original = null;
    if (snapshot?.source.pageUrl !== page) snapshot = null;
    if (last?.page !== page) last = null;
  };
  const read = (observed, options) => {
    let model;
    try {
      model = reconcileChatGPTCapture(original, observed, options);
    } catch {
      model = original;
    }
    return model;
  };
  const publish = (
    page,
    observed = snapshot,
    keepOriginalBranch = observed?.revision === supersededDomRevision,
    { force = false, manual = false } = {},
  ) => {
    if (
      !force &&
      displayed &&
      last?.page === page &&
      last.manual === manual &&
      last.original === original &&
      last.observed === observed &&
      last.keepOriginalBranch === keepOriginalBranch
    )
      return true;
    const model = manual
      ? reconcileChatGPTCapture(null, observed)
      : read(observed, { keepOriginalBranch });
    if (!model || model.source.url !== page) return false;
    if (!force && displayed && last?.page === page && last.model === model) return true;
    const result = prepareHandoff(model, { includeTurnList: true });
    const provisional =
      manual && observed.anchorIsCurrent
        ? { token: crypto.randomUUID(), current: observed.anchorIsCurrent }
        : null;
    const { markdown, ...summary } = result;
    const key = JSON.stringify(summary);
    if (
      !force &&
      displayed &&
      last?.page === page &&
      last.markdown === markdown &&
      last.key === key
    ) {
      // A scheduled DOM read can agree exactly with a snapshot the user just selected.
      // Keep the shown revision so an Add of that snapshot can finish.
      last = { ...last, original, observed, keepOriginalBranch };
      return true;
    }
    last = {
      page,
      model,
      original,
      observed,
      manual,
      provisional,
      keepOriginalBranch,
      turnHashes: new Map(result.turnList.map((turn) => [turn.id, turn.sha256])),
      markdown,
      key,
    };
    displayed = true;
    handler.postMessage({
      kind: 'ready',
      page,
      ...(manual ? { capture: 'visible' } : {}),
      ...(provisional ? { provisional: provisional.token } : {}),
      ...result,
    });
    return true;
  };
  const visible = watchChatGPTDom(
    (next, retry) => {
      if (next.source.pageUrl !== currentPage()) return;
      selectPage(next.source.pageUrl);
      const superseded = next.revision === supersededDomRevision;
      if (superseded && !retry) return;
      if (!superseded) {
        supersededDomRevision = null;
        snapshot = next;
      }
      try {
        return publish(next.source.pageUrl, snapshot, superseded, { force: retry });
      } catch {
        // A snapshot that exceeds the projection limit leaves the last readable result in place.
      }
    },
    () => replyingPage === currentPage(),
    {
      onDomChanged() {
        if (last?.provisional && !last.provisional.current()) discardProvisional();
      },
    },
  );
  globalThis.addToClaudeSetPanelVisible = (on) => {
    if (on) visible.resume();
    else visible.pause();
  };
  globalThis.addToClaudeDraftState = () => {
    const chat = document.querySelector('main, [role="main"]');
    if (!chat) return 'unknown';
    if (hasLiveReply(chat)) return 'busy';
    const editor = chat.querySelector('#prompt-textarea');
    const form = editor?.closest('form');
    if (!form || (editor.tagName !== 'TEXTAREA' && !editor.isContentEditable)) return 'unknown';
    const text = editor.tagName === 'TEXTAREA' ? editor.value : editor.textContent;
    if (text?.trim() || editor.querySelector('img, [contenteditable="false"]')) return 'draft';
    if (
      form.querySelector(
        '[data-testid="send-button"]:not(:disabled), [data-testid*="attachment"], [data-testid*="upload-progress"], [role="progressbar"]',
      ) ||
      [...form.querySelectorAll('input[type="file"]')].some((input) => input.files?.length)
    )
      return 'draft';
    return 'empty';
  };
  globalThis.addToClaudeRetryCapture = (page) => page === currentPage() && visible.retry() === true;
  globalThis.addToClaudeCaptureVisible = (page) => {
    if (page !== currentPage()) return false;
    selectPage(page);
    try {
      const observed = visible.read(true);
      return (
        observed?.turns.length > 0 && publish(page, observed, false, { force: true, manual: true })
      );
    } catch {
      return false;
    }
  };
  const currentProvisional = (page, token) => {
    if (
      page !== currentPage() ||
      last?.page !== page ||
      !last.provisional ||
      last.provisional.token !== token
    )
      return false;
    if (last.provisional.current(true)) return true;
    discardProvisional();
    return false;
  };
  globalThis.addToClaudeCheckProvisional = currentProvisional;
  // The explicit export freezes its own Markdown and turn mapping in a single page read.
  globalThis.addToClaudeStartVisibleExport = (page) => {
    if (page !== currentPage()) return null;
    selectPage(page);
    const snapshot = visible.read();
    if (!snapshot?.turns.length) return null;
    const model = read(snapshot);
    if (!model || model.source.url !== page) return null;
    const result = prepareHandoff(model, { includeTurnList: true });
    const token = ++imageExportSequence;
    imageExport = { page, token, turns: model.turns };
    return { ...result, token, regions: visible.media(page, model.turns) };
  };
  globalThis.addToClaudeFinishVisibleExport = (page, token) => {
    const capture = imageExport;
    imageExport = null;
    return capture?.page === page && capture.token === token && page === currentPage()
      ? visible.media(page, capture.turns)
      : null;
  };
  const adopt = (event) => {
    if (
      event.source !== window ||
      event.origin !== location.origin ||
      event.data?.type !== 'add-to-claude/port' ||
      !event.ports?.[0]
    )
      return;
    removeEventListener('message', adopt);
    const port = event.ports[0];
    // The app asks, from this isolated world only, for links to the files it is about to download.
    globalThis.addToClaudeResolve = (pageUrl, files) => {
      if (pageUrl !== currentPage() || !Array.isArray(files)) return;
      port.postMessage({
        kind: 'resolve',
        pageUrl,
        files: files.slice(0, LIMITS.maxAttachments).map((file) => ({
          id: String(file?.id ?? ''),
          messageId: String(file?.messageId ?? ''),
        })),
      });
    };
    // The last conversation compiled, kept in this world only, so the app can ask for some of its
    // turns. The app names each turn with the hash it was shown; if the page has since changed any of
    // them, or shows another conversation, nothing is projected.
    globalThis.addToClaudeProject = (page, turns, note, provisional) => {
      if (
        typeof page !== 'string' ||
        !Array.isArray(turns) ||
        !turns.length ||
        turns.length > 5000 ||
        turns.some(
          (turn) =>
            typeof turn?.id !== 'string' ||
            turn.id.length > 512 ||
            typeof turn.sha256 !== 'string' ||
            !/^[a-f0-9]{64}$/u.test(turn.sha256),
        ) ||
        typeof note !== 'string' ||
        note.length > 64
      )
        return { error: 'Invalid choice of turns.' };
      if (
        !last ||
        last.page !== page ||
        page !== currentPage() ||
        ((last.provisional || provisional) && !currentProvisional(page, provisional)) ||
        turns.some((turn) => last.turnHashes.get(turn.id) !== turn.sha256)
      )
        return { error: 'The conversation changed.' };
      try {
        return prepareHandoff(last.model, { turnIds: turns.map((turn) => turn.id), note });
      } catch (error) {
        return { error: error.message || 'These turns could not be prepared.' };
      }
    };
    port.onmessage = ({ data: packet }) => {
      if (packet?.kind === 'file')
        return handler.postMessage({
          kind: 'file',
          page: String(packet.pageUrl),
          id: String(packet.id),
          messageId: String(packet.messageId ?? ''),
          url: String(packet.url),
          name: String(packet.name),
        });
      if (packet?.kind === 'file-missing')
        return handler.postMessage({
          kind: 'file-missing',
          page: String(packet.pageUrl),
          id: String(packet.id),
          messageId: String(packet.messageId ?? ''),
          status: String(packet.status),
        });
      if (!['response', 'changed', 'replying', 'unavailable'].includes(packet?.kind)) return;
      const page = currentPage();
      if (String(packet.pageUrl).split(/[?#]/u)[0] !== page) return;
      selectPage(page);
      if (packet.kind === 'changed' || packet.kind === 'replying') {
        if (packet.kind === 'replying') discardProvisional();
        displayed = false;
        replyingPage = packet.kind === 'replying' ? page : null;
        if (replyingPage) {
          snapshot = null;
          visible.startReply();
        }
        visible.schedule();
        return handler.postMessage({ kind: packet.kind, page });
      }
      if (packet.kind === 'unavailable') {
        replyingPage = null;
        visible.schedule();
        if (useVisibleFallback(page)) return;
        return handler.postMessage({ kind: 'unavailable', page, refetch: packet.refetch === true });
      }
      replyingPage = null;
      visible.schedule();
      try {
        const { model, conversation } = readBrowserResponse(packet.body, packet);
        original = model;
        // A recently stopped DOM can still show a different ending. Keep supplements from
        // matching messages, but let only a later change to the rendered turns choose a branch.
        const interim = snapshot?.networkPending ? snapshot : null;
        if (interim) {
          const settled = { ...interim, networkPending: false };
          if (publish(page, settled, true)) {
            supersededDomRevision = interim.revision;
            snapshot = settled;
          }
        } else {
          publish(page);
        }
        // Separately, so a structure it cannot describe never costs the result.
        try {
          handler.postMessage({
            kind: 'shape',
            page,
            lines: describeConversationShape(conversation),
          });
        } catch {
          /* Diagnostics only. */
        }
      } catch (error) {
        original = null;
        if (useVisibleFallback(page)) return;
        last = null;
        handler.postMessage({
          kind: 'invalid',
          page,
          message: error.message || 'This conversation could not be read.',
        });
      }
    };
  };
  const useVisibleFallback = (page) => {
    try {
      if (snapshot?.turns.length && publish(page)) return true;
    } catch {
      // Keep a successful manual capture if this automatic capture exceeds the limit.
    }
    return last?.page === page && last.manual;
  };
  addEventListener('message', adopt);
}
