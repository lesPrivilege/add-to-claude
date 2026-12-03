// Run with `node scripts/benchmark-handoff.js [baseline-checkout]`. All inputs are synthetic.
import { createHash } from 'node:crypto';
import { resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import vm from 'node:vm';

const root = fileURLToPath(new URL('../', import.meta.url));
const roots = process.argv[2] ? [resolve(process.argv[2]), root] : [root];
const turns = Array.from({ length: 5000 }, (_, index) => ({
  id: `turn-${index}`,
  role: index % 2 ? 'assistant' : 'user',
  markdown: 'Original Markdown · 中文\n\nSecond paragraph.',
  sourceLocators: [`synthetic.mapping["turn-${index}"].message`],
  contentFidelity: 'original-markdown',
}));
const input = {
  schemaVersion: 1,
  source: { type: 'synthetic', id: 'benchmark', title: 'Synthetic chat', locator: 'synthetic' },
  branches: {
    selectedLeaf: turns.at(-1).id,
    availableLeaves: [{ id: turns.at(-1).id, turnCount: turns.length }],
    selection: 'explicit',
  },
  turns,
  verification: { status: 'verified', issues: [] },
};
const checked = {
  ...input,
  verification: {
    status: 'partial',
    issues: turns.map((turn) => ({
      code: 'unreadable-markup',
      message: 'Synthetic content check.',
      sourceLocator: `${turn.sourceLocators[0]}.content`,
    })),
  },
};
const selected = turns.filter((_, index) => index % 3 === 0).map(({ id }) => id);
const newest = turns.slice(-6).map(({ id }) => id);
const markup = 'An inline SVG example <svg viewBox="0 0 100 100">\n'.repeat(12000);

function captureCase(bundle, count, repetitions) {
  const packets = [];
  const context = vm.createContext({ TextEncoder, URL });
  let listener;
  context.addEventListener = (kind, callback) => {
    if (kind === 'message') listener = callback;
  };
  context.removeEventListener = () => {};
  context.location = { origin: 'https://chatgpt.com', pathname: '/c/benchmark' };
  context.webkit = {
    messageHandlers: { handoff: { postMessage: (packet) => packets.push(packet) } },
  };
  vm.runInContext('globalThis.window = globalThis; globalThis.top = globalThis;', context);
  vm.runInContext(bundle, context);
  const port = {};
  listener({
    source: vm.runInContext('window', context),
    origin: context.location.origin,
    data: { type: 'add-to-claude/port' },
    ports: [port],
  });
  const end = turns[count - 1].id;
  const mapping = Object.fromEntries(
    turns.slice(0, count).map(({ id, role, markdown }, i) => [
      id,
      {
        parent: turns[i - 1]?.id ?? 'root',
        children: i + 1 < count ? [turns[i + 1].id] : [],
        message: {
          id,
          author: { role },
          status: 'finished_successfully',
          end_turn: true,
          content: { content_type: 'text', parts: [markdown.repeat(repetitions)] },
        },
      },
    ]),
  );
  mapping.root = { parent: null, children: [turns[0].id], message: null };
  const pageUrl = 'https://chatgpt.com/c/benchmark';
  const packet = {
    kind: 'response',
    pageUrl,
    responseUrl: 'https://chatgpt.com/backend-api/conversation/benchmark',
    capturedAt: '2026-12-03T00:00:00.000Z',
    body: JSON.stringify({ id: 'benchmark', current_node: end, mapping }),
  };
  return () => {
    port.onmessage({ data: { kind: 'changed', pageUrl } });
    packets.length = 0;
    port.onmessage({ data: packet });
    if (packets.length !== 2 || packets[0].kind !== 'ready' || packets[1].kind !== 'shape')
      throw new Error('The bridge did not publish the expected capture and diagnostics.');
    return packets;
  };
}

const results = [];
let clipboardSizes;
for (const checkout of roots) {
  const module = (name) => import(pathToFileURL(resolve(checkout, `src/${name}.js`)));
  const [{ compile, handoff }, { selectTurns }, { validateConversation }, { readableMarkdown }] =
    await Promise.all(['compile', 'projection', 'model', 'chatgpt-markup'].map(module));
  const { bundle } = await import(pathToFileURL(resolve(checkout, 'scripts/build-webkit.js')));
  const bridge = await bundle();
  const validated = validateConversation(checked);
  if (checkout === root) {
    clipboardSizes = [
      Buffer.byteLength(handoff(input).markdown),
      Buffer.byteLength(
        handoff(input, { turnIds: turns.slice(-2).map(({ id }) => id), note: 'latest exchange' })
          .markdown,
      ),
    ];
  }
  const cases = [
    ['Scope selection · 5,000 turns and 5,000 checks', () => selectTurns(validated, selected)],
    ['Complete hand-off · same selection', () => handoff(checked, { turnIds: selected })],
    ['Complete hand-off · newest six of 5,000', () => handoff(input, { turnIds: newest })],
    ['Complete projection · 5,000 turns, no checks', () => compile(null, input)],
    ['Markup · 12,000 unclosed SVG examples', () => readableMarkdown(markup)],
    ['Bridge response through ready and diagnostics · 80 turns', captureCase(bridge, 80, 3)],
    ['Bridge response through ready and diagnostics · 2,400 turns', captureCase(bridge, 2400, 27)],
  ];
  results.push(
    cases.map(([name, run]) => {
      for (let warmup = 0; warmup < 3; warmup++) run();
      const samples = [];
      let output;
      for (let sample = 0; sample < 9; sample++) {
        const start = performance.now();
        output = run();
        samples.push(performance.now() - start);
      }
      // New navigation metadata is covered by the bridge and native fixtures. Compare the delivered data here.
      const digest = createHash('sha256')
        .update(JSON.stringify(output, (key, value) => (key === 'turnBounds' ? undefined : value)))
        .digest('hex');
      return { name, ms: samples.sort((a, b) => a - b)[4], digest };
    }),
  );
}

const after = results.at(-1);
const before = results.length > 1 ? results[0] : null;
console.table(
  after.map(({ name, ms, digest }, index) => ({
    scenario: name,
    ...(before && { beforeMs: before[index].ms.toFixed(2) }),
    afterMs: ms.toFixed(2),
    ...(before && { speedup: `${(before[index].ms / ms).toFixed(2)}×` }),
    sha256: digest.slice(0, 12),
  })),
);
if (before && before.some(({ digest }, index) => digest !== after[index].digest)) {
  process.stderr.write('Benchmark outputs differ.\n');
  process.exitCode = 1;
}
const [allBytes, latestBytes] = clipboardSizes;
process.stdout.write(
  `Clipboard payload (5,000 synthetic turns): full ${allBytes} bytes, latest exchange ${latestBytes} bytes.\n`,
);
