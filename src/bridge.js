import { compile, compileModel, handoff } from './compile.js';
import { reconcileChatGPTCapture } from './chatgpt-capture.js';
import { watchChatGPTDom } from './chatgpt-dom.js';
import { describeShape } from './shape.js';

// Runs in the app's own WebKit content world. The page shares the DOM but cannot see this code or
// the native handler. The observer hands over one private port at document start, before any page
// script runs; only packets on that port are compiled, and only the result is passed on.
const handler = globalThis.webkit?.messageHandlers?.handoff;
if (handler && window === top) {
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
  addEventListener('add-to-claude:before-navigation', discardExport);
  addEventListener('popstate', discardExport);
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
    force = false,
  ) => {
    if (
      !force &&
      displayed &&
      last?.page === page &&
      last.original === original &&
      last.observed === observed &&
      last.keepOriginalBranch === keepOriginalBranch
    )
      return true;
    const model = read(observed, { keepOriginalBranch });
    if (!model || model.source.url !== page) return false;
    if (!force && displayed && last?.page === page && last.model === model) return true;
    const result = compile(null, model);
    const { markdown, ...summary } = result;
    const key = JSON.stringify(summary);
    if (
      !force &&
      displayed &&
      last?.page === page &&
      last.markdown === markdown &&
      last.key === key
    ) {
      last = { ...last, original, observed, keepOriginalBranch };
      return true;
    }
    last = {
      page,
      model,
      original,
      observed,
      keepOriginalBranch,
      turnList: result.turnList,
      markdown,
      key,
    };
    displayed = true;
    handler.postMessage({ kind: 'ready', page, ...result });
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
        return publish(next.source.pageUrl, snapshot, superseded, retry);
      } catch {
        // A snapshot that exceeds the projection limit leaves the last readable result in place.
      }
    },
    () => replyingPage === currentPage(),
  );
  globalThis.addToClaudeReadVisible = visible.schedule;
  globalThis.addToClaudeRetryCapture = (page) => page === currentPage() && visible.retry() === true;
  // The explicit export freezes its own Markdown and turn mapping in a single page read.
  globalThis.addToClaudeStartVisibleExport = (page) => {
    if (page !== currentPage()) return null;
    selectPage(page);
    const snapshot = visible.read();
    if (!snapshot?.turns.length) return null;
    const model = read(snapshot);
    if (!model || model.source.url !== page) return null;
    const result = compile(null, model);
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
        files: files.slice(0, 200).map((file) => ({
          id: String(file?.id ?? ''),
          messageId: String(file?.messageId ?? ''),
        })),
      });
    };
    // The last conversation compiled, kept in this world only, so the app can ask for some of its
    // turns. The app names each turn with the hash it was shown; if the page has since changed any of
    // them, or shows another conversation, nothing is projected.
    globalThis.addToClaudeProject = (page, turns, note) => {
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
      const current = new Map(last?.turnList.map((turn) => [turn.id, turn.sha256]) ?? []);
      if (
        !last ||
        last.page !== page ||
        page !== currentPage() ||
        turns.some((turn) => current.get(turn.id) !== turn.sha256)
      )
        return { error: 'The conversation changed.' };
      try {
        return handoff(last.model, { turnIds: turns.map((turn) => turn.id), note });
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
        if (snapshot?.turns.length && publish(page)) return;
        return handler.postMessage({ kind: 'unavailable', page, refetch: packet.refetch === true });
      }
      replyingPage = null;
      visible.schedule();
      try {
        original = compileModel(packet);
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
          handler.postMessage({ kind: 'shape', page, lines: describeShape(packet.body) });
        } catch {
          /* Diagnostics only. */
        }
      } catch (error) {
        original = null;
        if (snapshot?.turns.length && publish(page)) return;
        last = null;
        handler.postMessage({
          kind: 'invalid',
          page,
          message: error.message || 'This conversation could not be read.',
        });
      }
    };
  };
  addEventListener('message', adopt);
}
