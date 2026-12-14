import { createChatGPTSocketTurn } from './chatgpt-socket.js';
import { isInternalMessage } from './message-visibility.js';
import { createEventStreamDecoder } from './event-stream.js';
import { createChatGPTStream } from './chatgpt-stream.js';
import { mergeConversationStream } from './stream-conversation.js';
import { toMappingConversation } from './paged-conversation.js';
import { LIMITS } from './model.js';
import { createUtf8ByteLength } from './utf8.js';

/** Observe only data the current ChatGPT page loads itself. Never refresh. The one request it makes
 * on its own is a file's short-lived download link, when the app asks while the user adds the chat.
 * Packets go to the app's isolated-world bridge over a private MessagePort handed over at document
 * start, so other windows and late ports are ignored. This code runs in the page world, though: a
 * hostile page could patch the built-ins it uses and shape what it reports. The app therefore treats
 * every packet as page-controlled, as it treats the page itself. */
function installPageObserver({ maxBytes = 16 * 1024 * 1024, maxFiles, maxNodes } = {}) {
  const documentURL = new URL(location.href);
  if (
    documentURL.protocol !== 'https:' ||
    !['chatgpt.com', 'chat.openai.com'].includes(documentURL.hostname)
  )
    return;
  const key = Symbol.for('add-to-claude.passive-observer');
  if (window[key]) return;
  Object.defineProperty(window, key, { value: true });
  let generation = 0,
    getSequence = 0,
    cached = null,
    job = null,
    snapshot = null,
    // The result the app was last sent for this page, while nothing has been posted since.
    shown = null;
  let lastLocation = location.href;
  const readers = new Set();
  const retain = (
    cache,
    id,
    value,
    maxCount = 4,
    maxTotal = Math.min(2 * maxBytes, 8 * 1024 * 1024),
  ) => {
    cache.delete(id);
    cache.set(id, value);
    let total = 0;
    for (const entry of cache.values()) total += entry.bytes;
    for (const [oldest, entry] of cache) {
      if (cache.size <= maxCount && total <= maxTotal) break;
      cache.delete(oldest);
      total -= entry.bytes;
    }
  };
  const bytesOf = (value) => utf8ByteLength(JSON.stringify(value));
  // An earlier cursor page has no id. Its selected route supplies the id, and the tail owns the evidence URL.
  const pageStores = new Map();
  const mergePage = (value, id, url, earlierCursor) => {
    const previous = pageStores.get(id);
    const incomingId = value.conversation_id ?? value.id;
    if (
      (value.id !== undefined && value.id !== id) ||
      (value.conversation_id !== undefined && value.conversation_id !== id) ||
      (!previous && (incomingId === undefined || earlierCursor !== null))
    )
      return { value, url };
    const { messages, ...metadata } = value;
    const tailPage =
      earlierCursor === null &&
      incomingId !== undefined &&
      (!previous || value.page_info?.has_next_page !== true);
    const replace = tailPage && value.page_info?.has_previous_page === false;
    const tail = tailPage ? metadata : previous.tail;
    const tailBytes = tailPage ? bytesOf(tail) : previous.tailBytes;
    const prior = replace ? null : previous;
    const items = new Map(prior?.items);
    let bytes = tailBytes + (prior ? prior.bytes - prior.tailBytes : 0);
    if (messages.length >= maxNodes) throw new Error('paged node limit');
    for (const message of messages) {
      if (!message || typeof message.id !== 'string') continue;
      const size = bytesOf(message) + 1;
      bytes += size - (items.get(message.id)?.size ?? 0);
      if (bytes > maxBytes || (!items.has(message.id) && items.size + 1 >= maxNodes))
        throw new Error('paged history limit');
      items.set(message.id, { message, size });
    }
    const complete = prior?.complete || value.page_info?.has_previous_page === false;
    const responseUrl = tailPage ? url : previous.url;
    const gaps = new Set(prior?.gaps);
    if (earlierCursor !== null) gaps.delete(earlierCursor);
    const overflow = prior?.overflow ?? false;
    return {
      value: {
        ...tail,
        messages: [...items.values()]
          .map(({ message }) => message)
          .sort((a, b) => (a.create_time ?? 0) - (b.create_time ?? 0)),
        page_info: { ...tail.page_info, has_previous_page: !complete || gaps.size > 0 || overflow },
      },
      url: responseUrl,
      entry: { items, bytes, tail, tailBytes, url: responseUrl, complete, gaps, overflow },
    };
  };
  const surface = () => {
    const url = new URL(location.href);
    if (
      url.protocol !== 'https:' ||
      !['chatgpt.com', 'chat.openai.com'].includes(url.hostname) ||
      url.port ||
      url.username ||
      url.password
    )
      return null;
    const id = /^\/(?:g\/[A-Za-z0-9_-]+\/)?c\/([A-Za-z0-9_-]+)\/?$/u.exec(url.pathname)?.[1];
    if (!id && !/^\/(?:g\/[A-Za-z0-9_-]+\/?)?$/u.test(url.pathname)) return null;
    return {
      id: id ?? null,
      origin: url.origin,
      pageUrl: url.origin + url.pathname,
      responseUrl: id ? `${url.origin}/backend-api/conversation/${id}` : null,
    };
  };
  const channel = new MessageChannel();
  const port = channel.port1;
  port.onmessage = ({ data }) => {
    if (data?.kind === 'resolve') void resolveFiles(data.pageUrl, data.files);
  };
  window.postMessage({ type: 'add-to-claude/port' }, location.origin, [channel.port2]);
  const post = (value) => {
    if (value.kind === 'changed' || value.kind === 'unavailable' || value.kind === 'replying')
      shown = null;
    try {
      port.postMessage(value);
    } catch {}
  };
  // The page's own API headers (its session token and client ids), kept in this closure only so a
  // file link can be requested the way the page requests it. They are never posted to the app.
  let apiHeaders = null;
  const keepApiHeaders = (input, init) => {
    try {
      keepHeaders(input, init);
    } catch {
      /* Headers the page sends in an unusual form are not needed. */
    }
  };
  const keepHeaders = (input, init) => {
    const headers = new Headers(
      init?.headers ?? (input instanceof Request ? input.headers : undefined),
    );
    if (!headers.has('authorization')) return;
    const kept = new Headers();
    for (const [name, value] of headers)
      if (name === 'authorization' || name.startsWith('oai-') || name === 'chatgpt-account-id')
        kept.set(name, value);
    apiHeaders = kept;
  };
  // Generated files are linked as sandbox paths; uploads and newer files by a file id.
  const linkRequest = (file, conversationId) => {
    // Uploads and images may carry their file id behind an asset scheme.
    const fileId = /^(?:file-service:\/\/|sediment:\/\/)?(file[-_][A-Za-z0-9_-]{1,200})$/u.exec(
      file.id,
    )?.[1];
    if (fileId) return `/backend-api/files/download/${fileId}`;
    const path = /^sandbox:(\/[^?#]{1,1000})$/u.exec(file.id)?.[1];
    if (path && conversationId && typeof file.messageId === 'string')
      return `/backend-api/conversation/${encodeURIComponent(conversationId)}/interpreter/download?${new URLSearchParams({ message_id: file.messageId, sandbox_path: path })}`;
    return null;
  };
  // Up to four links at a time, so a conversation with many files answers well within the wait.
  const resolveFiles = async (pageUrl, files) => {
    const selected = surface();
    if (!selected?.id || selected.pageUrl !== pageUrl) return;
    const count = Array.isArray(files) ? Math.min(files.length, maxFiles) : 0;
    let index = 0;
    const worker = async () => {
      while (index < count && surface()?.pageUrl === pageUrl)
        await resolveOne(files[index++], selected.id, pageUrl);
    };
    await Promise.all([worker(), worker(), worker(), worker()]);
  };
  const resolveOne = async (file, conversationId, pageUrl) => {
    let path = null;
    try {
      path = typeof file?.id === 'string' ? linkRequest(file, conversationId) : null;
    } catch {
      /* An id the page would not accept is reported as unsupported. */
    }
    let status = 'unsupported';
    if (path && apiHeaders)
      try {
        const response = await Reflect.apply(originalFetch, window, [
          path,
          { headers: apiHeaders, credentials: 'include' },
        ]);
        status = String(response.status);
        const value = response.ok ? await response.json() : null;
        const url = value?.download_url ? new URL(value.download_url, location.origin) : null;
        if (url?.protocol === 'https:') {
          post({
            kind: 'file',
            pageUrl,
            id: file.id,
            messageId: file.messageId,
            url: url.href,
            name: typeof value.file_name === 'string' ? value.file_name : '',
          });
          return;
        }
      } catch {
        status = 'failed';
      }
    else if (path) status = 'no-session';
    post({
      kind: 'file-missing',
      pageUrl,
      id: String(file?.id),
      messageId: String(file?.messageId ?? ''),
      status,
    });
  };
  // Quiet leaves the app showing its result; the caller then posts a result or `changed`.
  const invalidate = (keepBase = false, quiet = false) => {
    generation++;
    for (const reader of readers) void reader.cancel().catch(() => {});
    readers.clear();
    if (job?.socketTimer) clearTimeout(job.socketTimer);
    job = null;
    snapshot = null;
    if (!keepBase) cached = null;
    if (!quiet) post({ kind: 'changed', pageUrl: location.href });
  };
  const recent = new Map();
  const remember = (value, bytes) => {
    if (!value.hasBase && recent.get(value.id)?.value.hasBase) return;
    retain(recent, value.id, { value, bytes });
  };
  const restoreCached = (seen) => {
    cached = null;
    if (!seen?.value.hasBase) return;
    try {
      const parsed = JSON.parse(seen.value.body);
      cached =
        seen.value.method === 'POST'
          ? parsed
          : { conversation: parsed, coverage: 'observed-response', requestMessageIds: [] };
    } catch {
      cached = null;
    }
  };
  const publish = (value) => {
    const selected = surface();
    if (!selected?.id || value.id !== selected.id) return false;
    const bytes = value.bytes ?? utf8ByteLength(value.body);
    if (bytes > maxBytes) throw new Error('size');
    snapshot = value;
    remember(value, bytes);
    // The app already shows exactly this: a refetch of an unchanged conversation is a no-op.
    if (shown?.pageUrl === selected.pageUrl && shown.body === value.body) return true;
    post({
      kind: 'response',
      pageUrl: selected.pageUrl,
      responseUrl: value.responseUrl,
      capturedAt: value.capturedAt,
      method: value.method,
      body: value.body,
    });
    shown = { pageUrl: selected.pageUrl, body: value.body };
    return true;
  };
  // `refetch`: the page could not load a conversation again (after waking, say); what was read of it
  // before still stands. Otherwise a reply or replay failed, and what was shown may not.
  const unavailable = (version, refetch = false) => {
    if (version === generation) post({ kind: 'unavailable', pageUrl: location.href, refetch });
  };
  const read = async (response, version, consume, owned = false) => {
    const reader = (owned ? response : response.clone()).body?.getReader();
    if (!reader) throw new Error('body unavailable');
    readers.add(reader);
    let count = 0,
      reachedEnd = false;
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (version !== generation) return false;
        if (done) {
          reachedEnd = true;
          return true;
        }
        count += value.byteLength;
        if (count > maxBytes) throw new Error('size');
        consume(value);
      }
    } finally {
      // Cancelling a tee branch can wait for the website; never await it here.
      if (!reachedEnd) void reader.cancel().catch(() => {});
      readers.delete(reader);
      reader.releaseLock();
    }
  };
  const requestText = (input, init) => {
    if (typeof init?.body === 'string') return () => Promise.resolve(init.body);
    if (typeof Request !== 'undefined' && input instanceof Request && init?.body === undefined) {
      // Clone before fetch consumes the Request, but read only after the new job owns its generation.
      const copy = input.clone();
      return async (version) => {
        const decoder = new TextDecoder('utf-8', { fatal: true }),
          parts = [];
        if (
          !(await read(
            copy,
            version,
            (bytes) => parts.push(decoder.decode(bytes, { stream: true })),
            true,
          ))
        )
          throw new Error('request changed');
        parts.push(decoder.decode());
        return parts.join('');
      };
    }
    return () => Promise.reject(new Error('unsupported request body'));
  };
  const selectedRequest = (text, selected) => {
    if (utf8ByteLength(text) > maxBytes) throw new Error('request size');
    const value = JSON.parse(text);
    if (
      !value ||
      typeof value !== 'object' ||
      !Array.isArray(value.messages ?? []) ||
      (value.messages?.length ?? 0) > 100 ||
      typeof value.parent_message_id !== 'string' ||
      (value.conversation_id != null ? value.conversation_id !== selected.id : selected.id !== null)
    )
      throw new Error('unselected request');
    return {
      action: value.action ?? 'next',
      conversation_id: value.conversation_id ?? null,
      parent_message_id: value.parent_message_id,
      messages: (value.messages ?? []).map((message) => {
        const output = {
          id: message.id,
          author: { role: message.author?.role },
          content: message.content,
        };
        for (const key of ['status', 'end_turn', 'recipient', 'channel', 'weight'])
          if (message[key] !== undefined) output[key] = message[key];
        if (message.metadata && typeof message.metadata === 'object') {
          output.metadata = {};
          for (const key of [
            'attachments',
            'citations',
            'content_references',
            'is_visually_hidden_from_conversation',
          ])
            if (message.metadata[key] !== undefined) output.metadata[key] = message.metadata[key];
        }
        return output;
      }),
    };
  };
  const prepareStream = (active, reply) => {
    if (!reply.conversationId || (active.boundId && active.boundId !== reply.conversationId))
      throw new Error('changed source');
    const next = mergeConversationStream(active.base, active.request, reply);
    if (reply.socketTopic)
      next.socket = {
        origin: 'wss://ws.chatgpt.com',
        topic: reply.socketTopic,
        coverage: 'unverified-replay',
        terminalObserved: reply.socketTerminalObserved,
      };
    const body = JSON.stringify(next);
    const bytes = utf8ByteLength(body);
    if (bytes > maxBytes) throw new Error('size');
    const ready = {
      id: reply.conversationId,
      body,
      bytes,
      method: 'POST',
      hasBase: true,
      responseUrl: active.responseURL,
      capturedAt: new Date().toISOString(),
    };
    cached = next;
    return ready;
  };
  const failSocket = (active, recover = false) => {
    if (job !== active || active.version !== generation) return;
    const current = recover ? active.socketReader?.result() : null;
    const prefix = current?.messages.length ? current : recover ? active.detachedReply : null;
    active.socketFailed = true;
    active.socketReader = null;
    if (active.socketTimer) clearTimeout(active.socketTimer);
    if (active.socketReady) {
      active.ready = null;
      active.socketReply = null;
      snapshot = null;
      cached = active.base;
      // The replay already published for this conversation failed; returning must not publish it again.
      if (active.boundId) recent.delete(active.boundId);
      unavailable(active.version);
    } else if (active.finished && active.ready) {
      try {
        if (prefix?.messages.length) active.ready = prepareStream(active, prefix);
        if (publish(active.ready)) job = null;
      } catch {
        job = null;
        unavailable(active.version);
      }
    }
  };
  // The socket part of a reply can run for many minutes. It fails after two minutes with nothing for its
  // turn, or at the byte limit; never at a fixed time from the start.
  const armSocket = (active) => {
    if (active.socketTimer) clearTimeout(active.socketTimer);
    active.socketTimer = setTimeout(() => failSocket(active, true), 120000);
  };
  const retireSocket = (active) => {
    active.socketRetired = true;
    active.socketReader = null;
    active.socket = null;
    if (active.socketTimer) clearTimeout(active.socketTimer);
    if (active.finished && active.ready && surface()?.id === active.replyId) job = null;
  };
  const publishSocket = (active) => {
    if (
      job !== active ||
      active.version !== generation ||
      !active.finished ||
      !active.socketReply ||
      active.socketFailed
    )
      return;
    active.ready = prepareStream(active, active.socketReply);
    active.socketReady = true;
    const published = publish(active.ready);
    if (published && active.socketRetired) job = null;
    if (active.socketTimer) clearTimeout(active.socketTimer);
  };
  const bindSocket = (active) => {
    if (!active.handoff || active.socketFailed || active.socketReader || active.socketRetired)
      return;
    const subscription = active.subscriptions.get(active.handoff.topic);
    if (!subscription) return;
    if (subscription.bad) {
      failSocket(active);
      return;
    }
    active.socket = subscription.socket;
    active.socketReader = createChatGPTSocketTurn({
      ...active.handoff,
      maxBytes,
      replayFirst: active.readSockets.has(subscription.socket),
    });
    active.readSockets.add(subscription.socket);
    armSocket(active);
  };
  // The page closed or left the reply's subscription before its answer ended. The inactivity timer
  // keeps running: a renewed subscription within it replays the turn, otherwise the reply is partial.
  const detachSocket = (active) => {
    if (active.socketReader) {
      const reply = active.socketReader.result();
      if (reply.messages.length) active.detachedReply = reply;
    }
    active.socket = null;
    active.socketReader = null;
  };
  const markEarlySocketFrames = (active, socket, data) => {
    const candidates = [...active.subscriptions.entries()].filter(
      ([, item]) => item.socket === socket,
    );
    if (!candidates.length) return;
    try {
      if (
        typeof data !== 'string' ||
        data.length > 8 * 1024 * 1024 ||
        utf8ByteLength(data) > 8 * 1024 * 1024
      )
        throw new Error('unsupported early frame');
      const raw = JSON.parse(data),
        frames = Array.isArray(raw) ? raw : [raw];
      if (frames.length > 1000) throw new Error('too many frames');
      for (const frame of frames) {
        const topic = frame?.type === 'reply' ? frame.reply?.topic_id : frame?.topic_id;
        const subscription = active.subscriptions.get(topic);
        if (subscription?.socket === socket) subscription.bad = true;
      }
    } catch {
      for (const [, subscription] of candidates) subscription.bad = true;
    }
    // Only the missed-frame flag survives; never queue another topic's transcript or raw frame.
  };
  // Observe only website-owned sockets on the known ChatGPT endpoint. No query/protocol/auth values retained.
  if (typeof window.WebSocket === 'function') {
    const NativeSocket = window.WebSocket;
    window.WebSocket = new Proxy(NativeSocket, {
      construct(target, args, newTarget) {
        const socket = Reflect.construct(target, args, newTarget);
        try {
          const url = new URL(socket.url);
          if (
            url.origin !== 'wss://ws.chatgpt.com' ||
            !/^\/p4\/ws\/user\/[^/]+$/u.test(url.pathname)
          )
            return socket;
          const send = socket.send;
          socket.send = function (...outgoing) {
            const result = Reflect.apply(send, this, outgoing);
            try {
              const active = job;
              if (
                this !== socket ||
                !active ||
                active.socketRetired ||
                typeof outgoing[0] !== 'string' ||
                utf8ByteLength(outgoing[0]) > 65536
              )
                return result;
              const commands = JSON.parse(outgoing[0]);
              if (!Array.isArray(commands) || commands.length > 64) return result;
              for (const entry of commands) {
                const command = entry?.command,
                  topic = command?.topic_id;
                if (
                  typeof topic !== 'string' ||
                  !/^conversation-turn-[A-Za-z0-9_-]{1,200}$/u.test(topic) ||
                  !['subscribe', 'unsubscribe'].includes(command.type) ||
                  (active.handoff && topic !== active.handoff.topic)
                )
                  continue;
                if (!active.subscriptions.has(topic) && active.subscriptions.size >= 4) {
                  failSocket(active);
                  break;
                }
                if (
                  command.type === 'unsubscribe' &&
                  active.handoff?.topic === topic &&
                  active.socketReply
                ) {
                  retireSocket(active);
                  continue;
                }
                // Reopened, the page reconnects or subscribes the reply's topic again while its answer
                // still arrives. A subscription from offset 0 replays the whole turn: a new reader
                // rebuilds it from that replay, so no text is appended twice. Any other offset is a
                // catch-up this reader cannot place, and the reply ends partial.
                if (
                  active.handoff?.topic === topic &&
                  active.subscriptions.has(topic) &&
                  !active.socketReply &&
                  !active.socketFailed
                ) {
                  if (command.type === 'unsubscribe') {
                    if (active.socket === socket) detachSocket(active);
                    continue;
                  }
                  if (command.offset !== '0' || ++active.renewals > 8) {
                    failSocket(active);
                    break;
                  }
                  detachSocket(active);
                  active.subscriptions.set(topic, { socket, bad: false });
                  bindSocket(active);
                  continue;
                }
                const previous = active.subscriptions.get(topic);
                active.subscriptions.set(topic, {
                  socket,
                  bad: Boolean(previous) || command.type !== 'subscribe' || command.offset !== '0',
                });
                if (previous && active.handoff?.topic === topic) failSocket(active);
                else bindSocket(active);
              }
            } catch {
              if (job?.socket === socket) failSocket(job);
            }
            return result;
          };
          socket.addEventListener('message', (event) => {
            const active = job;
            if (!active || active.socketRetired || active.version !== generation) return;
            if (active.socket !== socket || !active.socketReader) {
              markEarlySocketFrames(active, socket, event.data);
              return;
            }
            try {
              if (typeof event.data !== 'string') throw new Error('unsupported socket data');
              const selected = active.socketReader.accept(event.data);
              if (selected && active.socketReader.ended) {
                active.socketReply = active.socketReader.result();
                publishSocket(active);
              } else if (selected) armSocket(active);
            } catch {
              failSocket(active);
            }
          });
          for (const event of ['close', 'error'])
            socket.addEventListener(event, () => {
              if (job?.socket !== socket) return;
              if (job.socketReply) retireSocket(job);
              else detachSocket(job);
            });
        } catch {
          /* The original socket remains usable even if observation cannot attach. */
        }
        return socket;
      },
    });
  }
  const captureStream = async (responsePromise, bodyPromise, selected, requested, active) => {
    let stream,
      malformed = false;
    const recoverPrefix = () => {
      if (
        job !== active ||
        !stream?.messageCount ||
        !stream.conversationId ||
        surface()?.id !== stream.conversationId
      )
        return false;
      try {
        return publish(prepareStream(active, { ...stream.result(), complete: false }));
      } catch {
        return false;
      }
    };
    try {
      const request = selectedRequest(await bodyPromise, selected);
      if (active.version !== generation) return;
      active.isNew = request.conversation_id === null;
      active.request = request;
      active.responseURL = requested.href;
      const response = await responsePromise;
      if (!response || active.version !== generation) {
        void response?.body?.cancel().catch(() => {});
        return;
      }
      if (
        response.status !== 200 ||
        response.url !== requested.href ||
        !/^text\/event-stream(?:;|$)/iu.test(response.headers.get('content-type') ?? '')
      ) {
        void response.body?.cancel().catch(() => {});
        throw new Error('not a stream');
      }
      stream = createChatGPTStream({ expectedConversationId: request.conversation_id });
      const decoder = createEventStreamDecoder({
        onEvent: (event) => {
          stream.accept(event);
          active.replyId = stream.conversationId;
          if (
            active.isNew &&
            active.replyId &&
            surface()?.id === active.replyId &&
            !active.assigned
          ) {
            active.assigned = true;
            window.dispatchEvent?.(new Event('add-to-claude:assigned-conversation'));
          }
          if (stream.handoff && !active.handoff && stream.messageCount === 0) {
            active.handoff = stream.handoff;
            // The page may never subscribe; the reply then fails as any silent socket does.
            armSocket(active);
            bindSocket(active);
          }
          if (active.boundId && active.replyId && active.boundId !== active.replyId)
            throw new Error('changed source');
        },
      });
      if (
        !(await read(
          response,
          active.version,
          (bytes) => {
            try {
              decoder.push(bytes);
            } catch (error) {
              malformed = true;
              throw error;
            }
          },
          true,
        ))
      )
        return;
      try {
        decoder.finish();
      } catch (error) {
        malformed = true;
        throw error;
      }
      const reply = stream.result();
      if (!reply.conversationId || (active.boundId && active.boundId !== reply.conversationId))
        throw new Error('changed source');
      if (active.version !== generation) return;
      const current = surface();
      if (current?.id && current.id !== reply.conversationId) return;
      active.finished = true;
      active.ready = prepareStream(active, reply);
      // The answer continues over the socket: the app keeps "reply in progress" until that part
      // completes (published by publishSocket) or fails (failSocket publishes this part as partial).
      if (active.handoff && !active.socketFailed) return publishSocket(active);
      if (publish(active.ready)) job = null;
    } catch {
      if (active.socketTimer) clearTimeout(active.socketTimer);
      active.finished = true;
      if (job === active) {
        const kept = !malformed && recoverPrefix();
        job = null;
        if (!kept) unavailable(active.version);
      }
    } finally {
      // The observer's branch must not retain an unread body if request validation fails.
      void responsePromise.then((response) => response.body?.cancel()).catch(() => {});
    }
  };
  const originalFetch = window.fetch;
  window.fetch = function (...args) {
    let requested, selected, method, readRequest, fileLink;
    try {
      requested = new URL(
        typeof args[0] === 'string' || args[0] instanceof URL ? args[0] : args[0].url,
        location.href,
      );
      selected = surface();
      method = String(args[1]?.method ?? args[0]?.method ?? 'GET').toUpperCase();
      // The page asks for a short-lived link before it shows or saves a file. Keep that link so the
      // app can download the same file through this session when the user adds the conversation.
      const fileId = /^\/backend-api\/files\/download\/([A-Za-z0-9_-]{1,200})$/u.exec(
        requested.pathname,
      )?.[1];
      if (fileId && requested.origin === location.origin && method === 'GET') fileLink = fileId;
      if (requested.origin === location.origin && requested.pathname.startsWith('/backend-api/'))
        keepApiHeaders(args[0], args[1]);
      if (
        selected &&
        method === 'POST' &&
        requested.origin === selected.origin &&
        ['/backend-api/conversation', '/backend-api/f/conversation'].includes(requested.pathname) &&
        !requested.search &&
        !requested.hash
      ) {
        readRequest = requestText(args[0], args[1]);
      }
    } catch {
      /* Observing must never prevent the website's request. */
    }
    const fileLinkPage = location.origin + location.pathname;
    const promise = Reflect.apply(originalFetch, this, args);
    if (fileLink)
      void promise
        .then((response) => (response.ok ? response.clone().json() : null))
        .then((value) => {
          if (!value?.download_url) return;
          const url = new URL(value.download_url, location.origin);
          if (url.protocol === 'https:')
            post({
              kind: 'file',
              pageUrl: fileLinkPage,
              id: fileLink,
              url: url.href,
              name: typeof value.file_name === 'string' ? value.file_name : '',
            });
        })
        .catch(() => {});
    if (!selected || !requested) return promise;
    if (readRequest) {
      const base = cached;
      invalidate(true, true);
      // One transition keeps the previous capture usable while its next reply is streaming.
      post({ kind: 'replying', pageUrl: location.href });
      const active = {
        version: generation,
        base,
        isNew: !selected.id,
        boundId: selected.id,
        subscriptions: new Map(),
        readSockets: new Set(),
        renewals: 0,
      };
      job = active;
      // Only clone when the response is a live 200 SSE stream for this active generation, so
      // non-stream or invalidated responses never leave an unconsumed tee buffer in WebKit.
      const observed = promise.then((response) => {
        if (
          active.version !== generation ||
          response.status !== 200 ||
          !/^text\/event-stream(?:;|$)/iu.test(response.headers.get('content-type') ?? '')
        )
          return null;
        return response.clone();
      });
      void observed.catch(() => {});
      void captureStream(observed, readRequest(active.version), selected, requested, active);
      return promise;
    }
    const conversationLoad = (url) =>
      url === selected.responseUrl ||
      ([
        selected.responseUrl.replace('/conversation/', '/conversations/'),
        selected.responseUrl.replace('/conversation/', '/conversations/') + '/messages',
      ].includes(url.split('?')[0]) &&
        !url.includes('#'));
    if (method !== 'GET' || !selected.id || !conversationLoad(requested.href)) return promise;
    // The website refetches when it is shown again, possibly while the answer still arrives over the
    // socket. That GET has the answer only partway; the socket part ends the job as it would have.
    if (
      job?.boundId === selected.id &&
      job.finished &&
      job.handoff &&
      !job.socketReady &&
      !job.socketFailed
    )
      return promise;
    // The website can hydrate a new conversation while its answer is streaming.
    // Keep that stream alive and use the GET as its base, never as a final answer.
    const earlierCursor = requested.pathname.endsWith('/messages')
      ? requested.searchParams.get('before')
      : null;
    const stored = pageStores.get(selected.id);
    if (earlierCursor !== null && stored) {
      // Record the gap even if a later request supersedes this one before its response settles.
      if (earlierCursor.length <= 1024 && (stored.gaps.size < 64 || stored.gaps.has(earlierCursor)))
        stored.gaps.add(earlierCursor);
      else stored.overflow = true;
    }
    const associatedJob = job && !job.finished && job.boundId === selected.id ? job : null;
    // A refetch of the result the app shows posts nothing until its body is known.
    const quiet = !associatedJob && shown?.pageUrl === selected.pageUrl;
    if (!associatedJob) invalidate(false, quiet);
    const sequence = ++getSequence;
    const version = generation;
    // A quiet refetch that publishes nothing still owes the app its change notice.
    const settle = () => {
      if (quiet && version === generation) post({ kind: 'changed', pageUrl: location.href });
    };
    void promise
      .then(async (response) => {
        if (
          version !== generation ||
          sequence !== getSequence ||
          !conversationLoad(response.url) ||
          response.status !== 200
        )
          return void (sequence === getSequence && settle());
        const decoder = new TextDecoder('utf-8', { fatal: true }),
          parts = [];
        try {
          if (
            !(await read(response, version, (bytes) =>
              parts.push(decoder.decode(bytes, { stream: true })),
            ))
          )
            return;
          parts.push(decoder.decode());
          let body = parts.join('');
          if (surface()?.id !== selected.id || sequence !== getSequence || associatedJob?.finished)
            return;
          let value;
          try {
            value = JSON.parse(body);
          } catch {
            /* The bridge reports invalid JSON. */
          }
          let responseUrl = response.url;
          let bodyBytes,
            hasBase = false;
          if (value && typeof value === 'object') {
            const page =
              !value.mapping && Array.isArray(value.messages)
                ? mergePage(value, selected.id, responseUrl, earlierCursor)
                : null;
            const conversation = page ? toMappingConversation(page.value) : value;
            if (page) {
              responseUrl = page.url;
              body = JSON.stringify(conversation);
              bodyBytes = utf8ByteLength(body);
              if (bodyBytes > maxBytes) throw new Error('paged projection limit');
              // The newest accumulator must survive up to the existing per-conversation limit,
              // even if that uses the entire budget for cached paging state.
              if (page.entry) retain(pageStores, selected.id, page.entry, 3, maxBytes);
            }
            if (
              (conversation.conversation_id ?? conversation.id) === selected.id &&
              conversation.mapping
            ) {
              hasBase = true;
              cached = { conversation, coverage: 'observed-response', requestMessageIds: [] };
              if (associatedJob && associatedJob === job) associatedJob.base = cached;
            }
          }
          if (!associatedJob)
            publish({
              id: selected.id,
              body,
              bytes: bodyBytes,
              method: 'GET',
              hasBase,
              responseUrl,
              capturedAt: new Date().toISOString(),
            });
        } catch {
          if (sequence === getSequence && !associatedJob?.finished) unavailable(version, true);
        }
      })
      .catch(() => {
        if (sequence === getSequence && !associatedJob?.finished) unavailable(version, true);
      });
    return promise;
  };
  const locationChanged = () => {
    const before = lastLocation;
    lastLocation = location.href;
    const selected = surface();
    // The website assigns a URL during a new chat; this is not a different selected source.
    if (
      job?.isNew &&
      selected?.id &&
      (!job.boundId || job.boundId === selected.id) &&
      (!job.replyId || job.replyId === selected.id)
    ) {
      if (!job.boundId) post({ kind: 'replying', pageUrl: selected.pageUrl });
      job.boundId = selected.id;
      if (job.replyId === selected.id && !job.assigned) {
        job.assigned = true;
        window.dispatchEvent?.(new Event('add-to-claude:assigned-conversation'));
      }
      // Publish only a final result: the whole POST answer, the socket's, or what a failed socket left.
      const final = !job.handoff || job.socketReady || job.socketFailed;
      if (
        job.ready &&
        final &&
        publish(job.ready) &&
        (!job.handoff || job.socketRetired || job.socketFailed)
      )
        job = null;
      return;
    }
    if (snapshot && before.split('#')[0] === location.href.split('#')[0] && publish(snapshot))
      return;
    invalidate();
    // Back to a conversation the website shows from memory: publish what it last loaded.
    const seen = selected?.id && recent.get(selected.id);
    if (seen) {
      restoreCached(seen);
      publish(seen.value);
    }
  };
  for (const name of ['pushState', 'replaceState']) {
    const original = history[name];
    history[name] = function (...args) {
      const before = location.href;
      // The isolated reader marks the outgoing DOM before the SPA can change its route.
      try {
        const next = args[2] == null ? null : new URL(args[2], before);
        if (next && next.pathname !== location.pathname)
          window.dispatchEvent?.(new Event('add-to-claude:before-navigation'));
      } catch {}
      const result = Reflect.apply(original, this, args);
      if (location.href !== before) locationChanged();
      return result;
    };
  }
  addEventListener('popstate', locationChanged);
  addEventListener('pagehide', () => invalidate());
  addEventListener('pageshow', (event) => {
    if (!event.persisted) return;
    const id = surface()?.id;
    const seen = id && recent.get(id);
    if (seen) {
      restoreCached(seen);
      publish(seen.value);
    }
  });
}

/** The extension and browser tests install this same self-contained observer bundle. */
export function createPageObserverScript(options = {}) {
  const config = { ...options, maxFiles: LIMITS.maxAttachments, maxNodes: LIMITS.maxNodes };
  return `(() => {\nconst utf8ByteLength = (${createUtf8ByteLength.toString()})();\nconst isInternalMessage = ${isInternalMessage.toString()};\nconst createEventStreamDecoder = ${createEventStreamDecoder.toString()};\nconst createChatGPTStream = ${createChatGPTStream.toString()};\nconst createChatGPTSocketTurn = ${createChatGPTSocketTurn.toString()};\nconst mergeConversationStream = ${mergeConversationStream.toString()};\nconst toMappingConversation = ${toMappingConversation.toString()};\n(${installPageObserver.toString()})(${JSON.stringify(config)});\n})();\n`;
}
