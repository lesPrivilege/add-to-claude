import AppKit
import CryptoKit
import WebKit

// The real ChatController in a real WKWebView, with a synthetic page served from memory at a
// chatgpt.com URL. No network: the page posts what the observer would post.
@main enum WebKitTests {
    static var checks = 0
    static func check(_ condition: Bool, _ label: String) {
        guard condition else { print("FAIL: \(label)"); exit(1) }
        checks += 1
    }
    static func pump(until done: () -> Bool, _ label: String) {
        let deadline = Date().addingTimeInterval(10)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        check(done(), label)
    }
    static func evaluate(_ web: WKWebView, _ script: String, in world: WKContentWorld = .page) -> Any? {
        var result: Any?, finished = false
        web.evaluateJavaScript(script, in: nil, in: world) { outcome in
            if case .success(let value) = outcome { result = value }
            finished = true
        }
        pump(until: { finished }, "evaluate \(script.prefix(40))")
        return result
    }

    static func visibleViews(in view: NSView) -> [NSView] {
        guard !view.isHidden else { return [] }
        return [view] + view.subviews.flatMap { visibleViews(in: $0) }
    }

    static let conversation = #"{"conversation_id":"one","title":"Synthetic chat","current_node":"a","mapping":{"root":{"parent":null,"children":["u"],"message":null},"u":{"parent":"root","children":["a"],"message":{"id":"u","author":{"role":"user"},"status":"finished_successfully","content":{"content_type":"text","parts":["Synthetic question."]}}},"a":{"parent":"u","children":[],"message":{"id":"a","author":{"role":"assistant"},"status":"finished_successfully","end_turn":true,"content":{"content_type":"text","parts":["Original **Markdown** 中文 ✓\n"]}}}}}"#

    static func forge(_ web: WKWebView) {
        let literal = String(data: try! JSONSerialization.data(withJSONObject: [conversation], options: .fragmentsAllowed), encoding: .utf8)!
        let packet = "{ kind: 'response', pageUrl: location.origin + location.pathname, responseUrl: location.origin + '/backend-api/conversation/one', capturedAt: new Date().toISOString(), method: 'GET', body: \(literal.dropFirst().dropLast()) }"
        _ = evaluate(web, """
            window.postMessage({ type: 'add-to-claude/source', packet: \(packet) }, location.origin);
            const channel = new MessageChannel();
            window.postMessage({ type: 'add-to-claude/port' }, location.origin, [channel.port2]);
            channel.port1.postMessage(\(packet)); true
            """)
    }

    /// Two turns made files with the same name; each line gets its own copy, and the shared check goes
    /// only when both have one.
    /// A hand-off's trace reaches the exported report as counts and stage names only.
    static func diagnostics() {
        let trace = HandoffTrace()
        trace.record(.started, turns: 3, scope: "new", target: "com.example.target")
        trace.record(.inserted)
        let report = (try? Diagnostics.sessionReport()) ?? ""
        check(report.contains("op=\(trace.id) stage=started") && report.contains("turns=3") && report.contains("op=\(trace.id) stage=inserted"),
              "the diagnostics report carries this session's hand-off stages")
        check(report.contains("No message text"), "the report says what it never records")
    }

    static func linkedFiles() {
        let markdown = ["# Charts", "", "Source: <https://chatgpt.com/c/two> · 4 turns · verification: partial", "<!-- b -->",
                        "", "## Content checks", "", "- chart.png: download this file…", "", "## Turn 2 — Assistant", "",
                        "### Files", "", "- chart.png — download-needed", "", "## Turn 4 — Assistant", "", "### Files", "",
                        "- chart.png — download-needed", ""].joined(separator: "\n")
        let files = [Attachment(key: "1:a", id: "sandbox:/mnt/data/chart.png", name: "chart.png", label: "chart.png", turn: 2,
                                messageId: "a1", line: 13, check: 7),
                     Attachment(key: "2:b", id: "sandbox:/mnt/data/chart.png", name: "chart.png", label: "chart.png", turn: 4,
                                messageId: "a2", line: 19, check: 7)]
        let prepared = Prepared(revision: UUID(), page: "https://chatgpt.com/c/two", markdown: markdown, title: "Charts", turns: 4,
                                files: 2, verification: "partial", issues: [], attachments: files, verifiedWithFiles: true)
        let one = linkFiles(prepared, copies: ["1:a": (URL(fileURLWithPath: "/f/chart.png"), "aa")]).0.markdown
        check(one.contains("- chart.png — `/f/chart.png` · sha256 aa") && one.contains("- chart.png — download-needed")
              && one.contains("## Content checks") && one.contains("verification: partial"),
              "one of two same-name files linked keeps the other reference and the check")
        let both = linkFiles(prepared, copies: ["1:a": (URL(fileURLWithPath: "/f/chart.png"), "aa"),
                                                "2:b": (URL(fileURLWithPath: "/f/chart 2.png"), "bb")]).0.markdown
        check(both.contains("`/f/chart.png` · sha256 aa") && both.contains("`/f/chart 2.png` · sha256 bb")
              && !both.contains("Content checks") && both.contains("verification: verified")
              && !both.contains("\n\n\n"), "both linked: each its own copy, the check gone, verified")

        let userHeading = Prepared(revision: UUID(), page: prepared.page,
                                   markdown: "# Charts\n\n## Turn 1 — User\n\n## Content checks\n\n\n- chart.png — download-needed\n",
                                   title: "Charts", turns: 1, files: 1, verification: "partial", issues: [],
                                   attachments: [Attachment(key: "chart", id: "chart", name: "chart.png", label: "chart.png",
                                                            turn: 1, messageId: "m1", line: 7, check: -1)], verifiedWithFiles: false)
        let linked = linkFiles(userHeading, copies: ["chart": (URL(fileURLWithPath: "/f/with``ticks.png"), "aa")]).0.markdown
        check(linked.contains("## Content checks\n\n\n- chart.png — ``` /f/with``ticks.png ```"),
              "fixing a file link preserves the user's heading and fences a path containing backticks")
    }

    /// tests/fixtures/bridge-messages.json: what the compiler sends (tests/bridge.test.js checks that side).
    static func contract() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ready = fixture["ready"] as? [String: Any], let page = ready["page"] as? String,
              let project = fixture["project"] as? [String: Any], let result = project["result"] as? [String: Any],
              let chosen = project["turns"] as? [[String: Any]] else { return check(false, "the contract fixture reads") }
        let prepared = parseReady(ready, page: page)
        check(prepared?.turns == 4 && prepared?.attachments.count == 1 && prepared?.turnList.count == 4
              && prepared?.checks == ["attachment-download-needed": 1] && prepared?.markdown == ready["markdown"] as? String,
              "the app accepts the compiler's ready message whole")
        if let prepared, let file = prepared.attachments.first {
            let document = linkFiles(prepared, copies: [file.key: (URL(fileURLWithPath: "/f/chart.png"), "aa")]).0
            let lines = document.indexed(preface: "# Images\n\n").components(separatedBy: "\n")
            let entries = lines.filter { $0.hasPrefix("L") && $0.contains(" | Turn ") }
            let headings = entries.compactMap { entry -> String? in
                guard let first = Int(entry.dropFirst().prefix(while: \.isNumber)), lines.indices.contains(first - 1) else { return nil }
                return lines[first - 1]
            }
            check(headings == ["## Turn 1 — User", "## Turn 2 — Assistant", "## Turn 3 — User", "## Turn 4 — Assistant"],
                  "the index skips literal headings, survives an unfinished fence and stays aligned after checks are removed and a preface is added")
        }
        let text = parseProjection(result, turns: chosen.count)
        check(text?.attachments.first?.messageId == "a1" && text?.markdown == result["markdown"] as? String,
              "and its projection of chosen turns")
        if var whole = prepared, let text {
            whole.checks = ["unreadable-markup": 3, "attachment-download-needed": 5]
            check(text.checks == ["attachment-download-needed": 1] && whole.projected(text).checks == text.checks,
                  "a projection carries its own check counts, not the whole conversation's")
        } else { check(false, "a projection carries its own check counts") }
        func refused(_ change: (inout [String: Any]) -> Void) -> Bool {
            var body = ready
            change(&body)
            return parseReady(body, page: page) == nil
        }
        check(refused { $0["turns"] = 5 }, "a turn count that disagrees with the list is refused")
        check(refused { $0["markdown"] = String(repeating: "x", count: maximumMarkdownBytes + 1) }, "text over 16 MiB is refused")
        check(refused { body in
            var files = body["attachments"] as! [[String: Any]]
            files[0]["line"] = 10_000
            body["attachments"] = files
        }, "a file line outside the text is refused")
        check(refused { body in
            let file = (body["attachments"] as! [[String: Any]])[0]
            var duplicate = file
            duplicate["line"] = 1
            body["attachments"] = [file, duplicate]
        }, "two attachments with one key are refused")
        check(refused { body in
            let file = (body["attachments"] as! [[String: Any]])[0]
            var duplicate = file
            duplicate["key"] = "another-file"
            body["attachments"] = [file, duplicate]
        }, "two files cannot both replace the same Markdown line")
        check(refused { body in
            var rows = body["turnList"] as! [[String: Any]]
            rows[1]["sha256"] = "not-a-hash"
            body["turnList"] = rows
        }, "a turn without a SHA-256 is refused")
        check(refused { body in
            var rows = body["turnList"] as! [[String: Any]]
            rows[1]["id"] = rows[0]["id"]
            body["turnList"] = rows
        }, "two turns with one id are refused")
        check(parseProjection(result, turns: chosen.count + 1) == nil, "a projection of a different number of turns is refused")
    }

    static func checkCounts() {
        check(parseChecks(["attachment-download-needed": 2, "unreadable-markup": 1]) == ["attachment-download-needed": 2, "unreadable-markup": 1],
              "content-check counts read by code")
        check(parseChecks(["Some text": 1]).isEmpty && parseChecks(["code": "1"]).isEmpty && parseChecks(["code": 0]).isEmpty
              && parseChecks(nil).isEmpty, "a count that is not a fixed code and a positive number is dropped whole")
    }

    static func fileLinkChoice() {
        let report = Attachment(key: "1:b", id: "sandbox:/mnt/data/report.md", name: "report.md", label: "report.md", turn: 2,
                                messageId: "b1", line: 9, check: -1)
        let now = Date()
        let a = "https://chatgpt.com/c/a", b = "https://chatgpt.com/c/b"
        let fromA = FileLink(url: URL(string: "https://chatgpt.com/a.md")!, name: "report.md", seen: now, page: a)
        check(chooseLink(["file-a|": fromA], for: report, on: b, now: now) == nil,
              "a same-name link fetched in another conversation is never used")
        check(chooseLink(["sandbox:/mnt/data/report.md|a1": fromA], for: report, on: b, now: now) == nil,
              "a sandbox path repeated in another conversation is never used")
        let fromB = FileLink(url: URL(string: "https://chatgpt.com/b.md")!, name: "report.md", seen: now, page: b)
        check(chooseLink(["file-a|": fromA, "file-b|": fromB], for: report, on: b, now: now) == nil,
              "a same-name link from this conversation cannot resolve an unrelated attachment")
        let asset = Attachment(key: "2:b", id: "file-service://file-b", name: "report.md", label: "report.md", turn: 2,
                               messageId: "b1", line: 9, check: -1)
        check(chooseLink(["file-b|": fromB], for: asset, on: b, now: now)?.url == fromB.url,
              "a provider asset pointer can use the link fetched for its exact normalized file ID")
        check(chooseLink(["sandbox:/mnt/data/report.md|b1": fromB], for: report, on: b, now: now)?.url == fromB.url,
              "an exact file and message match is used")
        check(chooseLink(["sandbox:/mnt/data/report.md|b1": fromB], for: report, on: b,
                         now: now.addingTimeInterval(300)) == nil, "a stale link is not used")
    }

    static func main() {
        _ = NSApplication.shared
        // The real observer and bridge, with the page's fetch stubbed in front of the observer so it
        // sees a synthetic conversation response without any network request.
        let built = URL(fileURLWithPath: CommandLine.arguments[1])
        let scripts = FileManager.default.temporaryDirectory.appendingPathComponent("gh-webkit-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scripts) }
        let stub = """
            (() => {
              const body = \(String(data: try! JSONSerialization.data(withJSONObject: [conversation], options: .fragmentsAllowed), encoding: .utf8)!.dropFirst().dropLast());
              window.fetch = async (input) => {
                const url = new URL(typeof input === 'string' ? input : input.url, location.href);
                if (url.pathname.endsWith('/interpreter/download')) {
                  window.syntheticLinkPending = true;
                  return new Promise(() => {});
                }
                const response = new Response(window.syntheticConversationBody ?? body,
                  { status: 200, headers: { 'content-type': 'application/json' } });
                Object.defineProperty(response, 'url', { value: url.href });
                return response;
              };
            })();

            """
        try! (stub + String(contentsOf: built.appendingPathComponent("observer.js"), encoding: .utf8))
            .write(to: scripts.appendingPathComponent("observer.js"), atomically: true, encoding: .utf8)
        try! FileManager.default.copyItem(at: built.appendingPathComponent("bridge.js"), to: scripts.appendingPathComponent("bridge.js"))

        var webView: WKWebView?
        let chat = ChatController(scripts: scripts, downloadFolder: { _ in scripts.appendingPathComponent("downloads") }) { web in
            webView = web
            web.loadHTMLString("<!doctype html><title>Synthetic</title><main>Chat</main>", baseURL: URL(string: "https://chatgpt.com/c/one")!)
        }
        let window = NSWindow(contentViewController: chat)
        chat.willShow()
        window.setContentSize(NSSize(width: 480, height: 640))
        let web = webView!
        pump(until: { !web.isLoading && web.url != nil }, "synthetic page loads")

        check(evaluate(web, "window[Symbol.for('add-to-claude.passive-observer')] === true") as? Bool == true,
              "observer runs in the page world")
        check(evaluate(web, "typeof window.webkit?.messageHandlers?.handoff") as? String == "undefined",
              "page scripts cannot reach the native handler")
        check(evaluate(web, "typeof window.webkit?.messageHandlers?.handoff", in: .defaultClient) as? String == "object",
              "the isolated bridge can")

        forge(web)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check(chat.prepared == nil, "packets posted by page scripts, directly or on their own port, are ignored")

        _ = evaluate(web, "fetch('/backend-api/conversation/one').then((r) => r.text()); true")
        pump(until: { chat.prepared != nil }, "the page's own response becomes a prepared conversation")
        let prepared = chat.prepared!
        check(prepared.page == "https://chatgpt.com/c/one" && prepared.turns == 2 && prepared.verification == "verified",
              "prepared summary")
        check(prepared.markdown.contains("Original **Markdown** 中文 ✓\n")
              && prepared.markdown.range(of: "Synthetic question.")!.lowerBound
                 < prepared.markdown.range(of: "Original **Markdown**")!.lowerBound, "exact Markdown in order")
        check(chat.bar.isCurrent(prepared), "preparation is current")
        check(prepared.turnList.map(\.role) == ["user", "assistant"] && prepared.turnList.allSatisfy { isSHA256($0.sha256) }
              && prepared.turnList[1].preview == "Original **Markdown** 中文 ✓" && prepared.sourceId == "one",
              "per-turn ids, roles, previews and hashes arrive with the preparation")

        // Some turns, projected by the compiler in the isolated world, for the hash the app was shown.
        var projected: ProjectionResult?
        chat.project(prepared, turns: [prepared.turnList[1]], note: "new since last add") { projected = $0 }
        pump(until: { projected != nil }, "the bridge answers a request for some turns")
        if case .success(let text) = projected! {
            check(text.markdown.contains("\nTurn 2 of 2 · new since last add\n") && text.markdown.contains("## Turn 2 — Assistant")
                  && !text.markdown.contains("Synthetic question.") && text.verification == "verified",
                  "the subset text: the chosen turn under its own number, with the scope line")
        } else { check(false, "the subset text") }
        projected = nil
        let stale = TurnInfo(id: "a", role: "assistant", position: 2, preview: "", sha256: String(repeating: "0", count: 64), files: [])
        chat.project(prepared, turns: [stale], note: "chosen") { projected = $0 }
        pump(until: { projected != nil }, "the bridge answers a stale request")
        if case .failure = projected! { check(true, "") } else { check(false, "a turn whose text changed since it was shown is refused") }

        _ = evaluate(web, "history.pushState(null, '', '/c/another'); true")
        pump(until: { chat.prepared == nil }, "navigating to another conversation revokes it")
        check(!chat.bar.isCurrent(prepared), "old preparation is not current on the new page")

        _ = evaluate(web, "fetch('/backend-api/conversation/one').then((r) => r.text()); true")
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check(chat.prepared == nil, "a response for a conversation no longer shown is not prepared")

        func retryButton() -> NSButton? {
            visibleViews(in: chat.bar.view).compactMap { $0 as? NSButton }.first { $0.title == "Retry Capture" }
        }
        check(retryButton() == nil, "Retry Capture is hidden while waiting for a conversation")
        _ = evaluate(web, """
            window.syntheticConversationBody = '{';
            void fetch('/backend-api/conversation/another');
            true
            """)
        pump(until: { retryButton() != nil }, "an unavailable capture offers Retry Capture")
        _ = evaluate(web, "delete window.syntheticConversationBody; true")

        window.orderFront(nil)
        _ = evaluate(web, """
            document.head.appendChild(document.createElement('style')).id = 'synthetic-retry-style';
            document.querySelector('main').innerHTML =
              '<div data-message-author-role="user" data-message-id="u2">Synthetic request</div>' +
              '<div data-message-author-role="assistant" data-message-id="a2"><canvas width="128" height="64"></canvas></div>' +
              '<button data-testid="stop-button">Stop</button><textarea>Unsent draft</textarea>';
            const brush = document.querySelector('canvas').getContext('2d');
            brush.fillStyle = 'red'; brush.fillRect(0, 0, 128, 64); true
            """)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        check(chat.prepared == nil, "the visible stream does not prepare a handoff before it ends")
        retryButton()?.performClick(nil)
        pump(until: {
            visibleViews(in: chat.bar.view).compactMap { $0 as? NSTextField }
                .contains { $0.stringValue == "No readable content yet. Try again shortly." }
        }, "retry during a reply explains that there is no readable content yet")
        check(chat.prepared == nil && retryButton() != nil, "a streaming retry keeps the capture unavailable and retryable")
        var capture: ChatController.VisibleCapture?
        chat.captureVisibleChat(page: "https://chatgpt.com/c/another") { capture = $0 }
        pump(until: { capture != nil }, "an explicit capture completes during the reply")
        if case .success(let export, _) = capture! {
            check(export.markdown.contains("[Image 1](turn-2-image-1.png)") &&
                  export.markdown.contains("message a2 · visual 1") &&
                  export.markdown.contains("verification: unverified"),
                  "the exported Markdown connects pixels to the captured turn")
            let png = export.images.first.flatMap { NSBitmapImageRep(data: $0.png) }
            let color = png.flatMap { $0.colorAt(x: $0.pixelsWide / 2, y: $0.pixelsHigh / 2) }?
                .usingColorSpace(.deviceRGB)
            check(png.map { $0.pixelsWide >= 127 && abs($0.pixelsWide - 2 * $0.pixelsHigh) <= 4 } == true &&
                  color.map { $0.redComponent > 0.75 && $0.redComponent > $0.greenComponent * 2 } == true,
                  "the PNG contains the rendered canvas pixels, cropped to its aspect ratio")
            let folder = try! export.save(in: scripts, title: "Synthetic export")
            check((try? String(contentsOf: folder.appendingPathComponent("conversation.md"), encoding: .utf8)) == export.markdown &&
                  (try? Data(contentsOf: folder.appendingPathComponent("turn-2-image-1.png"))) == export.images.first?.png,
                  "the export's relative link resolves to the written PNG")
        } else { check(false, "visible canvas capture works in WKWebView: \(String(describing: capture))") }
        check(chat.prepared == nil, "explicit export does not publish a streaming draft to Add")
        // A CSSOM update hides the stop control without causing a DOM mutation for the watcher.
        _ = evaluate(web, """
            document.querySelector('#synthetic-retry-style').sheet.insertRule('[data-testid=stop-button] { display: none }');
            true
            """)
        check(chat.prepared == nil, "the page still needs a capture")
        retryButton()?.performClick(nil)
        pump(until: { chat.prepared?.turns == 2 }, "Retry Capture recovers the stopped page in place")
        check(chat.prepared?.verification == "unverified" && retryButton() == nil,
              "the result identifies the rendered fallback and dismisses Retry Capture")
        _ = evaluate(web, """
            document.querySelector('#synthetic-retry-style').sheet.deleteRule(0);
            document.querySelector('[data-message-id=a2]').append(' A visible partial reply.');
            true
            """)
        let captureText = visibleViews(in: chat.bar.view).compactMap { $0 as? NSButton }.first { $0.toolTip == "Capture visible text" }
        captureText?.performClick(nil)
        pump(until: { chat.prepared?.manuallyCaptured == true }, "the capture control prepares visible text while the reply runs")
        check(chat.prepared?.verification == "unverified" && chat.prepared?.markdown.contains("A visible partial reply.") == true,
              "the frozen visible text becomes the hand-off without promoting it to verified")
        check(evaluate(web, "document.querySelector('textarea')?.value") as? String == "Unsent draft",
              "retry preserves the page and its unsent text")

        let fetcher = FileFetcher(web: web)
        let fileBytes = Data("synthetic attachment".utf8)
        let fileURL = URL(string: "data:application/octet-stream;base64,\(fileBytes.base64EncodedString())")!
        let item = FileFetcher.Item(key: "fixture", link: FileLink(url: fileURL, name: "fixture.txt", seen: Date()))
        var downloaded: FileFetcher.Outcome?
        var secondDownload: FileFetcher.Outcome?
        let folder = scripts.appendingPathComponent("downloads")
        fetcher.fetch([item], into: folder) {
            downloaded = $0["fixture"]
            // A completion may enqueue the next batch before this one unwinds.
            fetcher.fetch([item], into: folder) { secondDownload = $0["fixture"] }
        }
        pump(until: { downloaded != nil && secondDownload != nil }, "WebKit finishes both download batches")
        check(downloaded?.path.flatMap { try? Data(contentsOf: $0) } == fileBytes &&
              downloaded?.sha256 == SHA256.hash(data: fileBytes).map { String(format: "%02x", $0) }.joined(),
              "attachment completion reports the bytes written and their SHA-256")
        check(secondDownload?.path == downloaded?.path && secondDownload?.sha256 == downloaded?.sha256,
              "a batch queued from a completion downloads successfully and reuses identical bytes")

        testPageDownloads(chat, web: web)
        testClipboardAndNewChat(chat, web: web)
        testHibernationAndDraft(scripts: scripts)
        linkedFiles()
        fileLinkChoice()
        checkCounts()
        contract()
        diagnostics()
        print("PASS: \(checks) WebKit checks in a real WKWebView")
        exit(0)
    }

    static func testHibernationAndDraft(scripts: URL) {
        var mountedWeb: WKWebView?
        let lazyChat = ChatController(scripts: scripts, downloadFolder: { _ in scripts.appendingPathComponent("downloads") },
                                      eagerLoad: false) { web in
            mountedWeb = web
            web.loadHTMLString("<!doctype html><title>Lazy</title><main><form><textarea id='prompt-textarea'></textarea></form></main>",
                               baseURL: URL(string: "https://chatgpt.com/c/lazy")!)
        }
        _ = lazyChat.view
        check(lazyChat.isHibernated && mountedWeb == nil, "eagerLoad: false starts hibernated with zero WKWebView")
        lazyChat.willShow()
        pump(until: { mountedWeb != nil && !mountedWeb!.isLoading }, "willShow wakes WKWebView on demand")
        check(!lazyChat.isHibernated, "controller reports active after wake")
        let web = mountedWeb!
        check(evaluate(web, "globalThis.addToClaudeDraftState?.()", in: .defaultClient) as? String == "empty",
              "empty composer reports no unsent draft")
        _ = evaluate(web, "document.querySelector('#prompt-textarea').value = 'unsent draft text'; true")
        check(evaluate(web, "globalThis.addToClaudeDraftState?.()", in: .defaultClient) as? String == "draft",
              "non-empty composer reports unsent draft")
        lazyChat.didHide()
        func attemptSleep() -> String? {
            var completed = false
            var message: String?
            lazyChat.sleepPage { result in
                message = result
                completed = true
            }
            pump(until: { completed }, "sleep attempt completes")
            return message
        }
        check(attemptSleep() != nil && !lazyChat.isHibernated, "sleep preserves an unsent draft")
        _ = evaluate(web, """
            document.querySelector('#prompt-textarea').value = '';
            document.querySelector('form').insertAdjacentHTML('beforeend', '<div data-testid="attachment-chip"></div>');
            true
            """)
        check(attemptSleep() != nil && !lazyChat.isHibernated, "sleep preserves an attachment-only draft")
        _ = evaluate(web, """
            document.querySelector('[data-testid="attachment-chip"]').remove();
            document.querySelector('main').insertAdjacentHTML('beforeend', '<button data-testid="stop-button">Stop</button>');
            true
            """)
        check(attemptSleep() != nil && !lazyChat.isHibernated, "sleep preserves a reply visible only in the DOM")
        _ = evaluate(web, "document.querySelector('button').remove(); true")
        var staleCompleted = false
        lazyChat.sleepPage { _ in staleCompleted = true }
        lazyChat.willShow()
        lazyChat.didHide()
        pump(until: { staleCompleted }, "stale sleep probe completes")
        check(!lazyChat.isHibernated, "show and hide invalidate an in-flight sleep probe")
        check(attemptSleep() == nil && lazyChat.isHibernated && lazyChat.prepared == nil,
              "an empty idle composer can release the WKWebView")
    }

    static func testClipboardAndNewChat(_ chat: ChatController, web: WKWebView) {
        let board = NSPasteboard.withUniqueName()
        let previousBoard = chat.bar.copyPasteboard, previousTrust = chat.bar.isTrusted
        defer { chat.bar.copyPasteboard = previousBoard; chat.bar.isTrusted = previousTrust; board.releaseGlobally() }
        chat.bar.copyPasteboard = board
        chat.bar.isTrusted = { false }
        func button(_ title: String) -> NSButton? {
            visibleViews(in: chat.bar.view).compactMap { $0 as? NSButton }.first { $0.title == title }
        }
        _ = evaluate(web, """
            history.pushState(null, '', '/c/copy-latest');
            document.querySelector('main').innerHTML =
              '<div data-message-author-role="user" data-message-id="u1">Earlier prompt</div>' +
              '<div data-message-author-role="assistant" data-message-id="a1">Earlier reply</div>' +
              '<div data-message-author-role="user" data-message-id="u2">Latest prompt</div>' +
              '<div data-message-author-role="assistant" data-message-id="a2">Latest reply</div>' +
              '<textarea>Untouched draft</textarea>';
            true
            """)
        pump(until: { chat.prepared?.turns == 4 }, "the clipboard fixture has two exchanges")
        button("Copy Latest")?.performClick(nil)
        pump(until: { board.string(forType: .string)?.contains("Latest reply") == true }, "Copy Latest succeeds without Accessibility")
        let copied = board.string(forType: .string) ?? ""
        check(copied.contains("Turns 3–4 of 4 · latest exchange") && copied.contains("Latest prompt") && !copied.contains("Earlier"),
              "the clipboard holds just the latest exchange and its scope line")
        _ = evaluate(web, """
            history.pushState(null, '', '/g/g-synthetic/');
            document.querySelector('main').innerHTML =
              '<div data-message-author-role="user" data-message-id="new-prompt">First prompt</div>' +
              '<div data-message-author-role="assistant" data-message-id="new-reply">First partial reply</div>' +
              '<button data-testid="stop-button">Stop</button><textarea>Untouched draft</textarea>';
            true
            """)
        pump(until: { button("Capture Visible") != nil && chat.prepared == nil }, "the new-chat route offers a visible capture before its URL is assigned")
        button("Capture Visible")?.performClick(nil)
        pump(until: { chat.prepared?.provisionalToken != nil }, "a provisional snapshot reaches the native bar")
        check(chat.prepared?.sourceId == nil && chat.prepared?.verification == "unverified" &&
              chat.prepared?.page == "https://chatgpt.com/g/g-synthetic/", "the snapshot has an exact GPT route and no persistent source id")
        button("Copy Latest")?.performClick(nil)
        pump(until: { board.string(forType: .string)?.contains("First partial reply") == true }, "copy revalidates the provisional snapshot and uses it")
        check(evaluate(web, "document.querySelector('textarea').value") as? String == "Untouched draft", "copy and capture leave the draft alone")
        _ = evaluate(web, "document.querySelector('[data-message-id=new-prompt]').remove(); true")
        pump(until: { chat.prepared == nil }, "replacing the first prompt on the same URL revokes the native snapshot")
        check(button("Copy Latest") == nil, "an abandoned new-chat snapshot cannot be used by Copy Latest")
    }

    static func testPageDownloads(_ chat: ChatController, web: WKWebView) {
        let chatPage = "https://chatgpt.com/c/one"
        let spacePage = "https://chatgpt.com/space/synthetic-item"
        let fixture = String(data: try! JSONSerialization.data(withJSONObject: [conversation]), encoding: .utf8)!
        _ = evaluate(web, """
            (() => {
              history.pushState(null, '', '/c/one');
              document.querySelector('main').textContent = '';
              const value = JSON.parse(\(fixture)[0]);
              value.mapping.a.message.content.parts.push('See [report.md](sandbox:/mnt/data/report.md)');
              window.syntheticConversationBody = JSON.stringify(value);
              void fetch('/backend-api/conversation/one');
              return true;
            })()
            """)
        pump(until: { chat.prepared?.page == chatPage && chat.prepared?.attachments.first?.name == "report.md" },
             "the chat lists a synthetic report attachment")

        let download = """
            (text) => {
              const link = document.createElement('a');
              link.href = URL.createObjectURL(new Blob([text], { type: 'text/markdown' }));
              link.download = 'report.md';
              document.body.append(link);
              link.click();
            }
            """
        _ = evaluate(web, "(\(download))('first page download'); true")
        pump(until: { chat.downloadedArtifacts.count == 1 }, "a user download finishes through the panel's WebKit")
        let first = chat.downloadedArtifacts[0]
        check(first.source == chatPage && chat.selectedDownloads(for: chatPage).isEmpty,
              "the candidate records its chat source and starts unselected")
        let before = chat.bar.withFiles(chat.prepared!, nil).0.markdown
        check(before.contains("report.md — download-needed") && !before.contains(first.sha256),
              "a same-name page download does not mark the conversation attachment as downloaded")

        _ = evaluate(web, "void fetch('/backend-api/me', { headers: { authorization: 'Bearer synthetic' } }); true")
        var resolutionFinished = false
        chat.bar.downloadFiles([chat.prepared!.attachments[0].key]) { _ in resolutionFinished = true }
        pump(until: { evaluate(web, "window.syntheticLinkPending === true") as? Bool == true },
             "the requested file link is waiting for a response")
        _ = evaluate(web, "history.pushState(null, '', '/space/synthetic-item?disposable=redacted#preview'); true")
        pump(until: { chat.prepared == nil }, "Space is separate from the prepared chat")
        check(resolutionFinished, "leaving the chat releases its pending file request without waiting for timeout")
        check(!chat.includeDownload(first.id, on: chatPage, include: true),
              "a stale selection from the previous chat is refused")
        _ = evaluate(web, "(\(download))('second page download'); true")
        pump(until: { chat.downloadedArtifacts.count == 2 }, "Space download finishes without a prepared chat")
        let second = chat.downloadedArtifacts[1]
        check(second.source == spacePage && second.path != first.path && second.sha256 != first.sha256 &&
              (try? String(contentsOf: second.path, encoding: .utf8)) == "second page download",
              "same-name downloads retain different bytes and the canonical Space item source")

        _ = evaluate(web, "history.pushState(null, '', '/c/one'); void fetch('/backend-api/conversation/one'); true")
        pump(until: { chat.prepared?.page == chatPage }, "return to the chat")
        check(chat.includeDownload(second.id, on: chatPage, include: true),
              "the exact Space file can be selected for this chat")
        let selected = chat.bar.selectedDownloads(chat.prepared!)
        let text = includingArtifacts(selected, in: chat.bar.withFiles(chat.prepared!, nil).0.markdown)
        check(selected.map(\.id) == [second.id] && text.contains("## Selected files") &&
              text.contains(second.sha256) && text.contains(spacePage) && !text.contains(first.sha256) &&
              text.contains("report.md — download-needed"),
              "the hand-off carries the chosen file and leaves the unrelated attachment check in place")
        try! Data("changed bytes".utf8).write(to: second.path)
        let changed = includingArtifacts(selected, in: before)
        check(changed.contains("local file missing or changed") && !changed.contains(second.path.path) &&
              !changed.contains(second.sha256), "a changed local file is no longer presented as verified bytes")
        let folder = second.path.deletingLastPathComponent()
        let reserved = folder.appendingPathComponent("next.txt")
        check(freePath(in: folder, for: "next.txt", reserved: [reserved]).lastPathComponent == "next 2.txt",
              "another download cannot claim a reserved destination before the file exists")
        let large = folder.appendingPathComponent("large")
        try! Data().write(to: large)
        let handle = try! FileHandle(forWritingTo: large)
        try! handle.truncate(atOffset: 26 * 1024 * 1024)
        try! handle.close()
        check(artifactDigest(of: large) == nil, "a completed file larger than 25 MiB cannot be included as an artifact")
        check(downloadSourcePage(URL(string: "https://chatgpt.com:8443/space/item")) == nil &&
              downloadSourcePage(URL(string: "https://user@chatgpt.com/space/item")) == nil &&
              downloadSourcePage(URL(string: "https://elsewhere.invalid/space/item")) == nil,
              "source provenance excludes nonstandard ports, credentials and external origins")
    }
}
