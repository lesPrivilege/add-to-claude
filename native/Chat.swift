import AppKit
import CryptoKit
import WebKit


private let chatHosts: Set<String> = ["chatgpt.com", "chat.openai.com"]
/// Hosts that sign-in may pass through. Anything else a link opens goes to the default browser.
private let signInHosts: Set<String> = ["chatgpt.com", "chat.openai.com", "auth.openai.com", "auth0.openai.com",
                                        "accounts.google.com", "appleid.apple.com", "login.microsoftonline.com",
                                        "login.live.com"]

/// The chat root (new chat), where a conversation URL is assigned only after the first reply starts.
func isChatRoot(_ url: URL?) -> Bool {
    guard pageKey(url) != nil, let path = url?.path else { return false }
    return path == "/" || path.range(of: #"^/g/[A-Za-z0-9_-]+/?$"#, options: .regularExpression) != nil
}

func pageKey(_ url: URL?) -> String? {
    guard let url, url.scheme == "https", let host = url.host, chatHosts.contains(host),
          url.user == nil, url.password == nil else { return nil }
    return "https://\(host)\(url.path)"
}

/// ChatGPT in the app's own persistent WebKit session, with the handoff bar beneath it.
/// The page observer runs in the page world; the compiler and bridge run in an isolated content world.
final class ChatController: NSViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSWindowDelegate {
    let bar = HandoffBar()
    let updateButton = UpdateButton()
    var openSettings: () -> Void = {}
    private let notice = Notice()
    /// Set once the user has read the sign-in note or a conversation has loaded (so they are signed in).
    private static let signInNoteKey = "SignInNoteSeen"
    private var web: WKWebView!
    private lazy var back = iconButton("back", "Back", #selector(goBack), self)
    private lazy var pin = iconButton("pin", "Keep open when switching apps", #selector(togglePin), self)
    private var urlObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var popups: [NSWindow] = []
    private(set) var panelOpen = false
    private var source = SourceState.waiting
    /// The preparation the bar shows, kept while a reply streams in the same conversation.
    var prepared: Prepared? { source.prepared }
    private var fileLinks: [String: FileLink] = [:]
    /// Files ChatGPT answered as not found or gone: a task's sandbox files expire with it, and asking again cannot bring them back.
    private var goneFiles = Set<String>()
    private lazy var fetcher = FileFetcher(web: web)
    private let scripts: URL?
    private let start: (WKWebView) -> Void

    /// `scripts` holds observer.js and bridge.js; tests pass their own folder and page.
    init(scripts: URL? = Bundle.main.url(forResource: "webkit", withExtension: nil),
         start: @escaping (WKWebView) -> Void = { $0.load(URLRequest(url: URL(string: "https://chatgpt.com/")!)) }) {
        self.scripts = scripts
        self.start = start
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let scripts = configuration.userContentController
        if let observer = script("observer"), let bridge = script("bridge") {
            // The bridge listens before the observer offers its private port.
            scripts.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            scripts.addUserScript(WKUserScript(source: observer, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            scripts.add(self, contentWorld: .defaultClient, name: "handoff")
        }
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 640), configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        // Before the page paints (a reload, a page whose tiles were dropped while hidden) the view shows
        // this, not white, in either appearance.
        web.underPageBackgroundColor = .windowBackgroundColor
        urlObservation = web.observe(\.url, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.pageMoved(to: view.url) }
        }
        backObservation = web.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
            DispatchQueue.main.async { self?.back.isEnabled = view.canGoBack }
        }
        bar.withFiles = { [weak self] prepared in self?.withFiles(prepared) ?? (prepared.markdown, "") }
        bar.fileRows = { [weak self] in self?.fileRows() ?? [] }
        bar.downloadFiles = { [weak self] ids, done in self?.downloadSelected(ids, done: done) ?? done() }
        bar.project = { [weak self] prepared, turns, note, done in
            guard let self else { return done(.failure("The panel closed.")) }
            self.project(prepared, turns: turns, note: note, done: done)
        }
        bar.isCurrent = { [weak self] candidate in
            guard let self, let prepared = self.prepared else { return false }
            return prepared.revision == candidate.revision && pageKey(self.web.url) == candidate.page
        }

        let column = NSStackView(views: [header(), notice, web, bar.view])
        if !UserDefaults.standard.bool(forKey: Self.signInNoteKey) {
            notice.show("This panel is its own browser, so ChatGPT will see a new device and may ask for a code and email you about a new sign-in. That is expected. You stay signed in after that.") {
                UserDefaults.standard.set(true, forKey: Self.signInNoteKey)
            }
        }
        column.orientation = .vertical
        column.spacing = 0
        for view in column.arrangedSubviews { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        // A web view has no natural size; without these the window shrinks to the bar's size.
        web.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        web.heightAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        preferredContentSize = NSSize(width: 480, height: 760)
        view = column
        start(web)
    }

    /// The panel's own controls, in the title bar's space: page navigation on the left, the panel on the right.
    private func header() -> NSView {
        let reload = iconButton("refresh", "Reload page", #selector(ChatController.reload), self)
        let browser = iconButton("external", "Open in your browser", #selector(openInBrowser), self)
        let screenshot = iconButton("preview", "Export Visible Chat…", #selector(exportVisibleChat), self)
        screenshot.image = NSImage(systemSymbolName: "camera", accessibilityDescription: nil) ?? screenshot.image
        let settings = iconButton("settings", "Settings", #selector(showSettings), self)
        let row = NSStackView(views: [back, reload, browser, screenshot, NSView(), updateButton, pin, settings])
        row.spacing = 2
        row.setCustomSpacing(6, after: updateButton)
        row.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
        row.heightAnchor.constraint(equalToConstant: 32).isActive = true
        preferencesChanged()
        return row
    }

    @objc func goBack() { web.goBack() }
    @objc func reload() {
        HandoffTrace.event("user-reload")
        web.reload()
    }
    @objc private func showSettings() { openSettings() }
    @objc private func togglePin() { Preferences.pinned.toggle() }

    @objc private func openInBrowser() {
        openExternally(web.url ?? URL(string: "https://chatgpt.com/")!)
    }

    @objc private func exportVisibleChat() {
        guard !panelOpen else { return }
        guard let page = pageKey(web.url), sourceConversationId(page) != nil else {
            return bar.imageExportStatus("Waiting for readable chat content.", success: false)
        }
        panelOpen = true
        captureVisibleChat(page: page) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let reason):
                self.panelOpen = false
                self.bar.imageExportStatus(reason, success: false)
            case .success(let export, let title):
                let panel = NSOpenPanel()
                panel.level = aboveChatPanel
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.prompt = "Export"
                panel.message = "Choose a folder for the captured Markdown and any visible images."
                panel.begin { [weak self] response in
                    guard let self else { return }
                    self.panelOpen = false
                    guard response == .OK, let parent = panel.url else { return }
                    do {
                        let folder = try export.save(in: parent, title: title)
                        self.bar.imageExportStatus("Saved \(folder.lastPathComponent).", success: true)
                    } catch {
                        self.bar.imageExportStatus("Could not save the image export.", success: false)
                    }
                }
            }
        }
    }

    enum VisibleCapture {
        case success(RenderedImageExport, title: String)
        case failure(String)
    }

    /// The bridge reads the Markdown and image positions together. One WebKit snapshot provides
    /// the pixels, with a second position check to detect scrolling, navigation or a layout shift.
    func captureVisibleChat(page: String, done: @escaping (VisibleCapture) -> Void) {
        let changed = "The page moved during capture. Try again with the images in view."
        guard pageKey(web.url) == page else { return done(.failure(changed)) }
        web.callAsyncJavaScript("return addToClaudeStartVisibleExport(page)", arguments: ["page": page],
                                in: nil, in: .defaultClient) { [weak self] result in
            guard let self, pageKey(self.web.url) == page else { return done(.failure(changed)) }
            guard case .success(let value) = result,
                  let body = value as? [String: Any], let frozen = parseReady(body, page: page),
                  let token = body["token"] as? Int,
                  let rawRegions = body["regions"],
                  let regions = RenderedImageRegion.read(rawRegions, turns: frozen.turns) else {
                return done(.failure("There are no readable turns on the visible page."))
            }
            let markdown = self.withFiles(frozen).0
            let finish = { [weak self] (bitmap: CGImage?) in
                guard let self, pageKey(self.web.url) == page else { return done(.failure(changed)) }
                self.web.callAsyncJavaScript("return addToClaudeFinishVisibleExport(page, token)",
                                             arguments: ["page": page, "token": token], in: nil,
                                             in: .defaultClient) { [weak self] result in
                    guard let self, pageKey(self.web.url) == page, case .success(let value) = result,
                          RenderedImageRegion.read(value, turns: frozen.turns) == regions else {
                        return done(.failure(changed))
                    }
                    guard let export = RenderedImageExport(markdown: markdown, screenshot: bitmap, regions: regions) else {
                        return done(.failure("The visible images could not be cropped."))
                    }
                    done(.success(export, title: frozen.title))
                }
            }
            guard !regions.isEmpty else { return finish(nil) }
            let config = WKSnapshotConfiguration()
            config.rect = self.web.bounds
            config.snapshotWidth = NSNumber(value: min(1000, self.web.bounds.width))
            config.afterScreenUpdates = false
            self.web.takeSnapshot(with: config) { image, _ in
                finish(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
    }

    /// Clears only WebKit's caches (memory, disk, fetch), then reloads. Cookies and site storage stay,
    /// so the sign-in survives; downloaded files and settings are not WebKit data at all.
    func clearWebCache() {
        let types: Set<String> = [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeFetchCache,
                                  WKWebsiteDataTypeOfflineWebApplicationCache]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            HandoffTrace.event("web-cache-cleared")
            self?.web.reload()
        }
    }

    /// Clears the panel's own cookies and site data, then shows ChatGPT's sign-in page.
    func signOut() {
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            self?.fileLinks.removeAll()
            self?.goneFiles.removeAll()
            self?.saved.clear()
            self?.set(.waiting)
            self?.web.load(URLRequest(url: URL(string: "https://chatgpt.com/")!))
        }
    }

    func preferencesChanged() {
        let pinned = Preferences.pinned
        pin.image = glyph(pinned ? "pinned" : "pin")
        pin.contentTintColor = pinned ? .controlAccentColor : nil
        pin.toolTip = pinned ? "Pinned: stays open when you switch apps" : "Keep open when switching apps"
        pin.setAccessibilityValue(pinned ? "on" : "off")
    }

    private func script(_ name: String) -> String? {
        scripts.flatMap { try? String(contentsOf: $0.appendingPathComponent(name + ".js"), encoding: .utf8) }
    }

    /// Whether a login, preview, save or file panel of ours is in front, so the chat must stay shown.
    var keepsPanelOpen: Bool {
        panelOpen || bar.panelOpen || popups.contains { $0.isVisible }
    }

    // MARK: source

    private func set(_ state: SourceState) {
        // Each change of what the bar shows, by case name only: a bar stuck waiting or unavailable before a
        // manual reload then shows in the log, with how long it waited.
        let name = state.name
        if name != source.name || state.prepared?.page != source.prepared?.page {
            HandoffTrace.event("source=\(name) after=\(Int(Date().timeIntervalSince(sourceSince)))s")
            sourceSince = Date()
        }
        source = state
        bar.show(state)
    }
    private var sourceSince = Date()

    private func pageMoved(to url: URL?) { set(source.moved(to: pageKey(url))) }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, message.world == .defaultClient, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              chatHosts.contains(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any], let kind = body["kind"] as? String,
              let page = pageKey(URL(string: body["page"] as? String ?? "")),
              page.hasPrefix("https://\(message.frameInfo.securityOrigin.host)/") else { return }
        switch kind {
        case "ready":
            if !UserDefaults.standard.bool(forKey: Self.signInNoteKey) {
                UserDefaults.standard.set(true, forKey: Self.signInNoteKey)
                notice.dismiss()
            }
            // A late answer for a conversation the panel has already left is not the one on screen.
            guard page == pageKey(web.url) || isChatRoot(web.url) else { return }
            guard let prepared = parseReady(body, page: page) else {
                return set(.unavailable("This conversation could not be read."))
            }
            set(source.received(prepared))
        case "file":
            // A link the page itself requested for one of its files; only https on ChatGPT's own hosts.
            guard let id = body["id"] as? String, let text = body["url"] as? String, let url = URL(string: text),
                  url.scheme == "https", let host = url.host,
                  chatHosts.contains(host) || host.hasSuffix(".oaiusercontent.com") else {
                return HandoffTrace.event("file-link-refused")
            }
            guard let page = pageKey(URL(string: body["page"] as? String ?? "")) else { return }
            let key = id + "|" + (body["messageId"] as? String ?? "")
            fileLinks[key] = FileLink(url: url, name: body["name"] as? String ?? "", seen: Date(), page: page)
            goneFiles.remove(key)
            settle(key)
        case "shape":
            Diagnostics.lastShape = (body["lines"] as? [String] ?? []).prefix(2000).map { safeLabel($0, limit: 600) }
        case "file-missing":
            // The page's answer by fixed name or HTTP status only, so a changed file endpoint shows in the log.
            let status = body["status"] as? String ?? ""
            HandoffTrace.event("file-link-missing status=" + (status.range(of: "^[a-z0-9-]{1,20}$", options: .regularExpression) != nil ? status : "other"))
            let key = (body["id"] as? String ?? "") + "|" + (body["messageId"] as? String ?? "")
            if ["404", "410"].contains(status) { goneFiles.insert(key) }
            settle(key)
        // A reply, or the page loading this conversation again, keeps what is on the bar until the next result.
        case "changed", "replying": set(source.updating(kind, on: page))
        case "invalid": set(.unavailable(safeLabel(body["message"] as? String ?? "", limit: 160)))
        case "unavailable": set(source.failed("Waiting for readable chat content.", on: page,
                                              refetch: body["refetch"] as? Bool == true))
        default: break
        }
    }

    // MARK: some turns

    /// Asks the compiler, in the isolated world, for these turns of the conversation on screen. It
    /// answers only when each turn still has the hash shown, on the same page; the result is checked here.
    func project(_ prepared: Prepared, turns: [TurnInfo], note: String,
                 done: @escaping (ProjectionResult) -> Void) {
        guard self.prepared?.revision == prepared.revision, !turns.isEmpty else { return done(.failure("The conversation changed.")) }
        web.callAsyncJavaScript("return addToClaudeProject(page, turns, note)",
                                arguments: ["page": prepared.page, "turns": turns.map { ["id": $0.id, "sha256": $0.sha256] }, "note": note],
                                in: nil, in: .defaultClient) { [weak self] outcome in
            guard let self, self.prepared?.revision == prepared.revision else { return done(.failure("The conversation changed.")) }
            guard case .success(let value) = outcome, let body = value as? [String: Any] else {
                return done(.failure("These turns could not be prepared."))
            }
            if let error = body["error"] as? String { return done(.failure(safeLabel(error, limit: 160))) }
            guard let text = parseProjection(body, turns: turns.count) else {
                return done(.failure("These turns could not be prepared."))
            }
            done(.success(text))
        }
    }

    // MARK: files

    private let saved = SavedFiles.shared

    private func savedFile(_ file: Attachment, on page: String) -> (path: URL, sha256: String)? {
        saved.copy(page: page, file: file.id + "|" + file.messageId)
    }

    private func withFiles(_ prepared: Prepared) -> (String, String) {
        linkFiles(prepared, copies: Dictionary(uniqueKeysWithValues: prepared.attachments.compactMap { file in
            savedFile(file, on: prepared.page).map { (file.key, $0) }
        }))
    }

    /// The page's link for a file: the one fetched for this file in this message, or the page's own
    /// fetch by its file id, or by name when only one file in the conversation has that name. Only links
    /// fetched on this conversation's page count: sandbox paths and names repeat across conversations.
    /// Links last minutes.
    private func link(for file: Attachment) -> FileLink? {
        guard let prepared else { return nil }
        return chooseLink(fileLinks, for: file, on: prepared.page,
                          nameIsUnique: prepared.attachments.filter { $0.name == file.name }.count == 1)
    }

    private func fileRows() -> [FileRow] {
        guard let prepared else { return [] }
        return prepared.attachments.map { file in
            FileRow(id: file.key, name: file.name, turn: file.turn, saved: savedFile(file, on: prepared.page)?.path)
        }
    }

    /// Links the page has been asked for, and who is waiting on which of them.
    private var requested = Set<String>()
    private var waiters: [(id: UUID, keys: Set<String>, done: () -> Void)] = []

    /// Asks the page for fresh links to these files, the way it asks when the user opens one.
    /// Calls back when each has answered, or after 30 s.
    private func resolveLinks(_ files: [Attachment], done: @escaping () -> Void) {
        let missing = files.filter { link(for: $0) == nil }
        guard !missing.isEmpty else { return done() }
        let keys = Set(missing.map { $0.id + "|" + $0.messageId })
        let ask = missing.filter { !requested.contains($0.id + "|" + $0.messageId) }
        requested.formUnion(keys)
        let waiter = UUID()
        waiters.append((waiter, keys, done))
        if !ask.isEmpty {
            web.callAsyncJavaScript("addToClaudeResolve(files)", arguments: ["files": ask.map { ["id": $0.id, "messageId": $0.messageId] }],
                                    in: nil, in: .defaultClient) { _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, let index = self.waiters.firstIndex(where: { $0.id == waiter }) else { return }
            let late = self.waiters.remove(at: index)
            self.requested.subtract(late.keys)
            late.done()
        }
    }

    /// One file's link arrived, or the page could not get it.
    private func settle(_ key: String) {
        requested.remove(key)
        for index in waiters.indices { waiters[index].keys.remove(key) }
        let ready = waiters.filter(\.keys.isEmpty)
        waiters.removeAll { $0.keys.isEmpty }
        ready.forEach { $0.done() }
    }

    /// Downloads the chosen files that are not saved yet into the conversation's folder.
    private func downloadSelected(_ keys: [String], done: @escaping () -> Void) {
        guard let prepared else { return done() }
        let wanted = prepared.attachments.filter { keys.contains($0.key) && savedFile($0, on: prepared.page) == nil }
        guard !wanted.isEmpty else { return done() }
        resolveLinks(wanted) { [weak self] in self?.download(wanted, of: prepared, done: done) ?? done() }
    }

    private func download(_ wanted: [Attachment], of prepared: Prepared, done: @escaping () -> Void) {
        let items = wanted.compactMap { file in link(for: file).map { FileFetcher.Item(key: file.key, link: FileLink(url: $0.url, name: file.name, seen: $0.seen)) } }
        let gone = wanted.filter { link(for: $0) == nil && goneFiles.contains($0.id + "|" + $0.messageId) }.count
        guard !items.isEmpty else {
            bar.filesChanged(gone == wanted.count
                ? "ChatGPT no longer has \(wanted.count == 1 ? wanted[0].name : "these \(wanted.count) files"): a task's files expire after it ends."
                : "No download link for \(wanted.count == 1 ? wanted[0].name : "\(wanted.count) files"). Open it once in the chat, then try again.")
            return done()
        }
        fetcher.fetch(items, into: FilesFolder.folder(for: prepared.title)) { [weak self] outcomes in
            guard let self else { return }
            for file in wanted {
                if let outcome = outcomes[file.key], let path = outcome.path, let hash = outcome.sha256 {
                    self.saved.saved(page: prepared.page, file: file.id + "|" + file.messageId, path: path, sha256: hash)
                }
            }
            let failed = outcomes.values.compactMap(\.problem)
            // Fixed phrases from the fetcher, never a name or path.
            for problem in Set(failed) { HandoffTrace.event("file-download-failed problem=\(problem.replacingOccurrences(of: " ", with: "-"))") }
            if wanted.count > items.count { HandoffTrace.event("file-download-unlinked count=\(wanted.count - items.count)") }
            let unlinked = wanted.count - items.count
            self.bar.filesChanged((failed.isEmpty ? "\(outcomes.count) file\(outcomes.count == 1 ? "" : "s") saved."
                                   : "\(outcomes.count - failed.count) saved; \(failed.count) failed: \(failed[0]).")
                                  + (unlinked > 0 ? (gone == unlinked ? " \(unlinked) no longer on ChatGPT." : " \(unlinked) had no download link.") : ""))
            done()
        }
    }

    // MARK: navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        if action.shouldPerformDownload { return decisionHandler(.download) }
        guard action.targetFrame?.isMainFrame != false else {
            return decisionHandler(["https", "about", "blob", "data"].contains(url.scheme ?? "") ? .allow : .cancel)
        }
        // Top-level pages stay on ChatGPT and its sign-in hosts; anything else is the user's browser's job.
        if url.scheme == "https", let host = url.host, signInHosts.contains(host) { return decisionHandler(.allow) }
        if url.scheme == "about" && webView !== web { return decisionHandler(.allow) }
        openExternally(url)
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // Google does not allow its sign-in in embedded browsers. Say so plainly instead of working around it.
        if let url = response.response.url, url.host == "accounts.google.com",
           (response.response as? HTTPURLResponse)?.statusCode == 403 || url.absoluteString.contains("disallowed_useragent") {
            notice.show("Google sign-in is not available inside this panel. Sign in to ChatGPT with your email and password instead.")
        }
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    /// A new document replaces what was read. Only once it commits: a navigation that becomes a download,
    /// or fails before committing, leaves the page (and what it showed) as it was.
    /// A page that did not load, by error domain and code only (a network timeout, an offline Mac).
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }
        let error = error as NSError
        HandoffTrace.event("page-load-failed domain=\(error.domain) code=\(error.code)")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === web else { return }
        let error = error as NSError
        HandoffTrace.event("page-failed domain=\(error.domain) code=\(error.code)")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === web { set(.waiting) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        HandoffTrace.event("web-content-process-terminated")
        guard webView === web else { return }
        set(.unavailable("The page stopped. Use Reload to reopen it."))
    }

    /// The panel is about to show.
    func willShow() {
        bar.willShow()
        web.evaluateJavaScript("addToClaudeReadVisible?.()", in: nil, in: .defaultClient) { _ in }
    }

    /// Only web links leave the app, and only to the default browser. Other schemes are dropped.
    private func openExternally(_ url: URL) {
        if url.scheme == "https" || url.scheme == "http" { NSWorkspace.shared.open(url) }
    }

    // Sign-in may open a popup; it keeps this session. Other new windows open in the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        guard url.scheme == "about" || (url.scheme == "https" && url.host.map(signInHosts.contains) == true) else {
            openExternally(url)
            return nil
        }
        let popup = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 680), configuration: configuration)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        let window = NSWindow(contentRect: popup.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Sign in"
        window.contentView = popup
        window.isReleasedWhenClosed = false
        window.center()
        window.level = .floating
        window.delegate = self
        popups.append(window)
        window.makeKeyAndOrderFront(nil)
        return popup
    }

    func windowWillClose(_ notification: Notification) {
        popups.removeAll { $0 === notification.object as? NSWindow }
    }

    func webViewDidClose(_ webView: WKWebView) {
        popups.removeAll { window in
            guard window.contentView === webView else { return false }
            window.close()
            return true
        }
    }

    // MARK: files

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.level = aboveChatPanel
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panelOpen = true
        panel.begin { [weak self] response in
            self?.panelOpen = false
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    /// The page's own downloads go straight into the conversation's folder. When exactly one file in
    /// that conversation has the downloaded name, Add can then point at it.
    private var pageDownloads: [ObjectIdentifier: (path: URL, name: String, prepared: Prepared?)] = [:]

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let folder = FilesFolder.folder(for: prepared?.title ?? "ChatGPT")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            bar.filesChanged("The files folder is not writable. Choose another in Settings.")
            return completionHandler(nil)
        }
        let path = freePath(in: folder, for: safeFileName(suggestedFilename, fallback: "download"))
        pageDownloads[ObjectIdentifier(download)] = (path, suggestedFilename, prepared)
        completionHandler(path)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let (written, name, prepared) = pageDownloads.removeValue(forKey: ObjectIdentifier(download)),
              let hash = sha256(of: written) else { return }
        let path = reuseIdentical(written, sha256: hash, name: safeFileName(name, fallback: "download"))
        if let prepared, case let matches = prepared.attachments.filter({ $0.name == name }), matches.count == 1 {
            saved.saved(page: prepared.page, file: matches[0].id + "|" + matches[0].messageId, path: path, sha256: hash)
        }
        bar.filesChanged("Saved \(path.lastPathComponent) to the files folder.")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard pageDownloads.removeValue(forKey: ObjectIdentifier(download)) != nil else { return }
        bar.filesChanged("The download failed. Try it again in the chat.")
    }
}
