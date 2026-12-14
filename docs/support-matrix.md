# Support matrix

## 0.9.1 RC 1

Local owner-validation build on Apple silicon, macOS 27.2.1. The candidate is build 19 with bundle ID `io.lesprivilege.add-to-claude`.

### Automated and synthetic checks

| Area               | Result                                                                                                                                                                                                                                                                                                                                                                                              |
| ------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Toolchain          | Clean `npm ci` on Node.js 25.9.0, Swift 6.4.2 and installed Chrome 159. Repository invariants and Prettier passed. The production npm dependency tree was empty.                                                                                                                                                                                                                                    |
| `npm run check`    | 169 Node tests, 31 Chrome tests, 140 delivery and scope checks, 135 real WKWebView checks and 123 AppKit bar checks.                                                                                                                                                                                                                                                                                |
| Regressions        | Synthetic paging crosses the former 8 MiB cache cutoff and retains the source URL. Returning to a streamed capture retains its history for the next reply. A hidden panel defers DOM compilation until it resumes. Explicit visible capture still reads current content and provisional captures are revoked when the first prompt changes.                                                         |
| Idle unload        | The WKWebView fixture exercised wake on demand, text and attachment-only drafts, a reply visible only in the DOM, invalidation of an in-flight sleep check after show/hide, and successful unload with an empty composer.                                                                                                                                                                           |
| Independent review | Security, behavior and rendered UI were reviewed separately. Addressed draft loss, stale view callbacks, dropped pagination, POST restore, hand-off cleanup races, and installer rollback. The AppKit review covered light and dark snapshots. Settings showed both Active and Sleeping states without a memory claim. Compact bar helper text can still truncate while its actions remain visible. |

The synthetic Node benchmark compares the candidate with `v0.9.0`. In one warmed run, complete projection of 5,000 turns took 20.70 → 18.21 ms and preparation of the latest six turns took 1.88 → 1.33 ms. The 2,400-turn bridge case took 102.57 → 99.97 ms. All seven output digests matched. The markup-only case was essentially flat at 5.76 → 5.93 ms. These are medians of nine samples per scenario.

A separate headless Chrome run cycled through 120 unique synthetic conversations of 240 turns, alternating the panel's visible and hidden state. After explicit garbage collection, the V8 heap was 5.66, 5.67 and 5.67 MiB at cycles 20, 60 and 120. From the fixture's GET initiation to bridge readiness, p50 was 13.8 ms and p95 was 16.7 ms. The run excludes authenticated site code, WKWebView process footprint, and system sleep.

### Real-machine build evidence

The arm64 application was built and signed locally with `add-to-claude Local`. Deep, strict signature verification passed after extracting the ZIP. Gatekeeper rejected the unnotarized local certificate. The candidate came from the working tree and has no release tag. The installed-app replacement path was syntax-checked only.

- Archive SHA-256 `a56ae2372c05c670d6c2b257ab0b301e822ceb024d96490070795f500aeea689`
- Code directory hash `dff1d2ba0ea17cb86d819fc1fa65941a3e476dd3`

### Published update

The [0.9.1 technical prerelease](https://github.com/lesPrivilege/add-to-claude/releases/tag/v0.9.1) carries build 19. The archive matched the file served by GitHub before the signed Sparkle feed was published. The installed 0.9.0 build 18 on this Mac showed **Downloading…**, then **Relaunch to Update**. It relaunched from `/Applications` as 0.9.1 build 19. The installed bundle passed deep, strict signature verification and its code directory hash matched the published build. The release ZIP SHA-256 is `46d578f04df62870a6a1172d28eaf0daebded987f1e732344b1e1383aa7894bd`.

### Checks awaiting a result

- Native Accessibility checks reported NOT RUN because the runner lacked permission. No managed browser policy was changed.
- Signed-in ChatGPT acceptance, real external composers, system sleep and wake, VoiceOver and authenticated WebKit memory and response-end latency await the owner's run.
- Accessibility grant retention and real composer delivery after the upgrade were not separately tested.
- Public distribution requires Developer ID signing, hardened runtime, notarization and a passing Gatekeeper launch.

## 0.9.0 prerelease

The owner approved a locally signed technical prerelease for manual installation. Signed-in ChatGPT acceptance and upgrading the installed previous version through Sparkle were not run. At the time, the production update feed still offered 0.8.1.

| Area                | Evidence                                                                                                                                                                                                                                                                                                                             |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Clean toolchain     | An exported copy of the release source used the `.nvmrc` pin, Node.js 24.19.0, with npm 11.17.0. The official Node archive passed its SHA-256 check. `npm ci` used an empty project-specific cache, the formatting check passed, and the production dependency tree was empty.                                                       |
| Unit and browser    | 160 unit checks and 30 Chromium checks passed. Playwright installed its pinned Chromium Headless Shell 141.0.7390.37 in a separate cache. The fixtures cover temporary first chats, provisional invalidation, capture during a reply and incomplete paged history.                                                                   |
| Native              | 140 delivery and scope, 114 WKWebView, 119 AppKit bar, and 82 Accessibility checks passed. The tests exercise Copy Latest without Accessibility, clipboard ownership while projecting, existing-file hand-off, exact draft readback and refusal to replace a foreign symbolic link. Accessibility ran against synthetic app windows. |
| Independent review  | Reviewed security, functionality and light and dark AppKit renders. Reproduced and rechecked pagination completeness, provisional source replacement, and symbolic-link handling.                                                                                                                                                    |
| Archive and signing | Build 18, arm64, bundle `io.lesprivilege.add-to-claude`, signed with `add-to-claude Local`. Deep, strict signature verification passed again after extracting the ZIP. The app CDHash was `f84d61418a1e52708efc0c018bc651735ffcd3e8`. Gatekeeper rejected the unnotarized build as expected for this local certificate.              |

The test inputs were synthetic. The controlled attachment-delay run took 15 ms from bypass to confirmed readback and 3,096 ms with the delayed callback. The 5,000-turn synthetic clipboard fixture yielded 416 bytes for Latest exchange and 645,395 bytes for the full hand-off. See the workflows and prior measurements below.

## Continue while files download (2026-12-03)

**Add with Existing Files** becomes available after an Add starts waiting for attachments. It uses saved copies and retains pending attachments as references. Already requested downloads can finish separately. Their callbacks cannot write to the draft a second time or take over the Add status.

The macOS Accessibility fixture used the AppKit bar and two synthetic windows with the same title. From the attachment-wait state to confirmed readback, three local runs took **4–11 ms** when using existing files and **3,115–3,121 ms** when the fixture supplied a callback after a deliberately injected 3-second delay. Both paths wrote the same context to the selected draft, preserved its existing text, left the other draft alone, and recorded one confirmed receipt. The timings isolate bypassing the attachment wait. They exclude the initial capture and target lookup and don't measure a real download.

The bar tests covered abandoning an attachment wait on source change or Accessibility revocation and preserving the continue action when another task reports completion. An Accessibility test also moved focus after the editor was prepared and checked both drafts stayed untouched. Initial target discovery now runs off the main thread. The final write still checks source, destination and focus.

- `npm test` passed 159, headless Chromium passed 25, and native checks passed 140 delivery, 100 WKWebView, 113 bar and 82 Accessibility.
- Independent review inspected the attachment callback race and the 380 pt light and dark renders. The local app passed deep, strict signature verification with `add-to-claude Local`.
- Actual ChatGPT attachment latency, real external editors and VoiceOver were not exercised.

## Visible capture and flexible hand-off (2026-12-03)

- **Capture.** A user can prepare visible text while a reply is running. Chromium checked that the capture is unverified, leaves the draft and network alone, rejects rows carried over during navigation, stays current when the same DOM result arrives later, and gives way to a new network result. WKWebView exercised the bar action and verified the captured text and unsent draft.
- **Hand-off.** Native fixtures checked that Latest exchange includes the newest prompt and following assistant turns, preserves the unadded earlier turns, and still asks before repeating the same hand-off. The AppKit menu check exercised the one-time file option and its reset on target changes. A live hand-off using the option has yet to be checked.
- **Verification.** `npm test` passed 159 checks and `npm run test:browser` passed 25 in headless Chromium. `npm run test:native` passed 140 delivery, 100 WKWebView, 107 bar and 65 Accessibility checks against synthetic app windows. The development app passed deep, strict signature verification with `add-to-claude Local`. Independent review reproduced and rechecked the identical automatic capture and target-change cases, and examined six light and dark AppKit renders at 380 and 480 pt.

The optimized Swift scope benchmark uses synthetic turns and a previous full delivery receipt. Results are medians of 21 queries after three warm-ups, compared with the start of this pass. A cached query covers the same capture, destination and receipt log. It measures scope analysis only.

| Scope analysis                               |   Before |    After |
| -------------------------------------------- | -------: | -------: |
| Fresh query for 5,000 turns                  | 53.55 ms |  2.43 ms |
| Repeat query for the same 5,000-turn capture | 52.45 ms | <0.01 ms |

The Node bridge benchmark compares the initial long-conversation worktree with this pass, including the preceding compiler cleanup. Response processing through `ready` and diagnostics on 2,400 synthetic turns took 179.46 ms before and 103.09 ms after, with matching Markdown and diagnostics digests. The compared digests exclude the new turn-index metadata, which has its own bridge and native fixtures. Run `node scripts/benchmark-handoff.js /path/to/baseline` for the JavaScript comparison. For the Swift comparison, compile `scripts/benchmark-scope.swift` with each version of `native/Delivery.swift` and `native/Composer.swift` using `swiftc -O -parse-as-library`, adding `-D REUSE_SCOPE_CACHE` for the cached version.

The synthetic results establish no end-to-end improvement for a signed-in session or external composer. Live downloads, VoiceOver and a real-account capture followed by delivery remain open.

## Long-conversation hand-off (2026-12-03)

The Node benchmark uses synthetic content on the local Mac. Each row is the median of nine timed runs after three warm-ups. All five output SHA-256 digests matched the baseline at `5865e88`. Run `node scripts/benchmark-handoff.js /path/to/baseline` from this checkout.

| Measurement                                                         |      Before |    After | Speedup |
| ------------------------------------------------------------------- | ----------: | -------: | ------: |
| Select a subset of 5,000 turns with 5,000 content checks            | 1,086.83 ms |  2.34 ms | 465.25× |
| Build the complete hand-off payload for the same subset             | 1,160.44 ms |  6.46 ms | 179.67× |
| Build the hand-off for the newest six of 5,000 turns without checks |     2.04 ms |  1.96 ms |   1.04× |
| Project a complete 5,000-turn conversation without checks           |    23.21 ms | 20.78 ms |   1.12× |
| Read a synthetic document containing 12,000 unclosed SVG examples   |   683.77 ms |  5.92 ms | 115.48× |

`npm test` passed 157 tests. `npm run test:browser` passed 22 with local headless Chromium. `npm run test:native` passed 129 delivery, 96 WKWebView, 105 bar and 65 Accessibility checks against synthetic windows. The native regression cases cover changed files, reentrant download batches, bridge duplication and a stale Add Again confirmation.

Independent review exercised 500 deterministic baseline comparisons for scope and markup, reproduced and checked the fixes for a large SVG, a same-name symlink and bounded Accessibility traversal, and inspected light and dark AppKit renders at 380 and 480 pt. The rendered bar kept the counts, scope and actions readable and removed an obsolete repeat confirmation when the source changed.

The local development build was signed with `add-to-claude Local` and passed deep, strict signature verification. The signed-in ChatGPT flow, real external composers and terminals, VoiceOver, and end-to-end latency and memory on live data were not run. Production source size and the remaining design work are recorded in the [architecture review](architecture-review.md).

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
