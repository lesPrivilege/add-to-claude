# Release checklist

How to cut a release candidate and a release, drawn from how 0.6.0 was made. Replace `X.Y.Z`, `N` (the candidate) and `B` (the build number) throughout. Record what ran, what did not, and what the owner saw, separately, in [support-matrix.md](support-matrix.md).

## Gates

A release goes out only when each line is checked or carries an explicit owner decision.

- [ ] `npm test`, `npm run test:browser` and `npm run test:native` pass on the release code. The Accessibility half of `test:native` reports NOT RUN unless the terminal has Accessibility; run it from one that does (the owner's terminal) whenever `native/Composer.swift` changed since the last run.
- [ ] `npx prettier --check .` passes.
- [ ] An independent review of everything since the last release, covering security, behaviour and the rendered UI. Each finding is fixed with a test or declined with a reason.
- [ ] The owner's run on the candidate build with a real ChatGPT account (see [On the owner's Mac](#on-the-owners-mac)). Lines that are not run are recorded as not run, with the reason.
- [ ] No runtime npm dependency; no telemetry, history archive or credential collection; the delivery log and diagnostics hold no message text. The page's session token stays in the page.
- [ ] The terms statement in the README and the release notes still says what the app reads and through which session.
- [ ] Signing: the build is signed with the stable identity, so an update keeps the Accessibility grant. **A public release** also needs Developer ID signing, hardened runtime, notarization and a Gatekeeper launch without Open Anyway; until then a release is a private technical beta marked as a pre-release.
- [ ] Updates: `native/Info.plist` carries the project's `SUPublicEDKey` (the build refuses without one) and a build number above the last release's. The previous release, installed, finds and installs this one through **Check for Updates…** (from 0.8.0 on). For a release that changes the updater (0.8.0 first of all), also prove it can update _away_: install the candidate, make a throwaway next build (B+1) signed the same way and a feed for it with `bash scripts/stage-update.sh "/absolute/candidate.app"`, serve `dist/staging` from `localhost` as it prints, point the candidate at it with `defaults write io.lesprivilege.add-to-claude SUFeedURL http://localhost:8000/appcast.xml`, check for updates, quit, and see B+1 open with the Accessibility grant kept. Once more with the header: leave automatic install on, let a scheduled check find B+1 (quit, `defaults write io.lesprivilege.add-to-claude SULastCheckTime -date '2020-01-01 00:00:00 +0000'`, open), see **Downloading…** then **Relaunch to Update** in the panel's header with no Sparkle window, click it, and see B+1 open; While **Downloading…** shows, **Check for Updates…** and Settings' **Check Now** are off; while **Relaunch to Update** shows, **Check for Updates…** offers that same update and the header button still relaunches into it. With automatic install off, see **Update** open Sparkle's alert. Then `defaults delete io.lesprivilege.add-to-claude SUFeedURL`.
- [ ] [support-matrix.md](support-matrix.md), the README (both languages) and the release notes describe this version.

For 0.8.1, the owner accepted one signed-in visual run for the prerelease. A subsequent upgrade from 0.8.0 used the published feed, the scheduled Sparkle check and installation on quit. The upgrade retained macOS Accessibility approval. The real-account gaps, build 17 checks and installed-bundle verification are recorded in the [support matrix](support-matrix.md#081-prerelease).

The 2026-12-03 hand-off development build passed the three synthetic suites and independent review of the changed paths. The [benchmark evidence](support-matrix.md#long-conversation-hand-off-2026-12-03) covers compiler operations and the AppKit review covers synthetic windows. Real-account acceptance, real-client delivery and update testing remain open for release.

The [visible capture and flexible hand-off run](support-matrix.md#visible-capture-and-flexible-hand-off-2026-12-03) adds synthetic evidence for capture during a reply, scope selection and temporary file handling. On the candidate, use Capture Visible during a live reply, hand off Latest exchange with Use Existing Files for This Add, then verify the saved references and the final capture when the reply finishes.

In the live file-wait check, start an Add with a pending attachment and use **Add with Existing Files** from the status row. Verify the chosen draft receives the text once with the pending attachment recorded as a reference. Let the download finish and check that the earlier draft stays as written. Repeat while changing the source or target during the wait and check that Add stops before writing.

For 0.9.0 the owner approved a manual technical prerelease with the signed-in ChatGPT and installed Sparkle upgrade gates recorded as not run. Do not advance the production update feed for this release. The [0.9.0 evidence](support-matrix.md#090-prerelease) records the completed local checks separately.

## 0.9.1 technical prerelease

- **Checks run.** The clean combined check, formatting, independent security, behavior and rendered UI review, and synthetic performance and idle-unload checks are recorded in the [support matrix](support-matrix.md#091-rc-1).
- **Real-machine build evidence.** The arm64 build 19 ZIP passed deep, strict signature verification after extraction. Gatekeeper rejected the locally signed candidate. The installed build 18 retrieved build 19 from GitHub through the signed Sparkle feed and relaunched from Applications.
- **Checks awaiting a result.** The runner reported Accessibility as NOT RUN. Signed-in acceptance, prolonged WebKit use, system sleep and wake, and Accessibility grant retention still await a result. The owner authorized publishing the technical prerelease and advancing the Sparkle feed. Public distribution outside the technical prerelease channel still requires Developer ID signing and notarization.

## On the owner's Mac

Use throwaway conversations. Mark each line PASS, FAIL, BLOCKED or NOT RUN. Items with no owner result for 0.6.0 are marked ◦.

- Start: launch from the new location; still signed in; Accessibility still allowed; open at login off and on ◦.
- Keys: global shortcut, click-away, pin, Esc, ⌘W, ⌘R, ⌘, ◦; a file dragged from Finder into ChatGPT's composer keeps the panel and attaches, one dropped elsewhere hides it.
- **Reading.** Open several old conversations, a long paged one and a regenerated branch. Reopen the panel during a reply, reopen a previously loaded conversation, stop a reply and lose the network mid-reply. Check that the bar updates after completion or a captured interruption without an automatic reload. The last capture stays usable on the same conversation while a new reply runs.
- **Pending reply.** If the visible stop control goes away while the network observer still waits, check that the settled snapshot becomes usable with an explicit content check. Check that a final response keeps matching rendered supplements and that an unchanged page cannot restore a superseded branch, even after a site refetch.
- **Retry Capture.** When **Conversation unavailable** appears, click **Retry Capture** after the reply settles. Check that it recovers the current conversation in place, preserves an unsent draft, and labels a capture from the page alone as Unverified. While the stop control is visible, retry should keep the conversation unavailable.
- **Copy baseline.** In a throwaway chat, paste ChatGPT's own per-turn Copy outputs into a local editor. Compare them with the hand-off's turn order, text, code, source links and recognized smart UI source. Check a chat whose Sources drawer lists additional links. Keep the comparison results, without conversation text, in the support matrix.
- **Camera export.** While a response with two rendered images or charts is streaming, export with the camera. Check each crop against its turn in `conversation.md`. Test partial viewport clipping and a scroll during capture. Verify that the bar still waits for the reply to finish.
- Writing: an empty Claude draft; a non-empty draft with the caret in the middle ◦; a second app such as TextEdit ◦; the same scope twice ◦; Choose turns… with a gap ◦; New after replying in ChatGPT; a switch between Claude conversations in one window ◦.
- Files: an uploaded PDF or text file, an image, and two same-name generated files; each saved once, with its own path and SHA-256; a saved file dragged from the files list into Claude for Mac's message box attaches.
- **Space.** Verify the hand-off retains an authorized Space link. Open it as the authorized user and use Space's own download when available. Record that separately from a file downloaded through Add. [OpenAI's Space sharing and file access notes](https://help.openai.com/en/articles/20001544-chatgpt-space-sharing-data-and-controls)
- **Downloaded files.** Download a file in Space and a different file of the same name in a chat. Return to the chat and select only the Space file. Verify its bytes, file reference and source in the hand-off. Check a link that downloads after navigation, an external link whose saved file is chosen locally, and a changed or deleted local file.
- Terminals, in Terminal and one other terminal app: Add copies the line and brings the window forward; ⌘V into a tab running Claude Code and one running Codex (nothing runs; the agent reads the file on send); ⌘V at a shell prompt (an unexecuted line); Copy Again copies the line and keeps the question open; a minimized terminal window comes back; one conversation added to two terminal windows gets two files; drag across turns in Choose turns…, also sideways out of the popover; Clear History removes the hand-off files.
- Failure: Accessibility revoked mid-session (E09) ◦; network lost during a download (E10) ◦; the target window closed before Add (E16).
- Appearance: dark appearance and VoiceOver over the bar, Files popover, turn picker and Settings ◦.
- Storage: Clear and Reload keeps the sign-in ◦; Clear History ◦; the delivery log holds no message text and no account id.
- **Endurance.** Test long sessions, repeated shows and Adds, and sleep and wake. Profile the app and its WebKit content process on a long streaming chat. Record peak memory and response-end-to-ready latency, including one chat with a late-rendering widget and one explicit image export. Keep synthetic DOM and transport timings separate from the authenticated WebKit run.
- Afterwards: Settings → Storage & Memory → Diagnostics → Export… and keep the file with the results.

## Cut a release candidate

1. Bump the version: `version` in `package.json`, and `CFBundleShortVersionString` (X.Y.Z) and `CFBundleVersion` (B, one more than the last build) in `native/Info.plist`. Commit as "Version X.Y.Z (release candidate N, build B)".
2. Run the suites on that commit after a clean `npm ci`.
3. Tag it: `git tag -a vX.Y.Z-rc.N -m "Add to Claude X.Y.Z release candidate N"`.
4. Build into a fresh folder (the script refuses to overwrite) and check the signature:

   ```bash
   bash scripts/build-macos.sh "$PWD/dist/rc-N/Add to Claude.app"
   codesign --verify --strict "dist/rc-N/Add to Claude.app"
   codesign -dv "dist/rc-N/Add to Claude.app"   # Authority=add-to-claude Local
   spctl -a -vv "dist/rc-N/Add to Claude.app"   # rejected until Developer ID and notarization
   ```

   The build signs with "add-to-claude Local" when that identity is in the login keychain (`bash scripts/make-signing-identity.sh` creates it, once per Mac), and ad-hoc otherwise. Do not ship an ad-hoc build: it loses the Accessibility grant on every update.

5. Archive and checksum:

   ```bash
   ditto -c -k --keepParent "dist/rc-N/Add to Claude.app" dist/rc-N/add-to-claude-X.Y.Z-rc.N.zip
   shasum -a 256 dist/rc-N/add-to-claude-X.Y.Z-rc.N.zip
   ```

6. Record the candidate's evidence (suites, bundle id, build, signature, archive SHA-256, Gatekeeper) and hand the build to the owner for the run above. `dist/` is not committed.

## Publish the release

1. Write the release notes in `docs/release/X.Y.Z.md`: what is new, install steps with the archive's SHA-256, known limits, the terms statement, and the evidence. Link evidence files by paths that exist at the release tag.
2. Build the release archive from the final commit as in steps 4–5, as `dist/release/add-to-claude-X.Y.Z.zip`, and put its SHA-256 into the notes. Commit.
3. Tag the commit that carries the notes and push the branch and the tag:

   ```bash
   git tag -a vX.Y.Z -m "Add to Claude X.Y.Z"
   git push origin main vX.Y.Z
   ```

4. Create the GitHub release. Use `--prerelease` while the build is not notarized:

   ```bash
   gh release create vX.Y.Z dist/release/add-to-claude-X.Y.Z.zip \
     --title "Add to Claude X.Y.Z" --notes-file docs/release/X.Y.Z.md --prerelease
   ```

5. Download the asset from the release page, compare its SHA-256 with the notes, unpack it and run `codesign --verify --strict` on the app.
6. Publish the update feed, only now that the asset is downloadable. On the owner's Mac (`sign_update` reads the EdDSA key from the login keychain, created once with `vendor/Sparkle/bin/generate_keys`):

   ```bash
   bash scripts/appcast.sh "$PWD/dist/release/add-to-claude-X.Y.Z.zip"
   git commit -m "Update feed for X.Y.Z" appcast.xml
   git push origin main
   ```

   Installed copies find it on their next daily check. Keep the private key backed up (`generate_keys -x`); without it no later update can reach them.

7. Afterwards, move the candidates' evidence to `docs/archive/release-X.Y.Z/`, fix the notes' relative links, and update [support-matrix.md](support-matrix.md).
