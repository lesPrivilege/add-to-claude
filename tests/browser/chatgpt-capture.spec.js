import { test, expect } from '@playwright/test';
import { bundle } from '../../scripts/build-webkit.js';
import { createPageObserverScript } from '../../src/page-observer.js';

const url = 'https://chatgpt.com/c/visible';
const user = '<div data-message-author-role="user" data-message-id="u">Synthetic question</div>';
const answer = (body) =>
  `<div data-message-author-role="assistant" data-message-id="a">${body}</div>`;
const asset =
  'data:image/svg+xml,%3Csvg%20xmlns=%22http://www.w3.org/2000/svg%22%20width=%22120%22%20height=%2280%22%3E%3Crect%20width=%22120%22%20height=%2280%22%20fill=%22red%22/%3E%3C/svg%3E';
const image = `<img src="${asset}" width="120" height="80" alt="">`;
const original = {
  conversation_id: 'visible',
  title: 'Synthetic chat',
  current_node: 'a',
  page_info: { has_previous_page: false },
  messages: [
    {
      id: 'u',
      author: { role: 'user' },
      status: 'finished_successfully',
      content: { content_type: 'text', parts: ['Synthetic question'] },
    },
    {
      id: 'a',
      author: { role: 'assistant' },
      status: 'finished_successfully',
      end_turn: true,
      content: {
        content_type: 'text',
        parts: [
          '<box>\nOriginal **answer** <Cite ref="turn1search0"/>\n{@script const synthetic = true;}\n</box>',
        ],
      },
      metadata: {
        search_result_groups: [
          {
            entries: [
              { ref_id: 'turn1search0', url: 'https://example.com/cited', title: 'Cited' },
              { ref_id: 'turn1search1', url: 'https://example.com/related', title: 'Related' },
            ],
          },
        ],
      },
    },
  ],
};

async function open(page, html, initialURL = url) {
  const requests = [];
  await page.addInitScript({
    content: `
      globalThis.handoffs = [];
      globalThis.webkit = { messageHandlers: { handoff: { postMessage: (value) => handoffs.push(value) } } };
      ${await bundle()}
      ${createPageObserverScript()}
    `,
  });
  await page.route('https://chatgpt.com/**', (route) => {
    requests.push(route.request().url());
    return route.request().isNavigationRequest()
      ? route.fulfill({
          contentType: 'text/html',
          body: `<!doctype html><title>Synthetic chat</title><main>${html}</main>`,
        })
      : route.fulfill({ json: original });
  });
  await page.goto(initialURL);
  const current = () => page.evaluate(() => handoffs.findLast((item) => item.kind === 'ready'));
  return { current, requests };
}

for (const path of ['/', '/g/g-synthetic']) {
  test(`capture a first reply on ${path} before ChatGPT assigns its conversation address`, async ({
    page,
  }) => {
    const root = new URL(path, url).href;
    const { current, requests } = await open(
      page,
      `${user}${answer('First reply so far')}<button data-testid="stop-button">Stop</button><textarea>Unsent draft</textarea>`,
      root,
    );
    expect(await current()).toBeUndefined();
    expect(await page.evaluate((source) => addToClaudeCaptureVisible(source), root)).toBe(true);
    const first = await current();
    expect(first).toMatchObject({
      page: root,
      verification: 'unverified',
      capture: 'visible',
      turns: 2,
    });
    expect(first.provisional).toMatch(/^[a-f\d-]{36}$/u);
    expect(first.checks['unassigned-conversation']).toBe(1);
    const projected = await page.evaluate(
      ({ page, provisional, turnList }) =>
        addToClaudeProject(page, [turnList[1]], 'latest exchange', provisional),
      first,
    );
    expect(projected.markdown).toContain('First reply so far');
    expect(projected.markdown).not.toContain('Synthetic question');
    await expect(page.locator('textarea')).toHaveValue('Unsent draft');
    expect(requests).toEqual([root]);

    const checked = await page.evaluate(({ page, provisional, turnList }) => {
      const before = addToClaudeCheckProvisional(page, provisional);
      document.querySelector('main').innerHTML = document.querySelector('main').innerHTML;
      const stale = addToClaudeCheckProvisional(page, provisional);
      const recaptured = addToClaudeCaptureVisible(page);
      return {
        before,
        stale,
        recaptured,
        projection: addToClaudeProject(page, [turnList[1]], 'latest exchange', provisional),
      };
    }, first);
    expect(checked).toEqual({
      before: true,
      stale: false,
      recaptured: true,
      projection: { error: 'The conversation changed.' },
    });
    const newer = await current();
    expect(newer.provisional).not.toBe(first.provisional);
    await page.evaluate(() => history.pushState(null, '', '/c/assigned'));
    expect(
      await page.evaluate(
        ({ page, provisional }) => addToClaudeCheckProvisional(page, provisional),
        newer,
      ),
    ).toBe(false);
    expect(
      await page.evaluate(
        (token) =>
          handoffs.filter(
            (message) => message.kind === 'visible-invalidated' && message.provisional === token,
          ).length,
        newer.provisional,
      ),
    ).toBe(1);
  });
}

test('an unassigned capture needs a recognized chat route and a stable first prompt', async ({
  page,
}) => {
  await open(
    page,
    `<div data-message-author-role="user">Prompt without an identity</div>${answer('Unassigned')}`,
    'https://chatgpt.com/',
  );
  expect(await page.evaluate(() => addToClaudeCaptureVisible(location.href))).toBe(false);
  await page.goto('https://chatgpt.com/share/example');
  await page.evaluate(
    (html) => {
      document.querySelector('main').innerHTML = html;
    },
    `${user}${answer('Shared')}`,
  );
  expect(await page.evaluate(() => addToClaudeCaptureVisible(location.href))).toBe(false);
});

for (const position of ['afterbegin', 'beforeend']) {
  test(`an overlapping second prompt ${position} invalidates the unassigned snapshot`, async ({
    page,
  }) => {
    const root = 'https://chatgpt.com/';
    const { current } = await open(page, `${user}${answer('First')}`, root);
    expect(await page.evaluate(() => addToClaudeCaptureVisible(location.href))).toBe(true);
    const first = await current();
    const result = await page.evaluate(
      ({ position, first }) => {
        document
          .querySelector('main')
          .insertAdjacentHTML(
            position,
            '<div data-message-author-role="user" data-message-id="other">Another prompt</div>',
          );
        return {
          valid: addToClaudeCheckProvisional(first.page, first.provisional),
          captured: addToClaudeCaptureVisible(first.page),
        };
      },
      { position, first },
    );
    expect(result).toEqual({ valid: false, captured: false });
  });
}

test('an explicit visible capture is usable during a reply and leaves the page alone', async ({
  page,
}) => {
  const { current, requests } = await open(
    page,
    `${user}${answer('Draft <strong>reply</strong> as rendered')}
      <button data-testid="stop-button">Stop</button><textarea>Unsent draft</textarea>`,
  );
  await page.waitForTimeout(500);
  expect(await current()).toBeUndefined();

  expect(await page.evaluate((source) => addToClaudeCaptureVisible(source), url)).toBe(true);
  const snapshot = await current();
  expect(snapshot).toMatchObject({
    page: url,
    capture: 'visible',
    verification: 'unverified',
    turns: 2,
  });
  expect(snapshot.checks['visible-reply-streaming']).toBe(1);
  expect(snapshot.markdown).toContain('Draft **reply** as rendered');
  const chosen = await page.evaluate(
    ({ source, turns }) => addToClaudeProject(source, [turns[1]], 'latest exchange'),
    {
      source: url,
      turns: snapshot.turnList,
    },
  );
  expect(chosen.markdown).toContain('Turn 2 of 2 · latest exchange');
  expect(chosen.markdown).not.toContain('Synthetic question');
  await expect(page.locator('textarea')).toHaveValue('Unsent draft');
  expect(requests).toEqual([url]);

  await page.evaluate(async () => {
    document.querySelector('[data-testid="stop-button"]').remove();
    document.querySelector('[data-message-id="a"]').textContent = 'Original answer';
    await fetch('/backend-api/conversations/visible');
  });
  await expect.poll(async () => (await current())?.capture).toBeUndefined();
  await expect.poll(async () => (await current())?.markdown).toContain('Original **answer**');
});

test('an explicit visible capture refuses rows left behind by navigation', async ({ page }) => {
  const { current } = await open(page, `${user}${answer('Outgoing reply')}`);
  await expect.poll(async () => (await current())?.turns).toBe(2);
  const result = await page.evaluate(() => {
    history.pushState(null, '', '/c/incoming');
    return addToClaudeCaptureVisible(location.origin + location.pathname);
  });
  expect(result).toBe(false);
  expect(
    await page.evaluate(() =>
      handoffs.some((item) => item.kind === 'ready' && item.page.endsWith('/incoming')),
    ),
  ).toBe(false);
});

test('the same automatic DOM read keeps a snapshot the user just selected', async ({ page }) => {
  const { current } = await open(page, '');
  const captured = await page.evaluate(
    (html) => {
      document.querySelector('main').innerHTML = html;
      return addToClaudeCaptureVisible(location.origin + location.pathname);
    },
    `${user}${answer('Stable rendered result')}`,
  );
  expect(captured).toBe(true);
  await page.waitForTimeout(600);
  expect(await current()).toMatchObject({ capture: 'visible', verification: 'unverified' });
  expect(await page.evaluate(() => handoffs.filter((item) => item.kind === 'ready').length)).toBe(
    1,
  );
});

test('a hidden panel defers DOM capture until it resumes', async ({ page }) => {
  const { current, requests } = await open(page, `${user}${answer('Before hiding')}`);
  await expect.poll(async () => (await current())?.markdown).toContain('Before hiding');
  await page.evaluate(() => {
    addToClaudeSetPanelVisible(false);
    const answer = document.querySelector('[data-message-id="a"]');
    for (let index = 0; index < 250; index++) answer.textContent = `Hidden change ${index}`;
    document.dispatchEvent(new Event('visibilitychange'));
  });
  await page.waitForTimeout(650);
  expect((await current()).markdown).toContain('Before hiding');
  expect(await page.evaluate(() => handoffs.filter(({ kind }) => kind === 'ready').length)).toBe(1);
  await page.evaluate(() => addToClaudeSetPanelVisible(true));
  await expect.poll(async () => (await current())?.markdown).toContain('Hidden change 249');
  expect(requests).toEqual([url]);
});

test('a reopened page with no conversation response captures visible content, links and a streaming image', async ({
  page,
}) => {
  const { current, requests } = await open(
    page,
    `
    ${user}
    ${answer(`
      <h2>Streaming preview</h2>
      <table><tr><th>Case</th><th>Value</th></tr><tr><td>A</td><td>12</td></tr></table>
      <pre><code class="language-js">const value = 12;</code></pre>
      <a href="/space/synthetic">Open Space file</a>
      <a href="javascript:void(0)">Untrusted link label</a>
      <button data-testid="copy-turn-action-button">Copy</button>
      <details><summary>Description</summary>collapsed material</details>
      ${image}
    `)}
    <div style="display:none">${answer('nonvisible variant')}</div>
    <form><textarea>unsent draft</textarea><button data-testid="stop-button">Stop</button></form>
  `,
  );
  await page.waitForTimeout(500);
  expect(await current()).toBeUndefined();
  const first = await page.evaluate((url) => addToClaudeStartVisibleExport(url), url);
  expect(first.verification).toBe('unverified');
  expect(first.turns).toBe(2);
  expect(first.markdown).toContain('| A | 12 |');
  expect(first.markdown).toContain('~~~js\nconst value = 12;');
  expect(first.markdown).toContain('[Open Space file](<https://chatgpt.com/space/synthetic>)');
  expect(first.markdown).not.toMatch(
    /javascript:|unsent draft|nonvisible variant|collapsed material|Copy|data:image/,
  );
  expect(first.regions).toEqual([expect.objectContaining({ turn: 2, message: 'a', visual: 1 })]);
  expect(
    await page.evaluate(({ url, token }) => addToClaudeFinishVisibleExport(url, token), {
      url,
      token: first.token,
    }),
  ).toEqual(first.regions);
  expect(await current()).toBeUndefined();
  await page.locator('[data-testid="stop-button"]').evaluate((button) => button.remove());
  await page
    .locator('[data-message-id="a"]:visible')
    .evaluate((turn) =>
      turn.insertAdjacentHTML('beforeend', '<p>Output arrived after reopening.</p>'),
    );
  await expect
    .poll(async () => (await current())?.markdown)
    .toContain('Output arrived after reopening.');
  expect((await current()).checks['visible-reply-streaming']).toBeUndefined();
  expect(requests).toEqual([url]);
});

test('network Markdown, visible extras, UI source and uncited search sources all survive together', async ({
  page,
}) => {
  const { current, requests } = await open(
    page,
    user +
      answer('<p>Original <strong>answer</strong></p><section>Rendered card value 27</section>'),
  );
  await expect.poll(async () => (await current())?.verification).toBe('unverified');
  await page.evaluate(async () => (await fetch('/backend-api/conversations/visible')).json());
  await expect.poll(async () => (await current()).markdown).toContain('ChatGPT UI source');
  const { markdown, verification } = await current();
  expect(markdown).toContain('Original **answer** [1]');
  expect(markdown).toContain('### Visible on ChatGPT · unverified');
  expect(markdown).toContain('Rendered card value 27');
  expect(markdown).toContain('{@script const synthetic = true;}');
  expect(markdown).toContain('[Related](<https://example.com/related>)');
  expect(verification).toBe('partial');
  expect(requests).toHaveLength(2);
});

test('a quick SPA route change cannot claim the outgoing DOM; image-only turns still map', async ({
  page,
}) => {
  const { current } = await open(page, '');
  await page.evaluate((html) => {
    document.querySelector('main').innerHTML = html;
    history.pushState(null, '', '/c/next');
  }, answer('outgoing message'));
  await page.waitForTimeout(500);
  expect(await page.evaluate((url) => addToClaudeRetryCapture(url), url)).toBe(false);
  expect(await page.evaluate(() => addToClaudeRetryCapture(location.href))).toBe(false);
  expect(await current()).toBeUndefined();
  await page.locator('main').evaluate((main, html) => {
    main.innerHTML = html;
  }, answer(image));
  await expect.poll(async () => (await current())?.page).toBe('https://chatgpt.com/c/next');
  const next = await current();
  expect(next.markdown).toContain('Visible media');
  expect(next.markdown).not.toContain('outgoing message');
  const exported = await page.evaluate(() => addToClaudeStartVisibleExport(location.href));
  expect(exported.regions).toEqual([expect.objectContaining({ turn: 1, message: 'a' })]);
});

test('a continuously changing reply is compiled only after the stop control disappears', async ({
  page,
}) => {
  const { current } = await open(
    page,
    user + answer('First token') + '<button data-testid="stop-button">Stop</button>',
  );
  await page.evaluate(() => {
    const turn = document.querySelector('[data-message-id="a"]');
    let index = 0;
    window.syntheticStream = setInterval(() => {
      turn.textContent = `Visible token ${++index}`;
    }, 65);
  });
  await page.waitForTimeout(1800);
  expect(await current()).toBeUndefined();
  const premature = await page.evaluate(async () => {
    clearInterval(window.syntheticStream);
    document.querySelector('[data-testid="stop-button"]').remove();
    // The mutation observer has a chance to start the quiet period before the manual read.
    await Promise.resolve();
    return addToClaudeRetryCapture(location.href);
  });
  expect(premature).toBe(false);
  await expect.poll(async () => (await current())?.markdown).toContain('Visible token');
  expect(await page.evaluate(() => handoffs.filter(({ kind }) => kind === 'ready').length)).toBe(1);
});

for (const matchingId of [true, false]) {
  test(`a settled visible reply covers an open transport with a ${matchingId ? 'matching message' : 'stale branch'}`, async ({
    page,
  }) => {
    const { current, requests } = await open(page, user + answer('Previous reply'));
    await page.evaluate(async () => (await fetch('/backend-api/conversations/visible')).json());
    await expect.poll(async () => (await current())?.markdown).toContain('ChatGPT UI source');
    const readyCount = () =>
      page.evaluate(() => handoffs.filter(({ kind }) => kind === 'ready').length);
    // Let the previous conversation's quiet DOM capture settle before starting the next reply.
    await expect.poll(async () => (await current())?.markdown).toContain('Previous reply');
    const before = await readyCount();
    const visibleId = matchingId ? 'a2' : 'displayed-a2';
    let finish;
    const endpoint = 'https://chatgpt.com/backend-api/f/conversation';
    const finalMessage = {
      ...original.messages[1],
      id: 'a2',
      content: { content_type: 'text', parts: ['The **final** answer from the network.'] },
      metadata: {},
    };
    await page.route(endpoint, (route) => {
      requests.push(route.request().url());
      finish = () =>
        route.fulfill({
          contentType: 'text/event-stream',
          body: `event: delta_encoding\ndata: "v1"\n\nevent: delta\ndata: ${JSON.stringify({
            p: '',
            o: 'add',
            v: { conversation_id: 'visible', message: finalMessage },
          })}\n\ndata: [DONE]\n\n`,
        });
    });
    await page.evaluate((visibleId) => {
      const main = document.querySelector('main');
      main.insertAdjacentHTML(
        'beforeend',
        `
      <div data-message-author-role="user" data-message-id="u2">Follow-up</div>
      <div data-message-author-role="assistant" data-message-id="${visibleId}">Pending reply</div>`,
      );
      void fetch('/backend-api/f/conversation', {
        method: 'POST',
        body: JSON.stringify({
          action: 'next',
          conversation_id: 'visible',
          parent_message_id: 'a',
          messages: [
            {
              id: 'u2',
              author: { role: 'user' },
              content: { content_type: 'text', parts: ['Follow-up'] },
            },
          ],
        }),
      }).then((response) => response.text());
    }, visibleId);
    await expect.poll(() => Boolean(finish)).toBe(true);
    await page.waitForTimeout(450);
    expect(await readyCount()).toBe(before);
    const mounted = page.locator(`[data-message-id="${visibleId}"]`);
    await mounted.evaluate((row) => {
      const main = document.querySelector('main');
      document.head.insertAdjacentHTML(
        'beforeend',
        '<style>.reply-ended { display: none }</style>',
      );
      main.insertAdjacentHTML(
        'beforeend',
        '<form><button data-testid="stop-button">Stop</button></form>',
      );
      let token = 0;
      window.syntheticStream = setInterval(() => {
        row.textContent = `The final answer from the network. Mounted widget value ${++token}.`;
      }, 45);
    });
    await page.waitForTimeout(550);
    expect(await readyCount()).toBe(before);

    await page.evaluate(() => {
      clearInterval(window.syntheticStream);
      document
        .querySelector('[data-testid="stop-button"]')
        .closest('form')
        .classList.add('reply-ended');
    });
    await expect
      .poll(async () => (await current())?.checks['visible-final-response-pending'])
      .toBe(1);
    const fallback = await current();
    expect(fallback.verification).toBe('unverified');
    expect(fallback.markdown).toContain('Mounted widget value');
    expect(fallback.markdown).toContain('ChatGPT UI source');
    expect(await readyCount()).toBe(before + 1);

    await finish();
    await expect
      .poll(async () => (await current())?.markdown)
      .toContain('The **final** answer from the network.');
    expect((await current()).checks['visible-final-response-pending']).toBeUndefined();
    expect((await current()).markdown).toContain('ChatGPT UI source');
    await page.waitForTimeout(550);
    expect((await current()).markdown).toContain('The **final** answer from the network.');
    expect((await current()).markdown.includes('Mounted widget value')).toBe(matchingId);
    expect(await readyCount()).toBe(before + 2);

    expect(await page.evaluate((url) => addToClaudeRetryCapture(url), url)).toBe(true);
    expect(await readyCount()).toBe(before + 3);
    expect((await current()).markdown).toContain('The **final** answer from the network.');
    expect((await current()).markdown.includes('Mounted widget value')).toBe(matchingId);

    const conversationEndpoint = 'https://chatgpt.com/backend-api/conversations/visible';
    await page.route(conversationEndpoint, (route) => {
      requests.push(route.request().url());
      return route.fulfill({
        json: {
          ...original,
          current_node: 'a2',
          messages: [
            ...original.messages,
            {
              ...original.messages[0],
              id: 'u2',
              content: { content_type: 'text', parts: ['Follow-up'] },
            },
            finalMessage,
          ],
        },
      });
    });
    await page.evaluate(async (endpoint) => (await fetch(endpoint)).json(), conversationEndpoint);
    await expect
      .poll(async () => (await current())?.markdown)
      .toContain('source: response.mapping');
    expect((await current()).markdown).toContain('The **final** answer from the network.');
    expect((await current()).markdown.includes('Mounted widget value')).toBe(matchingId);

    await mounted.evaluate((row) => {
      row.setAttribute('data-message-id', 'a3');
      row.textContent = 'Another visible branch';
    });
    await expect.poll(async () => (await current())?.markdown).toContain('Another visible branch');
    expect((await current()).verification).toBe('unverified');
    expect(requests).toEqual([url, conversationEndpoint, endpoint, conversationEndpoint]);
  });
}

test('back navigation does not publish the outgoing view under the restored route', async ({
  page,
}) => {
  const { current } = await open(page, '');
  await page.evaluate((html) => {
    history.pushState(null, '', '/c/next');
    document.querySelector('main').innerHTML = html;
    history.back();
  }, answer('outgoing view on Next'));
  await expect(page).toHaveURL(url);
  await page.waitForTimeout(500);
  expect(await current()).toBeUndefined();
  await page.locator('main').evaluate((main, html) => {
    main.innerHTML = html;
  }, answer('Restored visible'));
  await expect.poll(async () => (await current())?.markdown).toContain('Restored visible');
});

test('restoring the mounted document republishes its capture without a request', async ({
  page,
}) => {
  const { current, requests } = await open(page, user + answer('Still mounted'));
  await expect.poll(async () => (await current())?.markdown).toContain('Still mounted');
  await page.evaluate(() => {
    dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true }));
    dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
  });
  await expect
    .poll(() => page.evaluate(() => handoffs.filter(({ kind }) => kind === 'ready').length))
    .toBe(2);
  expect(requests).toEqual([url]);
});
