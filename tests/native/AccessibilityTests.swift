import AppKit
import ApplicationServices

@MainActor final class AccessibilityRunner: NSObject, NSApplicationDelegate {
    var input: FileHandle?
    var output: FileHandle?
    private let io = DispatchQueue(label: "handoff.synthetic-composer-pipe")
    var checks = 0
    var finished = false
    var fixture: NSRunningApplication!
    /// The user's clipboard as it was before the run; paste checks borrow it and it is put back on exit.
    var clipboard: [[(NSPasteboard.PasteboardType, Data)]] = []

    func end(_ code: Int32, _ message: String) {
        guard !finished else { return }
        finished = true
        try? input?.close()
        var finalCode = code
        if let fixture {
            let pid = fixture.processIdentifier
            if !fixture.isTerminated { fixture.terminate() }
            for _ in 0..<100 {
                if kill(pid, 0) != 0 { break }
                Thread.sleep(forTimeInterval: 0.02)
            }
            if kill(pid, 0) == 0 {
                fixture.forceTerminate()
                for _ in 0..<50 {
                    if kill(pid, 0) != 0 { break }
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if kill(pid, 0) == 0 { finalCode = 1; print("FAIL: owned synthetic app did not exit") }
            }
        }
        try? output?.close()
        UserDefaults.standard.removeObject(forKey: ignoringKey)
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(clipboard.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        })
        print(message); fflush(stdout)
        exit(finalCode)
    }

    func check(_ result: Bool, _ label: String) {
        guard result else { end(1, "FAIL: " + label); return }
        checks += 1
    }
    func pause() async { try? await Task.sleep(nanoseconds: 150_000_000) }
    func exact(_ actual: String?, _ expected: String) -> Bool {
        guard let actual else { return false }
        return Array(actual.utf8) == Array(expected.utf8)
    }
    func command(_ name: String, window: String = "A", focus: Bool = false, text: String = "") async -> [String: String] {
        await withCheckedContinuation { continuation in
            let input = self.input!, output = self.output!
            io.async {
                do {
                    try Frames.write(["command": name, "window": window, "focus": focus, "text": text], to: input)
                    guard let result = try Frames.read(from: output),
                          result["ok"] as? Bool == true, let drafts = result["drafts"] as? [String: String] else {
                        DispatchQueue.main.async { self.end(1, "Fixture pipe failed") }; return
                    }
                    continuation.resume(returning: drafts)
                } catch { DispatchQueue.main.async { self.end(1, "Fixture pipe failed") } }
            }
        }
    }
    func select() async -> Composer {
        // Each case starts with nothing remembered about the synthetic app.
        UserDefaults.standard.removeObject(forKey: ignoringKey)
        _ = await command("reset", focus: true)
        // Under cooperative activation only a LaunchServices open can bring a yielded app back to front.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: fixture.bundleURL!, configuration: configuration)
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier { break }
            await pause()
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier else {
            end(2, "NOT RUN: the synthetic app could not become frontmost. Unlock the Mac and keep its desktop available; no focus check was bypassed."); fatalError()
        }
        await pause()
        let app = AXUIElementCreateApplication(fixture.processIdentifier)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement], windows.count == 2,
              let front = axElement(app, kAXFocusedWindowAttribute),
              let choice = WindowChoice(app: fixture, window: front),
              let editor = focusedComposer(choice) else {
            end(1, "Synthetic window/composer is not discoverable through real AX"); fatalError()
        }
        check(windows.allSatisfy { axString($0, kAXTitleAttribute) == choice.title }, "same-title fixture windows")
        return Composer(choice: choice, editor: editor)
    }
    func append(_ selected: Composer, text: String = "Original **Markdown** 中文 ✓\n", valid: @escaping () -> Bool = { true }, source: Bool = true,
                during: (() async -> Void)? = nil) async -> (String, Bool) {
        // The target must not need to be frontmost. Apps cannot take focus on macOS 14+, so the
        // synthetic app yields it to Finder, leaving its windows visible.
        _ = await command("deactivate")
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier { await pause() }
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier != fixture.processIdentifier, "target app is in the background before append")
        let mutation = during.map { action in Task { await action() } }
        let result: (String, Bool) = await withCheckedContinuation { continuation in
            appendToComposer(selected, text: text, operationValid: valid, revalidateSource: { reply in
                Task { await mutation?.value; reply(source) }
            }) { message, success in
                continuation.resume(returning: (message, success == .inserted))
            }
        }
        await mutation?.value
        return result
    }

    func handoffWhileWaiting(skipWaiting: Bool) async {
        let target = await select()
        _ = await command("deactivate")
        let defaults = UserDefaults.standard
        let savedDownload = defaults.object(forKey: Preferences.downloadOnAdd)
        let savedMode = defaults.object(forKey: Preferences.deliveryMode)
        defer {
            defaults.set(savedDownload, forKey: Preferences.downloadOnAdd)
            defaults.set(savedMode, forKey: Preferences.deliveryMode)
        }
        defaults.set(true, forKey: Preferences.downloadOnAdd)
        defaults.set(DeliveryMode.pasteText.rawValue, forKey: Preferences.deliveryMode)
        let markdown = "# Synthetic hand-off\n\n- chart.png — download-needed\n"
        let file = Attachment(key: "chart", id: "file-chart", name: "chart.png", label: "chart.png", turn: 1,
                              messageId: "turn", line: 2, check: -1)
        let turn = TurnInfo(id: "turn", role: "user", position: 1, preview: "Synthetic hand-off",
                            sha256: String(repeating: "a", count: 64), files: [file.key])
        let captured = Prepared(revision: UUID(), page: "https://chatgpt.com/c/file-wait", markdown: markdown,
                                title: "Synthetic hand-off", turns: 1, files: 1, verification: "partial", issues: [],
                                attachments: [file], verifiedWithFiles: false, turnList: [turn])
        let bar = HandoffBar()
        let log = DeliveryLog(file: nil, remember: { false }, retentionDays: { 30 })
        bar.log = log
        bar.isCurrent = { $0.revision == captured.revision }
        var reply: ((String?) -> Void)?
        bar.downloadFiles = { keys, done in
            self.check(keys == [file.key], "Add asks for the selected attachment")
            reply = done
        }
        let view = bar.view
        bar.show(.ready(captured))
        bar.select(target.choice)
        func button(in view: NSView, matching: (NSButton) -> Bool) -> NSButton? {
            if let control = view as? NSButton, matching(control) { return control }
            for child in view.subviews { if let control = button(in: child, matching: matching) { return control } }
            return nil
        }
        for _ in 0..<20 where bar.target == nil { await pause() }
        let add = button(in: view) { $0.title.hasPrefix("Add to ") }
        check(add?.isEnabled == true, "Add is enabled for the synthetic window")
        add?.performClick(nil)
        for _ in 0..<20 where reply == nil { await pause() }
        let useFiles = button(in: view) { $0.title == "Add with Existing Files" }
        check(reply != nil && useFiles != nil, "Add exposes a choice while the fixture holds its download response")
        let before = await command("snapshot")
        check(before["A"] == "Synthetic draft A.", "the draft is untouched while Add is waiting")
        let start = Date()
        if skipWaiting {
            useFiles?.performClick(nil)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reply?("The synthetic response arrived.") }
        }
        for _ in 0..<30 where log.records.first?.state != .composerInserted { await pause() }
        let drafts = await command("snapshot")
        let expected = "Synthetic draft A.\n\n" + markdown
        check(exact(drafts["A"], expected) && drafts["B"] == "Synthetic draft B.", skipWaiting
              ? "Add writes the file reference into the selected draft before the download returns"
              : "the normal callback also writes into the selected draft only")
        if let receipt = log.records.first, receipt.state == .composerInserted {
            let choice = skipWaiting ? "Add with Existing Files" : "wait for a delayed file callback"
            print("TIMING: synthetic \(choice) to confirmed draft \(Int(receipt.updatedAt.timeIntervalSince(start) * 1000)) ms")
        }
        reply?("The synthetic download finished later.")
        let after = await command("snapshot")
        check(log.records.count == 1 && log.records.first?.state == .composerInserted && exact(after["A"], expected),
              "the late file callback cannot insert a second time or change the receipt")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard AXIsProcessTrusted() else {
            end(2, "NOT RUN: this test runner lacks Accessibility access; no permission was requested."); return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [CommandLine.arguments[2]]
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: CommandLine.arguments[1]), configuration: configuration) { app, error in
            DispatchQueue.main.async {
                guard let app, error == nil else { self.end(1, "Could not launch synthetic app"); return }
                self.fixture = app
                let directory = URL(fileURLWithPath: CommandLine.arguments[2])
                DispatchQueue.global().async {
                    let input = FileHandle(forWritingAtPath: directory.appendingPathComponent("requests").path)
                    let output = FileHandle(forReadingAtPath: directory.appendingPathComponent("responses").path)
                    DispatchQueue.main.async {
                        guard let input, let output else { self.end(1, "Could not open synthetic app pipes"); return }
                        self.input = input; self.output = output
                        Task { @MainActor in await self.run() }
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self.end(1, "Accessibility fixture timed out") }
    }

    @MainActor func run() async {
        clipboard = NSPasteboard.general.pasteboardItems?.map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        } ?? []
        var selected = await select()
        var result = await append(selected)
        var drafts = await command("snapshot")
        check(result.1, "real AX insertion and exact readback (\(result.0))")
        check(NSWorkspace.shared.frontmostApplication?.processIdentifier != fixture.processIdentifier, "append never activates the target app")
        check(exact(drafts["A"], "Synthetic draft A.\n\nOriginal **Markdown** 中文 ✓\n"), "fixture independently confirms preserved draft and exact Unicode Markdown")
        check(drafts["B"] == "Synthetic draft B.", "same-title other window unchanged")

        selected = await select()
        let rich = await command("rich", focus: true)
        check(rich["richA"]?.contains("attachment:") == true && rich["richA"]?.contains("link:") == true, "rich fixture contains real attachment and link")
        result = await append(selected)
        drafts = await command("snapshot")
        check(result.1 && exact(drafts["A"], rich["A"]! + "\n\nOriginal **Markdown** 中文 ✓\n"), "rich draft text is appended exactly")
        check(drafts["richA"] == rich["richA"], "existing attachment, link and bold span survive append")

        selected = await select()
        let racedRich = await command("rich", focus: true)
        _ = await command("selection-race")
        result = await append(selected)
        drafts = await command("snapshot")
        check(drafts["selectionRaceA"] == "true", "selection changes during final AXValue read")
        check(!result.1 && drafts["A"] == racedRich["A"] && drafts["richA"] == racedRich["richA"], "late selected text is never replaced; rich draft unchanged")

        selected = await select()
        result = await append(selected, during: { _ = await self.command("draft", text: "Updated synthetic draft 🧪 e\u{301}.") })
        drafts = await command("snapshot")
        check(result.1 && exact(drafts["A"], "Updated synthetic draft 🧪 e\u{301}.\n\nOriginal **Markdown** 中文 ✓\n"), "latest draft and UTF-16 insertion offset preserve emoji and combining marks")

        selected = await select()
        _ = await command("normalize-insertion")
        result = await append(selected, text: "e\u{301}")
        drafts = await command("snapshot")
        check(exact(drafts["A"], "Synthetic draft A.\n\né"), "fixture normalizes inserted text")
        check(!result.1 && result.0.contains("Check the draft"), "normalization cannot receive an exact insertion receipt")

        // An app remembered as ignoring AX writes is pasted into, still at the end: a selection at the
        // start of the draft is neither replaced nor pasted over.
        selected = await select()
        _ = await command("ignore-insertion")
        _ = await command("select-start", focus: true)
        let bundle = fixture.bundleIdentifier ?? ""
        UserDefaults.standard.set([bundle], forKey: ignoringKey)
        let before = NSPasteboard.general.string(forType: .string)
        result = await append(selected)
        drafts = await command("snapshot")
        check(drafts["A"]?.hasPrefix("Synthetic draft A.\n\nOriginal **Markdown**") == true,
              "a remembered paste-only app gets the text at the end, the selection kept (\(result.0))")
        check(NSPasteboard.general.string(forType: .string) == before, "the clipboard is put back after pasting")

        selected = await select()
        result = await append(selected, text: String(repeating: "x", count: maximumTextBytes + 1))
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "oversized context rejects without truncation or mutation")

        selected = await select()
        result = await append(selected, during: { _ = await self.command("focus", window: "B", focus: true) })
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A." && drafts["B"] == "Synthetic draft B.", "focus change rejects both writes")

        selected = await select()
        let preparedEditor = Composer(choice: selected.choice, editor: selected.editor, initialFocus: ComposerFocus(selected.choice.app))
        _ = await command("focus", window: "B", focus: true)
        result = await append(preparedEditor)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A." && drafts["B"] == "Synthetic draft B.",
              "a prepared editor refuses focus changes that happened before insertion started")

        await handoffWhileWaiting(skipWaiting: true)
        await handoffWhileWaiting(skipWaiting: false)

        selected = await select()
        result = await append(selected, during: { _ = await self.command("replace", focus: true) })
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "replaced editor rejects stale handle")

        selected = await select()
        _ = await command("rename", focus: true)
        result = await append(selected)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "renamed window rejects old selection")

        // A window whose focus is on something that takes no typing still has its one message box found.
        selected = await select()
        _ = await command("focus-button")
        check(inspectComposer(selected.choice).field.map { CFEqual($0, selected.editor) } == true,
              "focus on a button: the window's only message box is still found")
        result = await append(selected)
        drafts = await command("snapshot")
        check(result.1 && exact(drafts["A"], "Synthetic draft A.\n\nOriginal **Markdown** 中文 ✓\n"), "focus on a button: the text is added (\(result.0))")

        // A paste-only app with its focus on a button: the box is given focus, then pasted into.
        selected = await select()
        _ = await command("ignore-insertion")
        _ = await command("focus-button")
        UserDefaults.standard.set([fixture.bundleIdentifier ?? ""], forKey: ignoringKey)
        result = await append(selected)
        drafts = await command("snapshot")
        check(drafts["A"]?.hasPrefix("Synthetic draft A.\n\nOriginal **Markdown**") == true, "paste-only app, focus on a button: the box takes focus and the paste (\(result.0))")

        // The chosen window is not the app's focused one: its own box is found, and only it is written to.
        selected = await select()
        _ = await command("focus", window: "B", focus: true)
        check(inspectComposer(selected.choice).field.map { CFEqual($0, selected.editor) } == true,
              "another window focused: the chosen window's box is still found")
        result = await append(selected)
        drafts = await command("snapshot")
        check(result.1 && drafts["A"]?.hasSuffix("Original **Markdown** 中文 ✓\n") == true && drafts["B"] == "Synthetic draft B.",
              "another window focused: the text goes to the chosen window only (\(result.0))")

        selected = await select()
        _ = await command("readonly", focus: true)
        result = await append(selected)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "read-only editor rejects mutation")
        check(UserDefaults.standard.stringArray(forKey: ignoringKey)?.contains(fixture.bundleIdentifier ?? "") != true,
              "a field that took nothing does not mark its app as paste-only")

        selected = await select()
        result = await append(selected, source: false)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "source permit denial leaves draft unchanged")

        selected = await select()
        var current = true
        result = await append(selected, valid: { current }, during: { current = false })
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "cancellation before delayed write leaves draft unchanged")

        selected = await select()
        _ = await command("code", focus: true)
        result = await append(selected)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "code editor semantic rejection")

        selected = await select()
        _ = await command("close")
        result = await append(selected)
        drafts = await command("snapshot")
        check(!result.1 && drafts["A"] == "Synthetic draft A.", "closed window rejects stale selection")
        end(0, "PASS: \(checks) real Accessibility checks against synthetic app windows only.")
    }
}

@main enum TestMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AccessibilityRunner()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
