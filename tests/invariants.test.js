import test from 'node:test';
import assert from 'node:assert/strict';
import { checkInvariants, stripComments } from '../scripts/lint-invariants.js';
import { compile } from '../src/compile.js';
import { validateConversation, verificationStatus } from '../src/model.js';
import { projectMarkdown } from '../src/projection.js';

test('repository boundary, security, metadata, and icon invariants pass', async () => {
  const errors = await checkInvariants();
  assert.deepEqual(errors, []);
});

test('stripComments ignores URLs inside strings and removes line/block comments', () => {
  const input = 'const url = "https://chatgpt.com"; // virtualKey: 36\n/* Process() */ ok();';
  const stripped = stripComments(input);
  assert.ok(stripped.includes('"https://chatgpt.com"'));
  assert.ok(!stripped.includes('virtualKey'));
  assert.ok(!stripped.includes('Process()'));
});

test('DOM snapshot verification can never be upgraded to verified or partial', () => {
  const domModel = validateConversation({
    schemaVersion: 1,
    source: {
      type: 'dom-snapshot',
      id: 'dom-1',
      title: 'Rendered chat',
      locator: 'https://chatgpt.com/c/dom-1',
    },
    turns: [
      {
        id: 't1',
        role: 'user',
        sourceLocators: ['article:0'],
        contentFidelity: 'rendered-text',
        markdown: 'Hello',
        citations: [],
      },
    ],
    branches: {
      selection: 'single-path',
      selectedLeaf: 't1',
      availableLeaves: [{ id: 't1', turnCount: 1 }],
    },
    attachments: [],
    verification: { status: 'verified', issues: [] },
  });
  assert.equal(domModel.verification.status, 'unverified');
  assert.equal(
    verificationStatus(domModel.source, domModel.turns, [], [], 'verified'),
    'unverified',
  );
  const md = projectMarkdown(domModel);
  assert.match(md, /verification: unverified/u);
});

test('format-1 hand-off escapes titles, HTML comments, and strips account prefixes from file names', () => {
  const packet = {
    kind: 'response',
    pageUrl: 'https://chatgpt.com/c/format1-contract',
    responseUrl: 'https://chatgpt.com/backend-api/conversation/format1-contract',
    capturedAt: '2026-10-17T00:00:00.000Z',
    method: 'GET',
    body: JSON.stringify({
      conversation_id: 'format1-contract',
      title: 'Title <script> & > test',
      current_node: 'a1',
      mapping: {
        root: { parent: null, children: ['u1--inject'], message: null },
        'u1--inject': {
          parent: 'root',
          children: ['a1'],
          message: {
            id: 'u1--inject',
            author: { role: 'user' },
            status: 'finished_successfully',
            content: { content_type: 'text', parts: ['Question'] },
          },
        },
        a1: {
          parent: 'u1--inject',
          children: [],
          message: {
            id: 'a1',
            author: { role: 'assistant' },
            status: 'finished_successfully',
            end_turn: true,
            content: {
              content_type: 'text',
              parts: ['Answer with [file](sandbox:/mnt/data/report.csv)'],
            },
            metadata: {
              attachments: [
                {
                  id: 'file-1',
                  name: 'user-secretAcct1234567890_deadbeef_mnt_data_report.csv',
                },
              ],
            },
          },
        },
      },
    }),
  };
  const result = compile(packet);
  assert.ok(result.markdown.startsWith('# Title &lt;script&gt; & &gt; test\n'));
  assert.ok(result.markdown.includes('<!-- source: response.mapping["u1- -inject"].message -->'));
  assert.ok(!result.markdown.includes('u1--inject'));
  assert.ok(!result.markdown.includes('secretAcct1234567890'));
  assert.equal(result.verification, 'partial');
});
