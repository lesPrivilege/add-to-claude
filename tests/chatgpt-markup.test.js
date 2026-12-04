import test from 'node:test';
import assert from 'node:assert/strict';
import { readableMarkdown } from '../src/chatgpt-markup.js';

// Synthetic text in the shape of ChatGPT's 2026 laid-out ("genui") answers.
const cards = [
  'Two options:',
  '',
  '<box gap={3}>',
  '  <row align="start" gap={3}>',
  '    <AsyncImage ref="turn1image0" aspectRatio="4:5" maxWidth="148px"/>',
  '    <box flex="1" gap={1}>',
  '      **1. <Entity category="software" value="Field Notes" disambig="a writing app"/>**',
  '      <text color="secondary" size="xs">Local-first · plain files</text>',
  '      <text size="sm"><Link url="https://example.com/notes" title="Site [beta]"/> <Cite ref="turn1search0"/></text>',
  '    </box>',
  '  </row>',
  '  <divider color="subtle"/>',
  '</box>',
  '<row align="center" border radius="lg" padding={3} gap={3}>',
  '  <icon name="file-text" size="2xl" color="secondary"/>',
  '  <box flex="1" gap={1}>',
  '    **[plan.md](sandbox:/mnt/data/plan.md)**',
  '    <text color="secondary" size="xs">Markdown · 721 bytes</text>',
  '  </box>',
  '  <icon name="download" color="secondary"/>',
  '</row>',
  '<caption>Geometry is approximate</caption>',
  '',
  'That is all.',
].join('\n');

test('layout tags unwrap to their content, dedented and separated by block', () => {
  const result = readableMarkdown(cards);
  assert.equal(
    result.markdown,
    [
      'Two options:',
      '',
      '**1. Field Notes**',
      'Local-first · plain files',
      '[Site \\[beta\\]](https://example.com/notes)',
      '',
      '**[plan.md](sandbox:/mnt/data/plan.md)**',
      'Markdown · 721 bytes',
      '',
      'Geometry is approximate',
      '',
      'That is all.',
    ].join('\n'),
  );
  assert.deepEqual(result.cites, [
    { marker: '<Cite ref="turn1search0"/>', refs: ['turn1search0'] },
  ]);
  // The image is content left out; icons and dividers are decoration.
  assert.equal(result.omitted, 1);
  assert.deepEqual(result.images, ['turn1image0']);
});

test("a writing block keeps its Markdown; a scripted widget's template lines go", () => {
  const text = [
    '{@body const sizes=["16px","24px"]}',
    '<grid columns={3} gap={2}>',
    '  {#each sizes as s}',
    '    <grid-item><text weight="medium" tabularNums>{s}</text></grid-item>',
    '  {/each}',
    '</grid>',
    '<WritingBlock id="58317" variant="document">## Origins',
    '',
    'First paragraph.',
    '',
    '    indented code stays',
    '</WritingBlock>',
  ].join('\n');
  const result = readableMarkdown(text);
  assert.equal(result.omitted, 1, 'the script counts as an omitted widget');
  assert.equal(
    result.markdown,
    ['## Origins', '', 'First paragraph.', '', '    indented code stays'].join('\n'),
  );
});

test('large inline SVG stays whole below the text limit', () => {
  const text = `<svg>\n${'<g/>\n'.repeat(150_000)}</svg>`;
  assert.equal(readableMarkdown(text).markdown, `\x60\x60\x60svg\n${text}\n\x60\x60\x60`);
});

test('inline SVG is kept whole in a fenced svg block', () => {
  const text = [
    'Sketch:',
    '<box>',
    '  <svg viewBox="0 0 24 24" width="24">',
    '    <path d="M4 4h16"/>',
    '    <text x="2">A</text>',
    '  </svg>',
    '  <text>Caption</text>',
    '</box>',
    'Inline <svg width="8"><circle r="4"/></svg> too.',
  ].join('\n');
  assert.equal(
    readableMarkdown(text).markdown,
    [
      'Sketch:',
      '```svg',
      '<svg viewBox="0 0 24 24" width="24">',
      '  <path d="M4 4h16"/>',
      '  <text x="2">A</text>',
      '</svg>',
      '```',
      'Caption',
      '',
      'Inline',
      '```svg',
      '<svg width="8"><circle r="4"/></svg>',
      '```',
      'too.',
    ].join('\n'),
  );
});

test('code, inline code and unknown tags are never touched', () => {
  const text = [
    'Write `<box gap={3}>` or `citeturn0search0` literally. <panel a="1"/> <textarea>x</textarea>',
    '```html',
    '<box gap={3}><text>kept</text></box>',
    '<svg><path/></svg>',
    '```',
    '~~~',
    '<Cite ref="turn0search0"/>',
    '~~~',
    '',
  ].join('\n');
  const result = readableMarkdown(text);
  assert.equal(result.markdown, text);
  assert.deepEqual(result.cites, []);
});

test('private-use markers become display text, drop citations and leave out image groups', () => {
  const text = [
    'Try urlCC Switchturn562060search11 first.citeturn833221search5turn833221search2',
    'image_group{"layout":"carousel","query":["CC Switch"]}',
    'Made by entity["company","Example Labs","a software studio"] citeturn0search1.',
    '',
  ].join('\n');
  const result = readableMarkdown(text);
  assert.equal(result.markdown, 'Try CC Switch first.\nMade by Example Labs.\n');
  assert.deepEqual(result.cites, [
    { marker: 'urlCC Switchturn562060search11', refs: ['turn562060search11'] },
    {
      marker: 'citeturn833221search5turn833221search2',
      refs: ['turn833221search5', 'turn833221search2'],
    },
    { marker: 'citeturn0search1', refs: ['turn0search1'] },
  ]);
  assert.equal(result.omitted, 1);
  assert.deepEqual(result.images, []);
});

test('text without markup is returned exactly, trailing spaces and blank lines included', () => {
  for (const text of ['  **Exact** 中文 ✓  \n\n\n', 'a < b and c > d', ''])
    assert.deepEqual(readableMarkdown(text), {
      markdown: text,
      cites: [],
      images: [],
      omitted: 0,
      unreadable: 0,
    });
});

test('bare attribute values and form controls unwrap like the other layout tags', () => {
  const { markdown } = readableMarkdown(
    [
      '<row align=start gap={3}>',
      '  <box gap=0>',
      '    **A · 负形穿槽**',
      '  </box>',
      '</row>',
      '<radio-group direction="col" value={scope} onChange={setScope}>',
      '  <radio value="all">全部消息</radio>',
      '</radio-group>',
      '<button block onClick={()=>GenUI.issueNewTurn("x")}>查看细节</button>',
    ].join('\n'),
  );
  assert.equal(markdown, ['**A · 负形穿槽**', '', '全部消息', '', '查看细节'].join('\n'));
});

test('a scripted checklist widget leaves its labels, not its code', () => {
  const text = [
    'Acceptance matrix',
    '{@body const tests=[{id:"E05",name:"Append"}]}',
    '{@body const [checks,setChecks]=DIL.useState({})}',
    '<badge color="secondary">IMG-GEN-72</badge>',
    '{#each tests as t}',
    '  {t.id}',
    '  {t.name}',
    '  <select size="md" value={checks[t.id]||"pending"} onChange={v=>setChecks(p=>({...p,[t.id]:v}))} options={[{label:"Pending",value:"pending"}]}/>',
    '{/each}',
    '<button block color="primary" onClick={()=>GenUI.copy("Run\\n"+tests.map(t=>`${t.id}: ${(checks[t.id]||"pending")}`).join("\\n"))}>',
    '   Copy results',
    '</button>',
  ].join('\n');
  const result = readableMarkdown(text);
  assert.equal(result.markdown, ['Acceptance matrix', 'IMG-GEN-72', '   Copy results'].join('\n'));
  assert.equal(result.omitted, 2);
});

test('a memory mark goes without a trace, leaving the text beside it', () => {
  const { markdown, cites, omitted } = readableMarkdown(
    'Build an adapter.<MemoryCite />\nNext <MemoryCite/> line.',
  );
  assert.equal(markdown, 'Build an adapter.\nNext line.');
  assert.deepEqual([cites.length, omitted], [0, 0]);
});

test('nested layout goes flush left, so deep boxes never read as code; fenced code keeps its shape', () => {
  const text = [
    '<box gap={2}>',
    '  <text weight="medium">Layered plan</text>',
    '  **Planner**',
    '  <row gap={3}>',
    '    <box flex="1">',
    '      Default path',
    '      **Cheap search**',
    '    </box>',
    '    <icon name="arrow-right"/>',
    '    <box flex="1">',
    '      Escalation',
    '      **Semantic search**',
    '      ```js',
    '      if (miss) {',
    '        escalate();',
    '      }',
    '      ```',
    '    </box>',
    '  </row>',
    '</box>',
  ].join('\n');
  assert.equal(
    readableMarkdown(text).markdown,
    [
      'Layered plan',
      '**Planner**',
      'Default path',
      '**Cheap search**',
      '',
      'Escalation',
      '**Semantic search**',
      '```js',
      'if (miss) {',
      '  escalate();',
      '}',
      '```',
    ].join('\n'),
  );
});

test('markers it cannot read stay as written and are counted', () => {
  const entity = '\ue200entity\ue202{"shape":"new"}\ue201';
  const result = readableMarkdown(`See ${entity} and a stray \ue201 mark.`);
  assert.equal(result.markdown, `See ${entity} and a stray \ue201 mark.`);
  assert.equal(result.unreadable, 1);
  assert.equal(readableMarkdown('\ue200cite\ue202turn0search0\ue201 read').unreadable, 0);
  // Code shows its text as written; a marker inside it is not ChatGPT's markup failing.
  const code = 'x = "\ue200cite\ue202turn0search0\ue201"';
  assert.equal(readableMarkdown(`Here:\n\`\`\`\n${code}\n\`\`\`\n`).unreadable, 0);
  assert.equal(readableMarkdown(`Use \`${code}\` here.`).unreadable, 0);
  assert.equal(readableMarkdown(`~~~\n${code}\n~~~\nThen \ue201.`).unreadable, 1);
});

test('rendered attribute text preserves braced literals and unescaped special characters', () => {
  assert.equal(readableMarkdown('<Entity value="{literal}"/>').markdown, '{literal}');
  assert.equal(readableMarkdown('<Entity value="A & B < C > D"/>').markdown, 'A & B < C > D');
});
