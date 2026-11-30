import assert from 'node:assert/strict';
import test from 'node:test';
import { describeShape } from '../src/shape.js';

test('the structure report carries fixed names and turn membership, never text or ids', () => {
  const secret = 'Synthetic secret sentence 机密';
  const body = JSON.stringify({
    conversation_id: 'c-synthetic',
    current_node: 'm4',
    messages: [
      {
        id: 'm1',
        author: { role: 'user' },
        content: { content_type: 'text', parts: [secret] },
        status: 'finished_successfully',
      },
      {
        id: 'm2',
        author: { role: 'assistant' },
        content: { content_type: 'text', parts: ['a'] },
        status: 'finished_successfully',
        end_turn: true,
        recipient: 'all',
      },
      {
        id: 'm3',
        author: { role: 'user' },
        content: { content_type: 'text', parts: [secret] },
        status: 'finished_successfully',
        recipient: secret,
        metadata: { new_ui_field: { text: secret } },
      },
      {
        id: 'm4',
        author: { role: 'assistant' },
        content: { content_type: 'text', parts: ['b'] },
        status: 'finished_successfully',
        end_turn: true,
      },
    ],
  });
  const lines = describeShape(body);
  assert.equal(lines.length, 4);
  assert.match(lines[0], /^1 turn user text finished_successfully /u);
  assert.match(lines[2], /^3 LEFT OUT user text .*to=other .*meta=other-fields:1$/u);
  assert.ok(
    !lines.join('\n').includes('Synthetic') &&
      !lines.join('\n').includes('m3') &&
      !lines.join('\n').includes('c-synthetic'),
  );
});

test('stream diagnostics count unknown keys and redact values even when they look like labels', () => {
  const token = 'private_word_503';
  const message = {
    author: { role: token },
    content: { content_type: token, parts: [token] },
    status: token,
    end_turn: 8888888,
    recipient: token,
    channel: token,
    weight: 9999999,
    metadata: {
      [token]: 'private-value',
      content_references: [
        {
          type: token,
          [token]: 'private-value',
          items: [{ [token]: 'private-value', url: token }],
        },
      ],
    },
  };
  const lines = describeShape(
    JSON.stringify({
      coverage: 'observed-response',
      conversation: { current_node: 'a', mapping: { a: { message, parent: null } } },
    }),
  );
  assert.deepEqual(lines, [
    '1 LEFT OUT other other other end=other to=other ch=other w=other hidden=false meta=content_references,other-fields:1',
    '1 source other items[url,other-fields:1],type,other-fields:1 x1',
  ]);
});

test('the structure report names source fields and counts images, without their values', () => {
  const secret = 'https://private.example/secret-page';
  const lines = describeShape(
    JSON.stringify({
      conversation_id: 'c-synthetic',
      current_node: 'm1',
      messages: [
        {
          id: 'm1',
          author: { role: 'assistant' },
          content: {
            content_type: 'text',
            parts: ['<AsyncImage ref="turn1image0"/> <AsyncImage ref="turn1image1"/>'],
          },
          status: 'finished_successfully',
          metadata: {
            content_references: [
              {
                type: 'image_group',
                matched_text: secret,
                items: [{ url: secret, title: secret, refs: ['turn1image0'] }],
              },
            ],
          },
        },
      ],
    }),
  );
  assert.deepEqual(lines.slice(1), [
    '1 source image_group items[refs,title,url],matched_text,type x1',
    '1 images 2 with-source 1',
  ]);
  assert.ok(!lines.join('\n').includes('private.example'));
});
