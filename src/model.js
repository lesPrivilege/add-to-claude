/** The portable data boundary. No browser, filesystem, network or shell access. */
export const LIMITS = Object.freeze({
  maxTextBytes: 8 * 1024 * 1024,
  maxImportBytes: 64 * 1024 * 1024,
  maxTurns: 5000,
  maxNodes: 20000,
  maxConversations: 10000,
  maxAttachments: 1000,
  maxAttachmentBytes: 25 * 1024 * 1024,
});

const encoder = new TextEncoder();
const sourceTypes = new Set([
  'chatgpt-export',
  'chatgpt-response',
  'dom-snapshot',
  'synthetic',
  'imported',
]);
const fidelities = new Set(['original-markdown', 'rendered-text', 'partial']);
const attachmentStates = new Set(['download-needed', 'inaccessible', 'expired', 'available']);
const statuses = new Set(['verified', 'partial', 'unverified']);
const selections = new Set(['current-node', 'explicit', 'single-path']);

function record(value, label) {
  if (!value || typeof value !== 'object' || Array.isArray(value))
    throw new TypeError(`${label} must be an object.`);
  return value;
}

function string(value, label, max = 2048, { empty = false } = {}) {
  if (
    typeof value !== 'string' ||
    (!empty && !value.trim()) ||
    value.length > max ||
    /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/u.test(value)
  ) {
    throw new TypeError(
      `${label} must be ${empty ? '' : 'nonempty '}text of at most ${max} characters, without control characters.`,
    );
  }
  return value;
}

function id(value, label) {
  const result = string(value, label, 512);
  if (/[\r\n\t]/u.test(result)) throw new TypeError(`${label} cannot contain line breaks or tabs.`);
  return result;
}

function array(value, label, max) {
  if (!Array.isArray(value) || value.length > max)
    throw new TypeError(`${label} must be an array of at most ${max} items.`);
  return value;
}

/** Return an absolute HTTP(S) URL, or null. Credentials and active/file schemes are rejected. */
export function safeUrl(value) {
  if (typeof value !== 'string' || value.length > 8192 || /[\u0000-\u0020\u007f]/u.test(value))
    return null;
  try {
    const url = new URL(value);
    return ['https:', 'http:'].includes(url.protocol) && !url.username && !url.password
      ? url.href
      : null;
  } catch {
    return null;
  }
}

function optionalUrl(value, label) {
  if (value === undefined || value === null || value === '') return undefined;
  const result = safeUrl(value);
  if (!result) throw new TypeError(`${label} must be an HTTP(S) URL without credentials.`);
  return result;
}

/** Verification limits that apply even if the caller selects fewer turns or saves every file. */
export function verificationStatus(source, turns, issues, attachments, status = 'verified') {
  if (source.type === 'dom-snapshot') return 'unverified';
  if (source.response?.webSocket) return 'partial';
  if (status !== 'verified') return status;
  const response = source.response;
  return (response?.method === 'POST' &&
    (!response.streamCompleted || response.coverage === 'partial-history')) ||
    issues.length ||
    !turns.length ||
    turns.some((turn) => turn.contentFidelity !== 'original-markdown') ||
    attachments.some((file) => file.status !== 'available')
    ? 'partial'
    : 'verified';
}

/** Validate and copy a schemaVersion: 1 conversation, dropping unknown properties. Throws on invalid input. */
export function validateConversation(data) {
  record(data, 'Conversation');
  if (data.schemaVersion !== 1)
    throw new TypeError('Unsupported conversation schema. Expected schemaVersion: 1.');
  const inputSource = record(data.source, 'Source');
  if (!sourceTypes.has(inputSource.type))
    throw new TypeError('Unsupported conversation source type.');
  const source = {
    type: inputSource.type,
    id: id(inputSource.id, 'Source ID'),
    title: string(inputSource.title, 'Title', 500),
    locator: string(inputSource.locator, 'Source locator'),
  };
  const url = optionalUrl(inputSource.url, 'Source URL');
  if (url) source.url = url;
  if (inputSource.excludedMessages !== undefined) {
    if (
      !Number.isSafeInteger(inputSource.excludedMessages) ||
      inputSource.excludedMessages < 0 ||
      inputSource.excludedMessages > LIMITS.maxNodes
    )
      throw new TypeError('Excluded internal-message count is outside the supported bound.');
    source.excludedMessages = inputSource.excludedMessages;
  }
  if (source.type === 'chatgpt-response' || inputSource.response !== undefined) {
    const response = record(inputSource.response, 'Original response evidence');
    if (source.type !== 'chatgpt-response' || !source.url)
      throw new TypeError('Original response evidence requires a browser response source.');
    const page = new URL(source.url);
    const responseMethod = response.method ?? 'GET';
    const pageId = /^\/(?:g\/[A-Za-z0-9_-]{1,200}\/)?c\/([A-Za-z0-9_-]{1,200})\/?$/u.exec(
      page.pathname,
    )?.[1];
    if (
      page.protocol !== 'https:' ||
      !['chatgpt.com', 'chat.openai.com'].includes(page.hostname) ||
      page.port ||
      pageId !== source.id ||
      !['GET', 'POST'].includes(responseMethod) ||
      (responseMethod === 'GET' &&
        response.url !== `${page.origin}/backend-api/conversation/${source.id}` &&
        String(response.url).split('?')[0] !==
          `${page.origin}/backend-api/conversations/${source.id}`) ||
      (responseMethod === 'POST' &&
        ![
          `${page.origin}/backend-api/conversation`,
          `${page.origin}/backend-api/f/conversation`,
        ].includes(response.url))
    )
      throw new TypeError('Original response evidence must match the selected conversation.');
    if (
      typeof response.capturedAt !== 'string' ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/u.test(response.capturedAt) ||
      !Number.isFinite(Date.parse(response.capturedAt)) ||
      new Date(response.capturedAt).toISOString() !== response.capturedAt ||
      !Number.isSafeInteger(response.observedNodes) ||
      response.observedNodes < 1 ||
      response.observedNodes > LIMITS.maxNodes
    )
      throw new TypeError('Original response evidence needs a valid time and bounded node count.');
    source.response = {
      url: response.url,
      capturedAt: response.capturedAt,
      observedNodes: response.observedNodes,
    };
    if (response.webSocket !== undefined) {
      const socket = record(response.webSocket, 'WebSocket source evidence');
      if (
        responseMethod !== 'POST' ||
        socket.origin !== 'wss://ws.chatgpt.com' ||
        typeof socket.topic !== 'string' ||
        !/^conversation-turn-[A-Za-z0-9_-]{1,200}$/u.test(socket.topic) ||
        socket.coverage !== 'unverified-replay' ||
        typeof socket.terminalObserved !== 'boolean'
      )
        throw new TypeError(
          'WebSocket evidence must identify an observed turn topic with explicit coverage.',
        );
      source.response.webSocket = {
        origin: socket.origin,
        topic: socket.topic,
        coverage: socket.coverage,
        terminalObserved: socket.terminalObserved,
      };
    }
    if (responseMethod === 'POST') {
      if (
        !['observed-response', 'new-conversation', 'partial-history'].includes(response.coverage) ||
        typeof response.streamCompleted !== 'boolean'
      )
        throw new TypeError('Observed stream evidence requires explicit coverage and completion.');
      const requestMessageIds = array(
        response.requestMessageIds,
        'Observed request message IDs',
        LIMITS.maxNodes,
      ).map((value) => id(value, 'Observed request message ID'));
      if (new Set(requestMessageIds).size !== requestMessageIds.length)
        throw new TypeError('Observed request message IDs must be unique.');
      Object.assign(source.response, {
        method: 'POST',
        coverage: response.coverage,
        streamCompleted: response.streamCompleted,
        requestMessageIds,
      });
    }
  }
  let bytes = 0;
  const count = (value) => {
    bytes += encoder.encode(value).byteLength;
    if (bytes > LIMITS.maxTextBytes)
      throw new RangeError('Selected conversation exceeds the 8 MiB text limit.');
    return value;
  };
  count(source.title);
  const turnIds = new Set();
  const turns = array(data.turns, 'Turns', LIMITS.maxTurns).map((item, index) => {
    const turn = record(item, `Turn ${index + 1}`);
    const turnId = id(turn.id, 'Turn ID');
    if (turnIds.has(turnId)) throw new TypeError(`Duplicate turn ID: ${turnId}`);
    turnIds.add(turnId);
    if (!['user', 'assistant'].includes(turn.role))
      throw new TypeError('Turn role must be user or assistant.');
    if (!fidelities.has(turn.contentFidelity))
      throw new TypeError('Turn content fidelity is required.');
    const markdown = count(
      string(turn.markdown, 'Turn Markdown', LIMITS.maxTextBytes, { empty: true }),
    );
    if (!Array.isArray(turn.sourceLocators) || !turn.sourceLocators.length)
      throw new TypeError('A turn needs at least one source locator.');
    const output = {
      id: turnId,
      role: turn.role,
      markdown,
      // Where the turn's messages are in the source, in order: one, or an exchange's assistant messages.
      sourceLocators: array(turn.sourceLocators, 'Turn source locators', 1000).map((locator) =>
        string(locator, 'Turn source locator'),
      ),
      contentFidelity: turn.contentFidelity,
    };
    if (turn.renderedIndex !== undefined) {
      if (
        !Number.isInteger(turn.renderedIndex) ||
        turn.renderedIndex < 0 ||
        turn.renderedIndex > 1000000
      )
        throw new TypeError('Rendered turn index must be a bounded nonnegative integer.');
      output.renderedIndex = turn.renderedIndex;
    }
    if (turn.sourceMessageId !== undefined)
      output.sourceMessageId = id(turn.sourceMessageId, 'Rendered source message ID');
    if (turn.sourceMessageIds !== undefined)
      output.sourceMessageIds = array(turn.sourceMessageIds, 'Source message IDs', 1000).map(
        (value) => id(value, 'Source message ID'),
      );
    if (turn.renderedMarkdown !== undefined) {
      output.renderedMarkdown = count(
        string(turn.renderedMarkdown, 'Rendered turn Markdown', LIMITS.maxTextBytes),
      );
      output.contentFidelity = 'partial';
    }
    if (turn.uiSource?.length)
      output.uiSource = array(turn.uiSource, 'ChatGPT UI sources', 1000).map((value) =>
        count(string(value, 'ChatGPT UI source', LIMITS.maxTextBytes)),
      );
    // The source's raw text parts, as stored. `markdown` is their readable form: the same text
    // with ChatGPT's rendering markup (citation markers, layout tags) resolved.
    if (turn.originalParts !== undefined)
      output.originalParts = array(turn.originalParts, 'Original text parts', 10000).map((part) =>
        string(part, 'Original text part', LIMITS.maxTextBytes, { empty: true }),
      );
    if (turn.code !== undefined) {
      record(turn.code, 'Structured code');
      const language = count(string(turn.code.language, 'Code language', 128, { empty: true }));
      if (/[\r\n\t]/u.test(language))
        throw new TypeError('Code language must be a single-line label.');
      const sourceText = string(turn.code.sourceText, 'Original code text', LIMITS.maxTextBytes, {
        empty: true,
      });
      if (sourceText !== markdown)
        throw new TypeError('Original code text must match the preserved turn text.');
      output.code = { language, sourceText };
      // Structured code is faithfully retained as data, but its fenced Markdown projection is a conversion.
      output.contentFidelity = 'partial';
    }
    output.citations = array(turn.citations ?? [], 'Citations', 1000).map((citation) => {
      record(citation, 'Citation');
      const result = {
        url: optionalUrl(citation.url, 'Citation URL'),
        title: count(string(citation.title ?? citation.url, 'Citation title', 2000)),
        sourceLocator: string(citation.sourceLocator, 'Citation locator'),
      };
      if (!result.url) throw new TypeError('Citation URL is required.');
      return result;
    });
    return output;
  });
  if (inputSource.capture !== undefined) {
    const capture = record(inputSource.capture, 'Capture evidence');
    if (source.type !== 'dom-snapshot')
      throw new TypeError('Capture evidence requires a DOM snapshot source.');
    if (
      typeof capture.capturedAt !== 'string' ||
      !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/u.test(capture.capturedAt) ||
      !Number.isFinite(Date.parse(capture.capturedAt)) ||
      new Date(capture.capturedAt).toISOString() !== capture.capturedAt
    )
      throw new TypeError('Capture time must be an ISO UTC timestamp.');
    if (capture.observedTurns !== turns.length)
      throw new TypeError('Capture evidence must match the number of observed turns.');
    const observedIndices = array(
      capture.observedIndices,
      'Observed turn indices',
      LIMITS.maxTurns,
    ).map((value) => {
      if (!Number.isInteger(value) || value < 0 || value > 1000000)
        throw new TypeError('Observed turn indices must be bounded nonnegative integers.');
      return value;
    });
    if (observedIndices.length > turns.length)
      throw new TypeError('Capture evidence contains too many turn indices.');
    if (
      !Number.isInteger(capture.hiddenTurns) ||
      capture.hiddenTurns < 0 ||
      capture.hiddenTurns > LIMITS.maxNodes
    )
      throw new TypeError('Hidden turn evidence is outside the supported bound.');
    for (const key of ['streaming', 'branchControls', 'truncated'])
      if (typeof capture[key] !== 'boolean')
        throw new TypeError(`Capture ${key} must be a boolean.`);
    source.capture = {
      capturedAt: capture.capturedAt,
      observedTurns: capture.observedTurns,
      observedIndices,
      hiddenTurns: capture.hiddenTurns,
      streaming: capture.streaming,
      branchControls: capture.branchControls,
      truncated: capture.truncated,
    };
    if (capture.reportedTotal !== undefined) {
      if (
        !Number.isInteger(capture.reportedTotal) ||
        capture.reportedTotal < 0 ||
        capture.reportedTotal > 1000000
      )
        throw new TypeError('Reported turn count is outside the supported bound.');
      source.capture.reportedTotal = capture.reportedTotal;
    }
  }
  if (inputSource.collection !== undefined) {
    const collection = record(inputSource.collection, 'Collection evidence');
    if (source.type !== 'dom-snapshot')
      throw new TypeError('Collection evidence requires a DOM snapshot source.');
    for (const key of ['startedAt', 'finishedAt'])
      if (
        typeof collection[key] !== 'string' ||
        !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/u.test(collection[key]) ||
        !Number.isFinite(Date.parse(collection[key])) ||
        new Date(collection[key]).toISOString() !== collection[key]
      )
        throw new TypeError('Collection times must be ISO UTC timestamps.');
    for (const [key, maximum] of [
      ['durationMs', 120000],
      ['steps', 200],
      ['snapshots', 200],
      ['orderedTurns', LIMITS.maxTurns],
    ])
      if (!Number.isInteger(collection[key]) || collection[key] < 0 || collection[key] > maximum)
        throw new TypeError(`Collection ${key} is outside its supported bound.`);
    if (collection.orderedTurns !== turns.length)
      throw new TypeError('Collection evidence must match the ordered turn count.');
    for (const key of ['startObserved', 'endObserved', 'restoredScroll', 'indicesAvailable'])
      if (typeof collection[key] !== 'boolean')
        throw new TypeError(`Collection ${key} must be a boolean.`);
    const reasons = new Set([
      'observed-boundaries',
      'gaps',
      'step-limit',
      'duration-limit',
      'turn-limit',
      'byte-limit',
      'stalled',
      'capture-limit',
      'cancelled',
      'streaming',
      'navigation',
      'conflict',
      'disconnected',
      'user-intervened',
      'capture-error',
      'unstable-identity',
    ]);
    if (!reasons.has(collection.stoppedReason))
      throw new TypeError('Unknown collection stop reason.');
    const gaps = array(collection.gaps, 'Observed collection gaps', LIMITS.maxTurns).map((gap) => {
      record(gap, 'Collection gap');
      if (
        !Number.isInteger(gap.from) ||
        !Number.isInteger(gap.to) ||
        gap.from < 0 ||
        gap.to < gap.from ||
        gap.to > 1000000
      )
        throw new TypeError('Collection gaps must contain bounded ordered indices.');
      return { from: gap.from, to: gap.to };
    });
    source.collection = {
      startedAt: collection.startedAt,
      finishedAt: collection.finishedAt,
      durationMs: collection.durationMs,
      steps: collection.steps,
      snapshots: collection.snapshots,
      orderedTurns: collection.orderedTurns,
      startObserved: collection.startObserved,
      endObserved: collection.endObserved,
      restoredScroll: collection.restoredScroll,
      indicesAvailable: collection.indicesAvailable,
      gaps,
      stoppedReason: collection.stoppedReason,
    };
    if (collection.reportedTotal !== undefined) {
      if (
        !Number.isInteger(collection.reportedTotal) ||
        collection.reportedTotal < 0 ||
        collection.reportedTotal > 1000000
      )
        throw new TypeError('Collection reported total is outside its supported bound.');
      source.collection.reportedTotal = collection.reportedTotal;
    }
  }
  const inputBranches = record(data.branches, 'Branches');
  if (!selections.has(inputBranches.selection))
    throw new TypeError('Branch selection must be explicit.');
  const leafIds = new Set();
  const availableLeaves = array(
    inputBranches.availableLeaves,
    'Available branches',
    LIMITS.maxNodes,
  ).map((leaf) => {
    record(leaf, 'Branch');
    const leafId = id(leaf.id, 'Branch ID');
    if (leafIds.has(leafId)) throw new TypeError('Duplicate branch ID.');
    leafIds.add(leafId);
    if (!Number.isInteger(leaf.turnCount) || leaf.turnCount < 0 || leaf.turnCount > LIMITS.maxTurns)
      throw new TypeError('Invalid branch turn count.');
    return { id: leafId, turnCount: leaf.turnCount };
  });
  const selectedLeaf = id(inputBranches.selectedLeaf, 'Selected branch');
  if (!leafIds.has(selectedLeaf))
    throw new TypeError('Selected branch is missing from available branches.');
  const branches = { selectedLeaf, availableLeaves, selection: inputBranches.selection };
  const verificationInput = record(data.verification, 'Verification');
  if (!statuses.has(verificationInput.status))
    throw new TypeError('Verification status is required.');
  const issues = array(verificationInput.issues, 'Verification issues', 10000).map((issue) => {
    record(issue, 'Verification issue');
    const output = {
      code: id(issue.code, 'Issue code'),
      message: count(string(issue.message, 'Issue message', 2000)),
    };
    if (issue.sourceLocator !== undefined)
      output.sourceLocator = string(issue.sourceLocator, 'Issue locator');
    return output;
  });
  const attachmentIds = new Set();
  const attachments = array(data.attachments ?? [], 'Attachments', LIMITS.maxAttachments).map(
    (item) => {
      record(item, 'Attachment');
      const attachmentId = id(item.id, 'Attachment ID');
      if (attachmentIds.has(attachmentId)) throw new TypeError('Duplicate attachment ID.');
      attachmentIds.add(attachmentId);
      if (!attachmentStates.has(item.status)) throw new TypeError('Invalid attachment status.');
      // A display name is never a filesystem path. Even exported names must satisfy this boundary.
      const name = string(item.name, 'Attachment name', 255);
      if (name === '.' || name === '..' || /[\\/\r\n\t]/u.test(name))
        throw new TypeError('Attachment names must be plain filenames, without path separators.');
      const output = {
        id: attachmentId,
        name,
        sourceLocator: string(item.sourceLocator, 'Attachment locator'),
        status: item.status,
      };
      // Browser completion metadata helps pair an explicitly chosen File; it is not byte proof.
      if (item.download !== undefined) {
        const download = record(item.download, 'Download metadata');
        const name = string(download.name, 'Downloaded filename', 180);
        if (name === '.' || name === '..' || /[\\/\r\n\t]/u.test(name))
          throw new TypeError('Downloaded names must be plain filenames.');
        if (
          !Number.isSafeInteger(download.size) ||
          download.size < 0 ||
          download.size > 5 * 1024 * 1024
        )
          throw new TypeError('Download size must be between zero and 5 MiB.');
        output.download = { name, size: download.size };
      }
      if (item.localName !== undefined) {
        const localName = string(item.localName, 'Selected attachment filename', 255);
        if (localName === '.' || localName === '..' || /[\\/\r\n\t]/u.test(localName))
          throw new TypeError(
            'Selected attachment names must be plain filenames, without path separators.',
          );
        output.localName = localName;
      }
      if (item.sha256 !== undefined) {
        if (typeof item.sha256 !== 'string' || !/^[a-f0-9]{64}$/u.test(item.sha256))
          throw new TypeError(
            'Attachment SHA-256 must contain 64 lowercase hexadecimal characters.',
          );
        output.sha256 = item.sha256;
      }
      if (item.messageId !== undefined)
        output.messageId = id(item.messageId, 'Attachment message ID');
      if (item.turnId !== undefined) {
        output.turnId = id(item.turnId, 'Attachment turn ID');
        if (!turnIds.has(output.turnId))
          throw new TypeError('Attachment refers to an unknown turn.');
      }
      const attachmentUrl = optionalUrl(item.url, 'Attachment URL');
      if (attachmentUrl) output.url = attachmentUrl;
      if (item.mediaType !== undefined)
        output.mediaType = string(item.mediaType, 'Attachment media type', 200);
      if (item.size !== undefined) {
        if (
          !Number.isSafeInteger(item.size) ||
          item.size < 0 ||
          item.size > LIMITS.maxAttachmentBytes
        )
          throw new TypeError('Attachment size must be between 0 and 25 MiB.');
        output.size = item.size;
      }
      if (item.status === 'available') {
        if (
          typeof item.sha256 !== 'string' ||
          !/^[a-f0-9]{64}$/u.test(item.sha256) ||
          typeof item.localFileId !== 'string' ||
          !/^[a-zA-Z0-9_-]{1,128}$/u.test(item.localFileId)
        ) {
          throw new TypeError(
            'An available attachment needs a selected local file ID and SHA-256 digest.',
          );
        }
        output.sha256 = item.sha256;
        output.localFileId = item.localFileId;
      }
      return output;
    },
  );
  const status = verificationStatus(source, turns, issues, attachments, verificationInput.status);
  return {
    schemaVersion: 1,
    source,
    turns,
    branches,
    verification: { status, issues },
    attachments,
  };
}
