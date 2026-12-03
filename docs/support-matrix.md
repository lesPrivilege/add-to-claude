# Support matrix

## Retry Capture

`npm test` passed 152 checks, `npm run test:browser` passed 22 in headless Chromium, and `npm run test:native` passed 128 delivery, 92 WKWebView, 77 bar and 65 Accessibility checks. A synthetic WKWebView fixture recovered through the button once the reply settled and preserved the draft. Chromium checked that retry issued no extra requests and preserved the final network branch and conversation identity.

An independent review found that retry could read a reply before its final render settled. Retry now observes the same quiet period as automatic capture. The eight capture tests in Chromium and the 92 WKWebView checks passed again after this change. The unavailable bar was checked in light and dark AppKit renders. A signed-in retry remains unverified.

## Selected files and quieter hand-offs

The development build passed 152 unit tests, 22 headless Chromium tests, and the native suites with 128 delivery, 82 WKWebView, 77 bar and 65 Accessibility checks. The WebKit fixture downloads different same-name files from synthetic ChatGPT and Space routes, rejects a stale selection, releases a pending link request on navigation and includes only the chosen file. It also checks changed files, the size limit and reserved download paths. Unit fixtures cover exact text deduplication, folded messages and nested code fences.

The downloaded-files popover was rendered in light and dark AppKit fixtures with empty and scrolling lists. The independent review checked selection, exact file matching, source validation and route changes during a synthetic WebKit download. The local preview passed strict signature verification. A signed-in Space download and external-browser hand-off remain unverified.

## ChatGPT capture follow-up (2026-11-30)

The performance comparison uses the working tree at the start of this follow-up as the baseline. It ran on the local Mac with synthetic content only.

| Measurement                                                     |   Before |    After |
| --------------------------------------------------------------- | -------: | -------: |
| Headless Chromium, synthetic SSE EOF to bridge `ready`          | 214.3 ms | 178.1 ms |
| Node, terminal merge, JSON serialization, import and projection | 151.3 ms | 131.1 ms |
| Node, terminal merge of 300 reply messages                      |  36.9 ms |   6.6 ms |

The conversation contained 2,400 prior turns, about 3.9 MB of response JSON and 30 attachment references. Chromium timed the injected scripts and stopped at the bridge's message handler, with a synthetic stream and no mounted message rows. The Node timings cover the named operations. Medians use 12 timed Chromium runs and 20 timed Node runs per version after warm-up. The compared outputs matched by digest.

The final runs passed `npm test` (147), `npm run test:browser` (22 in headless Chromium) and `npm run test:native` (128 delivery, 56 WKWebView, 77 bar and 65 Accessibility checks). The local preview passed strict signature verification with the `add-to-claude Local` identity and CDHash `35d0a23b4a40bce499498512cd8f5c76dfea7312`.

Independent review reproduced and rechecked the stale-branch and matched-widget cases, including a site refetch, and the stop control hidden by a composer wrapper class. Comparison with the baseline covered the bridge fixture and 80 synthetic projection variants with Unicode previews and attachment line references. AppKit renders at 360 and 480 pt in light and dark showed readable Partial and Unverified labels and unobstructed Preview, Copy and Save controls. VoiceOver and tooltip interaction remain unverified.

### Signed-in preview run

The owner's visual check on the signed preview completed one real reply naturally. The bar first showed the previous capture while the reply ran. It then displayed **Conversation unavailable** while ChatGPT still showed **Stop**. About 49 seconds later the bar returned through **Waiting** to a usable capture of four turns and two file references. The logged Waiting-to-Ready transition was about 0.72 seconds. The exact end of generation was not timestamped, so that interval cannot establish end-to-ready latency.

At approximately 100 ms sampling intervals, the app peaked at 49.6 MiB and its WebKit Web Content process at 1,778.3 MiB of physical footprint, from the start of the reply status through recovery. Across the broader window that included opening the conversation, the app's peak was 122.0 MiB. These figures exclude WebKit's GPU and networking processes.

The owner accepted the visual result for the prerelease and ended the run. Separate live checks for manual Stop, reload, reopening, full content comparison and Space download remain open.

### 0.8.1 prerelease

| Area                     | Evidence                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Final build 17           | Clean `npm ci`, 148 unit checks, 22 headless Chromium checks, 128 delivery checks, 56 WKWebView checks, 77 bar checks and 65 Accessibility checks on synthetic windows. Prettier passed.                                                                                                                                                                                   |
| Diagnostics              | Independent review reproduced and rechecked redaction of arbitrary keys and values. GET and streamed POST both produce allowlisted structure and unknown-field counts.                                                                                                                                                                                                     |
| Installation and signing | Replaced and launched `/Applications/Add to Claude.app` with 0.8.1 build 17. Strict code signature verification passed using `add-to-claude Local`, CDHash `97a08dfbf3c4af7d1ce55d522447596979e415c6`. Gatekeeper rejected the local certificate as expected for this prerelease.                                                                                          |
| Real update              | A retained 0.8.0 build 16 checked the official GitHub feed on schedule and downloaded the GitHub Release archive. Sparkle reported a valid EdDSA signature. After normal quit, Sparkle installed 0.8.1 build 17. The installed code hash matched the verified archive, the app relaunched from Applications, and macOS reported Accessibility allowed for the new process. |
| Post-update UI           | The menu-driven check and ChatGPT login after the upgrade could not be independently confirmed because the native UI inspection timed out. The signed-in preview result is recorded above.                                                                                                                                                                                 |

## ChatGPT capture preview (2026-11-27)

This working-tree preview was built and signature-checked on the local Mac. Its automated fixtures contain synthetic conversation content.

| Area                                   | Evidence                                                                                                                                                                                                                                                                                                                                   |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Unit checks                            | `npm test`, 147 passed. Includes original UI source, citation coverage and interrupted SSE and socket prefixes.                                                                                                                                                                                                                            |
| Browser                                | `npm run test:browser`, 20 passed with the locally available headless Chromium. A continuously updated reply published zero intermediate hand-offs and exactly one after stopping. Navigation, cached document restoration, visible sources, image mapping and no added traffic were exercised.                                            |
| Native                                 | `npm run test:native`, 128 delivery, 56 WebKit, 77 bar and 65 Accessibility checks passed on the final run. WebKit wrote and hashed a synthetic attachment, and exported rendered canvas pixels linked to their turn. An earlier Accessibility run failed the chosen-window focus case. It passed on an isolated retry and the final run.  |
| Independent review                     | Reviewed security and behavior. Reproduced stale-route and CSS-hidden content cases and verified fixes. In a real WKWebView fixture, two distinct canvas crops matched their Markdown links. Reviewed the camera and verification label in light and dark at 360 and 480 pt.                                                               |
| Local app                              | Built and verified with the `add-to-claude Local` signature.                                                                                                                                                                                                                                                                               |
| Signed-in ChatGPT, Space and profiling | **Blocked**. The signed preview opened its composer. Native UI inspection then repeatedly timed out before a long conversation could be selected and a reply started. Per-turn Copy, Sources, smart UI, image mapping and loaded reply performance remain unverified. See the [release checklist](release-checklist.md#on-the-owners-mac). |

The live attempt used the locally signed preview with CDHash `9f7657d457e636ee718c5926f6ed01908cd85af2`. A 29.94-second idle baseline sampled WebKit WebContent at about 250 ms intervals. Mean CPU was 0.10% of one logical core, the highest interval was 1.24%, and sampled physical footprint peaked at 525.0 MiB. The app logged no reply or ready transition during the attempt. This baseline does not measure a live reply or establish a reason to change architecture.

Evidence for Add to Claude 0.8.0 (build 16, tag `v0.8.0`, released 2026-10-18 as a pre-release; its update feed `appcast.xml` is on `main`) is in its [release notes](release/0.8.0.md#review-and-checks) and the table below. The browser suite was not run for it.

Evidence for Add to Claude 0.7.0 (build 15, tag `v0.7.0`) is in its [release notes](release/0.7.0.md#review-and-checks): `npm test` 131/131, delivery log 128, WebKit 45, bar logic 63, Accessibility 54 (owner's terminal), browser 14/14 on `9d1cfab` (observer unchanged since `v0.6.1`), and the owner's terminal runs below. Evidence for 0.6.1 follows; everything after it is unchanged unless those pages say otherwise.

Evidence for Add to Claude 0.6.1 (build 14, tag `v0.6.1`) is in its [release notes](release/0.6.1.md#review-and-checks).

### 0.8.0: updates, replies, composer choice, reopening (2026-10-18)

| Area                                                                                                                                  | Result                                                                                                                                                                                                                                                                                                        |
| ------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Page observer: socket hand-off waits for its answer, inactivity timeout, renewal from a replay, identical refetches, refetch failures | Synthetic: `npm test` 142/142                                                                                                                                                                                                                                                                                 |
| Bar logic: kept result during a reply, identical and failed refetches, line count                                                     | Synthetic: 77 checks                                                                                                                                                                                                                                                                                          |
| Delivery log and scope, WebKit                                                                                                        | Synthetic: 128 and 45                                                                                                                                                                                                                                                                                         |
| Accessibility suite, with the new cases (focus on a button, paste-only app focusing its box, another window focused)                  | Synthetic: 65, owner's terminal (2026-10-18); a first run failed the code-editor case (the Add no longer re-checked the box), fixed                                                                                                                                                                           |
| Browser suite                                                                                                                         | **Not run**: the owner's call for this preview (2026-10-18), feedback from use first                                                                                                                                                                                                                          |
| Sparkle: signed build, Check for Updates, an update from this build to a throwaway next build (release checklist)                     | Owner (2026-10-18): signed build and **Check for Updates** with no feed; then build 16 at `fc3dac6` updated to a staged build 17 (`scripts/stage-update.sh`) over a localhost feed: scheduled check found and downloaded it with no Sparkle window, header **Relaunch to Update**, relaunched into 17. Passed |
| Real ChatGPT: a long reply over the socket, reopening the panel mid-reply, a reply while adding, waking from sleep                    | Owner, test build 0.8.0 (16) from the working tree after `5bb08f2` (2026-10-18): passed                                                                                                                                                                                                                       |
| Composer choice in Claude for Mac: choose the window without clicking its box; focus on its conversation; a renamed window            | Owner, test build 0.8.0 (16) from the working tree after `5bb08f2` (2026-10-18): passed                                                                                                                                                                                                                       |
| Dark appearance of the bar, turn picker and Settings                                                                                  | Rendered: all snapshots clean; on screen: Owner, test build 0.8.0 (16) from the working tree after `5bb08f2` (2026-10-18): passed                                                                                                                                                                             |
| Bar notes block: scope line and status share one fixed height; the scope line hides under a question                                  | Rendered: snapshots light and dark; on screen: the owner's test builds (2026-10-18), passed                                                                                                                                                                                                                   |
| Bare `sandbox:` paths in Chinese prose and placeholder paths (`sandbox:/mnt/data/...`)                                                | Synthetic: `tests/export-files.test.js`; the owner's report on the 01:26 build; fix on screen **not run**                                                                                                                                                                                                     |
| Update button in the panel header: Update, Downloading…, Relaunch to Update; menu check off while downloading                         | Rendered: snapshots light and dark. Owner, staged update (2026-10-18): **Relaunch to Update** shown and relaunched into 17; **Downloading…** too brief to see; the menu check while downloading not observed                                                                                                  |

### 0.7.0: terminals and turn picker (2026-10-17)

| Area                                                                                              | Result                                                                                                                                                               |
| ------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Bar logic: the terminal's one-line mention, terminal apps, hand-off files, turn-list drags        | Synthetic: 63 checks (`tests/native/BarTests.swift`)                                                                                                                 |
| Automatic delivery into a Terminal tab (Apple Events, then its Paste menu item in the background) | Owner, on the first build (`48ca545`): tabs listed after the Automation prompt, but the line did not land; the copied line pasted by hand worked. Path removed after |
| Add to a terminal window: file written, line copied, window brought forward, pasted by hand       | Owner, on `960ffe3` (2026-10-17): the pasted line worked                                                                                                             |
| Delivery log and scope, WebKit                                                                    | Synthetic: 128 and 45                                                                                                                                                |
| Accessibility suite                                                                               | Synthetic: 54, run from the owner's terminal at `5984c4f` (2026-10-17); `native/Composer.swift` unchanged since                                                      |

### 0.6.1 on the owner's Mac (installed release build, 2026-10-17)

| Area                                                                                                                                 | Result                                                                                                                                     |
| ------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------ |
| Installed `/Applications/Add to Claude.app`, byte-identical to the published `add-to-claude-0.6.1.zip`                               | Owner                                                                                                                                      |
| A note before a tool call and the answer after it arrive as one turn, the source comment listing both messages                       | Owner: two exchanges in one conversation                                                                                                   |
| Resolved citations read `[n]` in place, matching the turn's numbered References                                                      | Owner: `[1]`–`[3]` in one answer                                                                                                           |
| Citations with no matching source read `[?]` in place; that answer has no References, and the top notice names it                    | Owner                                                                                                                                      |
| Laid-out cards (layer cards, a concept card, a four-stage flow, a project card) read flush left in reading order, with no code block | Owner. A stage flow's arrows are not drawn, by the owner's rule. Some cards leave two blank lines instead of one; Markdown renders one gap |
| Saved files reused after a relaunch                                                                                                  | **Not run**: hard to exercise by hand; left for verification in a community PR (logic covered by the delivery-log suite)                   |

Evidence for Add to Claude 0.6.0 (build 12, tag `v0.6.0`), a private technical beta, on the owner's Mac: macOS 27.0.1 (arm64), macOS SDK 26.5, Swift 6.3.3, Node 25.9.0, Google Chrome 155. The release code is the code of 0.6.0-rc.7; `v0.6.0` adds only documentation. The per-candidate records are in [archive/release-0.6.0/](archive/release-0.6.0/0.6.0-rc.3.md).

Three kinds of evidence, kept apart:

- **Owner** — the owner did it with a real ChatGPT account and real apps.
- **Synthetic** — automated, against synthetic pages, fixtures and app windows only. It shows the code does what it says, not that ChatGPT or Claude behave the same way.
- **Not run** — no recorded result. Not a failure, and not a pass.

Nothing here certifies a client that was not tried.

## Automated (synthetic)

| Suite                                           | Result at the release code                                                                                                                     |
| ----------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------- |
| `npm test`                                      | 116/116 (rc.7; run again on `v0.6.0`: 116/116)                                                                                                 |
| `npm run test:browser`: page observer in Chrome | 14/14 (rc.7)                                                                                                                                   |
| `npm run test:native`, delivery log and scope   | 111 (rc.7)                                                                                                                                     |
| `npm run test:native`, WebKit: real `WKWebView` | 34 (rc.7)                                                                                                                                      |
| `npm run test:native`, Accessibility: real AX   | 54, run from the owner's terminal on rc.2; carried over, since `native/Composer.swift` is unchanged since rc.2                                 |
| `npx prettier --check .`                        | Passes                                                                                                                                         |
| Published archive `add-to-claude-0.6.0.zip`     | arm64, build 12, signed with "add-to-claude Local" (no team, no hardened runtime); `codesign --verify --strict` passes on the unpacked archive |
| Gatekeeper (`spctl -a`)                         | Rejected, as expected: not Developer ID signed, not notarized                                                                                  |

## On the owner's Mac

| Area                                                                                                                 | Result                                                                                                                                |
| -------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| Sign in to ChatGPT in the panel, stay signed in across restarts, send messages                                       | Owner                                                                                                                                 |
| Panel under the menu-bar icon; hiding and showing keep the page and a streaming reply                                | Owner                                                                                                                                 |
| Long paged conversations load completely and in order; reasoning and tool entries hidden                             | Owner                                                                                                                                 |
| Preview, Copy and Save give the hand-off format with original Markdown and references                                | Owner                                                                                                                                 |
| Add into an empty Claude prompt, without activating Claude or sending (E04)                                          | Owner                                                                                                                                 |
| Files on Add: PDF, text, images and two same-name generated files (dogfooding corpus on rc.6, fixes checked on rc.7) | Owner: each file downloaded once, same-name files kept apart, every SHA-256 matched its line, no account id in file names or the text |
| Quoted instructions in a conversation arrive as material; the corpus's start and end markers arrive                  | Owner (rc.6)                                                                                                                          |
| Incremental New into a Claude Code session in Claude for Mac                                                         | Owner: "Turns 5–6 of 6 · new since last add" (rc.1 era), "Turns 13–14 of 14 · new since last add" (rc.7)                              |
| Claude for Mac exposes the conversation id of a Claude Code session (`claude.ai/epitaxy/local_<uuid>`)               | Owner                                                                                                                                 |
| Close or change the Claude target window between choosing it and Add (E16)                                           | Owner (rc.7): the target follows whichever session window is open; recorded as observed                                               |
| A reply in progress keeps the last result usable (0.8.0; before, Add was off); the finished reply is read passively  | Owner                                                                                                                                 |
| Delivery log on disk holds no message text and no account id; diagnostics hold counts only                           | Owner (rc.7: 0 account-id matches in the log)                                                                                         |
| Accessibility grant kept across an update signed with the same certificate; About shows the version and signature    | Owner (rc.3)                                                                                                                          |
| Menu-bar mark in light and dark menu bars; Settings at 480 × 560                                                     | Owner (rc.4)                                                                                                                          |
| Accessibility revoked mid-session, then granted again (E09)                                                          | **Not run.** The owner's decision: regress on real use after the release                                                              |
| Network lost during a file download, then Add again (E10)                                                            | **Not run.** The owner's decision: regress on real use after the release                                                              |
| Add into a non-empty Claude draft (E05) and into a second app such as TextEdit (E06)                                 | **Not run** (no recorded result)                                                                                                      |
| Add the same scope twice (E07); Choose turns… with a gap; two Claude chats in one window                             | **Not run** (logic covered by the synthetic delivery-log suite)                                                                       |
| A plain Claude chat (`claude.ai/chat/<uuid>`) exposing its id; switching conversations inside one window             | **Not run**                                                                                                                           |
| "Could not confirm" after a reformatting paste, then It's There / It's Not                                           | **Not run** (logic tested only)                                                                                                       |
| Continue in this conversation / Stop continuing for a window without an id                                           | **Not run** (logic tested only)                                                                                                       |
| Settings opening in the panel's place and returning to it (rc.6 behaviour)                                           | **Not run** as a separate check (the rc.6 change answers the owner's rc.5 report)                                                     |
| Global shortcut, open at login, Esc, ⌘W, ⌘R, sign out (E01, E11)                                                     | **Not run**                                                                                                                           |
| Dark appearance and VoiceOver over the bar, Files popover, turn picker and Settings (E12)                            | **Not run**                                                                                                                           |
| Clear and Reload keeps the sign-in; Clear History; files folder (E13)                                                | **Not run**                                                                                                                           |
| Endurance: long sessions, many show/hide and Adds, sleep and wake, peak memory (E15)                                 | **Not run**                                                                                                                           |
| Developer ID signing, notarization, Gatekeeper launch without Open Anyway                                            | **Not done**: needs a paid Apple Developer account; required before a public release                                                  |

## Known and accepted for 0.6.0

- A scripted widget's lines that mix text with bound values (`**{c.id} · {c.title}**`) still come through; the "widgets not included" content check flags the turn.
- A long paste that ChatGPT turned into an unnamed attachment is listed as "…" and not downloaded.

## Reviews

- A ChatGPT review of `c2cd2d3` (F01–F07) and two independent Opus reviews; every finding was adjudicated and fixed or declined with a reason in [archive/release-0.6.0/0.6.0-rc.2.md](archive/release-0.6.0/0.6.0-rc.2.md).
- An earlier independent Opus review of the 0.5.0 → 0.6.0 work found nine defects (downloads, same-name files, file names, ⌘W); all were fixed with tests in `c1fb33c`.

Whether reading ChatGPT's own page data and requesting file links through its session fits the applicable terms is the user's to check. The owner accepted that risk for this beta; these tests do not settle it.
