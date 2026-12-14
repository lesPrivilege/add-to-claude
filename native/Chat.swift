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
    guard pageKey(url) != nil, let path = url?.path(percentEncoded: true) else { return false }
    return path.isEmpty || path == "/" || path.range(of: #"^/g/[A-Za-z0-9_-]{1,200}/?$"#, options: .regularExpression) != nil
}

func capturePageKey(_ url: URL?) -> String? {
    guard let page = pageKey(url), sourceConversationId(page) != nil || isChatRoot(url) else { return nil }
    return page
}

func pageKey(_ url: URL?) -> String? {
    guard let url, url.scheme == "https", let host = url.host, chatHosts.contains(host),
          url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
    let path = url.path(percentEncoded: true)
    return "https://\(host)\(path.isEmpty ? "/" : path)"
}

/// Source pages are stable references. A download request or its signed URL is not a source page.
func downloadSourcePage(_ url: URL?) -> String? {
    guard let url, pageKey(url) != nil, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.percentEncodedPath.utf8.count <= 2048 else { return nil }
    components.query = nil
    components.fragment = nil
    return components.string
}

/// ChatGPT in the app's own persistent WebKit session, with the handoff bar beneath it.
/// The page observer runs in the page world; the compiler and bridge run in an isolated content world.
final class ChatController: NSViewController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, NSWindowDelegate, NSPopoverDelegate {
    let bar = HandoffBar()
    let updateButton = UpdateButton()
    var openSettings: () -> Void = {}
    private let notice = Notice()
    /// Set once the user has read the sign-in note or a conversation has loaded (so they are signed in).
    private static let signInNoteKey = "SignInNoteSeen"
    private let webContainer = NSView()
    private var web: WKWebView?
    private lazy var back = iconButton("back", "Back", #selector(goBack), self)
    private lazy var downloadsButton = iconButton("download", "Downloaded files…", #selector(showDownloads), self)
    private lazy var pin = iconButton("pin", "Keep open when switching apps", #selector(togglePin), self)
    private var urlObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var popups: [NSWindow] = []
    private(set) var panelOpen = false
    private var isPanelVisible = false
    private var hasMountedOnce = false
    private var lastURL = URL(string: "https://chatgpt.com/")!
    private var hibernationWork: DispatchWorkItem?
    private var hibernationGeneration = 0
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var sleepObserver: NSObjectProtocol?
    private var source = SourceState.waiting
    /// Session-only in-memory LRU of at most 3 prepared conversations (capped at 4 MiB total),
    /// cleared on hibernation. Never written to disk.
    private var rememberedPrepared: [String: Prepared] = [:]
    private var rememberedOrder: [String] = []
    private var processTerminated = false
    private var signingOut = false
    /// The preparation the bar shows, kept while a reply streams in the same conversation.
    var prepared: Prepared? { source.prepared }
    var isHibernated: Bool { web == nil }
    var isReplying: Bool {
        switch source {
        case .replying, .ready(_, replying: true): return true
        default: return false
        }
    }
    var isDownloading: Bool { !pageDownloads.isEmpty || (fetcher?.isBusy ?? false) || !waiters.isEmpty }
    var canHibernate: Bool {
        web != nil && !signingOut && !Preferences.pinned && !keepsPanelOpen && !bar.busy && !isReplying && !isDownloading
    }
    private var fileLinks: [String: [String: FileLink]] = [:]
    /// Files ChatGPT answered as not found or gone: a task's sandbox files expire with it, and asking again cannot bring them back.
    private var goneFiles: [String: Set<String>] = [:]
    private var fetcher: FileFetcher?
    private let scripts: URL?
    private let eagerLoad: Bool
    private let start: (WKWebView) -> Void
    private let downloadFolder: (String) -> URL

    /// `scripts` holds observer.js and bridge.js; tests pass their own folder and page.
    init(scripts: URL? = Bundle.main.url(forResource: "webkit", withExtension: nil),
         downloadFolder: @escaping (String) -> URL = FilesFolder.folder(for:),
         eagerLoad: Bool = true,
         start: @escaping (WKWebView) -> Void = { $0.load(URLRequest(url: URL(string: "https://chatgpt.com/")!)) }) {
        self.scripts = scripts
        self.downloadFolder = downloadFolder
        self.eagerLoad = eagerLoad
        self.start = start
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        hibernationWork?.cancel()
        memoryPressureSource?.cancel()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }

    override func loadView() {
        bar.onWorkFinished = { [weak self] in self?.scheduleHibernationIfIdle() }
        bar.retryCapture = { [weak self] page in self?.retryCapture(on: page) }
        bar.captureVisible = { [weak self] page, done in
            guard let self, let web = self.web, page == pageKey(web.url) else { return done(false) }
            web.callAsyncJavaScript("return globalThis.addToClaudeCaptureVisible?.(page) === true",
                                    arguments: ["page": page], in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result else { return done(false) }
                done(value as? Bool == true)
            }
        }
        bar.withFiles = { [weak self] prepared, folder in self?.withFiles(prepared, relativeTo: folder) ?? (prepared.document, "") }
        bar.selectedDownloads = { [weak self] prepared in self?.selectedDownloads(for: prepared.page) ?? [] }
        bar.fileRows = { [weak self] in self?.fileRows() ?? [] }
        bar.downloadFiles = { [weak self] ids, done in self?.downloadSelected(ids, done: done) ?? done(nil) }
        bar.project = { [weak self] prepared, turns, note, done in
            guard let self else { return done(.failure("The panel closed.")) }
            self.project(prepared, turns: turns, note: note, done: done)
        }
        bar.isCurrent = { [weak self] candidate in
            guard let self, let prepared = self.prepared else { return false }
            return prepared.revision == candidate.revision && pageKey(self.web?.url) == candidate.page
        }
        bar.checkProvisional = { [weak self] capture, done in
            guard let self, let web = self.web, let token = capture.provisionalToken, self.bar.isCurrent(capture) else { return done(false) }
            web.callAsyncJavaScript("return globalThis.addToClaudeCheckProvisional?.(page, token) === true",
                                    arguments: ["page": capture.page, "token": token.uuidString.lowercased()],
                                    in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.bar.isCurrent(capture), case .success(let value) = result else { return done(false) }
                done(value as? Bool == true)
            }
        }

        webContainer.wantsLayer = true
        webContainer.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        back.isEnabled = false

        let column = NSStackView(views: [header(), notice, webContainer, bar.view])
        if !UserDefaults.standard.bool(forKey: Self.signInNoteKey) {
            notice.show("This panel is its own browser, so ChatGPT will see a new device and may ask for a code and email you about a new sign-in. That is expected. You stay signed in after that.") {
                UserDefaults.standard.set(true, forKey: Self.signInNoteKey)
            }
        }
        column.orientation = .vertical
        column.spacing = 0
        for view in column.arrangedSubviews { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        webContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        // A web view has no natural size; without these the window shrinks to the bar's size.
        webContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        webContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        preferredContentSize = NSSize(width: 480, height: 760)
        view = PanelContainer(content: column)

        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            guard let self else { return }
            self.trimInactiveCaches()
            self.attemptAutomaticHibernation()
        }
        pressure.resume()
        memoryPressureSource = pressure

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.attemptAutomaticHibernation()
        }

        if eagerLoad { mountWebView() }
    }

    private func mountWebView() {
        guard web == nil else { return }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let userScripts = configuration.userContentController
        if let observer = script("observer"), let bridge = script("bridge") {
            // The bridge listens before the observer offers its private port.
            userScripts.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            userScripts.addUserScript(WKUserScript(source: observer, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            userScripts.add(self, contentWorld: .defaultClient, name: "handoff")
        }
        let nextWeb = WKWebView(frame: webContainer.bounds, configuration: configuration)
        nextWeb.translatesAutoresizingMaskIntoConstraints = false
        nextWeb.navigationDelegate = self
        nextWeb.uiDelegate = self
        nextWeb.allowsBackForwardNavigationGestures = true
        nextWeb.underPageBackgroundColor = .textBackgroundColor
        webContainer.addSubview(nextWeb)
        NSLayoutConstraint.activate([
            nextWeb.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            nextWeb.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            nextWeb.topAnchor.constraint(equalTo: webContainer.topAnchor),
            nextWeb.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
        ])
        web = nextWeb
        fetcher = FileFetcher(web: nextWeb) { [weak self] in self?.pageDownloadDestinations ?? [] }
        urlObservation = nextWeb.observe(\.url, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                guard let self, self.web === view else { return }
                self.pageMoved(to: view.url)
            }
        }
        backObservation = nextWeb.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                guard let self, self.web === view else { return }
                self.back.isEnabled = view.canGoBack
            }
        }
        if !hasMountedOnce {
            hasMountedOnce = true
            start(nextWeb)
        } else {
            nextWeb.load(URLRequest(url: lastURL))
        }
        HandoffTrace.event("web-woke")
    }

    /// Release the page and its capture state while keeping WebKit's persistent sign-in session.
    private func hibernateNow() {
        cancelHibernationTimer()
        guard let currentWeb = web else { return }
        if let url = currentWeb.url, pageKey(url) != nil { lastURL = url }
        assert(!isDownloading)
        fetcher = nil
        urlObservation?.invalidate()
        urlObservation = nil
        backObservation?.invalidate()
        backObservation = nil
        currentWeb.stopLoading()
        currentWeb.setAllMediaPlaybackSuspended(true)
        let controller = currentWeb.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "handoff", contentWorld: .defaultClient)
        controller.removeAllUserScripts()
        currentWeb.navigationDelegate = nil
        currentWeb.uiDelegate = nil
        currentWeb.removeFromSuperview()
        web = nil
        back.isEnabled = false
        processTerminated = false
        fileLinks.removeAll()
        goneFiles.removeAll()
        rememberedPrepared.removeAll()
        rememberedOrder.removeAll()
        set(.waiting)
        HandoffTrace.event("web-hibernated")
    }

    private func cancelHibernationTimer() {
        hibernationGeneration &+= 1
        hibernationWork?.cancel()
        hibernationWork = nil
    }

    private func scheduleHibernationIfIdle() {
        cancelHibernationTimer()
        let delay = HibernateDelay.current.seconds
        guard canHibernate, !isPanelVisible, delay > 0 else { return }
        let work = DispatchWorkItem { [weak self] in self?.attemptAutomaticHibernation() }
        hibernationWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func attemptAutomaticHibernation() {
        guard !isPanelVisible, HibernateDelay.current.seconds > 0 else { return }
        sleepPage(retryIfReplying: true) { _ in }
    }

    func sleepPage(retryIfReplying: Bool = false, completion: @escaping (String?) -> Void) {
        guard canHibernate, let web, !web.isLoading else {
            return completion("The chat page is busy or pinned.")
        }
        cancelHibernationTimer()
        let generation = hibernationGeneration
        let url = web.url
        web.callAsyncJavaScript("return globalThis.addToClaudeDraftState?.()",
                                in: nil, in: .defaultClient) { [weak self, weak web] result in
            guard let self, let web, self.web === web, self.hibernationGeneration == generation,
                  self.canHibernate, !web.isLoading, web.url == url else {
                return completion("The chat page changed before it could sleep.")
            }
            let state = (try? result.get()) as? String
            if state == "busy" {
                if retryIfReplying { self.scheduleHibernationIfIdle() }
                return completion("The chat page is still replying.")
            }
            guard state == "empty" else {
                return completion("The page is keeping your draft or its composer could not be checked.")
            }
            self.hibernateNow()
            completion(nil)
        }
    }

    private func trimInactiveCaches(now: Date = Date(), discardPrepared: Bool = true) {
        let current = pageKey(web?.url)
        if discardPrepared {
            rememberedOrder.removeAll { $0 != current }
            rememberedPrepared = rememberedPrepared.filter { $0.key == current }
        }
        for (page, links) in fileLinks {
            let fresh = links.filter { now.timeIntervalSince($0.value.seen) < 240 }
            if fresh.isEmpty { fileLinks.removeValue(forKey: page) }
            else { fileLinks[page] = fresh }
        }
        if fileLinks.count > 6 {
            for key in Array(fileLinks.keys) where key != current { fileLinks.removeValue(forKey: key) }
        }
        if goneFiles.count > 6 {
            for key in Array(goneFiles.keys) where key != current { goneFiles.removeValue(forKey: key) }
        }
    }

    /// The panel's own controls, in the title bar's space: page navigation on the left, the panel on the right.
    private func header() -> NSView {
        let reload = iconButton("refresh", "Reload page", #selector(ChatController.reload), self)
        let browser = iconButton("external", "Open in your browser", #selector(openInBrowser), self)
        let screenshot = iconButton("camera", "Export Visible Chat…", #selector(exportVisibleChat), self)
        let settings = iconButton("settings", "Settings", #selector(showSettings), self)
        let divider = toolbarDivider()
        let row = NSStackView(views: [back, reload, browser, divider, screenshot, downloadsButton, NSView(), updateButton, pin, settings])
        row.alignment = .centerY
        row.spacing = 2
        row.setCustomSpacing(6, after: browser)
        row.setCustomSpacing(6, after: divider)
        row.setCustomSpacing(6, after: updateButton)
        row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        row.heightAnchor.constraint(equalToConstant: 36).isActive = true
        preferencesChanged()
        return SurfaceBar(role: .header, border: .bottom, content: row)
    }

    @objc func goBack() { web?.goBack() }
    @objc func reload() {
        HandoffTrace.event("user-reload")
        if web == nil { mountWebView() }
        else { web?.reload() }
    }
    @objc private func showSettings() { openSettings() }
    @objc private func togglePin() { Preferences.pinned.toggle() }

    @objc private func openInBrowser() {
        openExternally(web?.url ?? lastURL)
    }

    @objc private func exportVisibleChat() {
        guard !panelOpen else { return }
        guard let page = pageKey(web?.url), sourceConversationId(page) != nil else {
            return bar.saveStatus("Waiting for readable chat content.", success: false)
        }
        panelOpen = true
        captureVisibleChat(page: page) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let reason):
                self.panelOpen = false
                self.bar.saveStatus(reason, success: false)
            case .success(let export, let title):
                let panel = NSOpenPanel()
                panel.level = aboveChatPanel
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.directoryURL = FilesFolder.root
                panel.prompt = "Export"
                panel.message = "Choose a folder for the captured Markdown and any visible images."
                panel.begin { [weak self] response in
                    guard let self else { return }
                    self.panelOpen = false
                    guard response == .OK, let parent = panel.url else { return }
                    do {
                        let folder = try export.save(in: parent, title: title)
                        self.bar.saveStatus("Saved \(folder.lastPathComponent).", success: true)
                    } catch {
                        self.bar.saveStatus("Could not save the image export.", success: false)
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
        guard let web, pageKey(web.url) == page else { return done(.failure(changed)) }
        web.callAsyncJavaScript("return addToClaudeStartVisibleExport(page)", arguments: ["page": page],
                                in: nil, in: .defaultClient) { [weak self] result in
            guard let self, let web = self.web, pageKey(web.url) == page else { return done(.failure(changed)) }
            guard case .success(let value) = result,
                  let body = value as? [String: Any], let frozen = parseReady(body, page: page),
                  let token = body["token"] as? Int,
                  let rawRegions = body["regions"],
                  let regions = RenderedImageRegion.read(rawRegions, turns: frozen.turns) else {
                return done(.failure("There are no readable turns on the visible page."))
            }
            let document = self.withFiles(frozen).0
            let finish = { [weak self] (bitmap: CGImage?) in
                guard let self, let web = self.web, pageKey(web.url) == page else { return done(.failure(changed)) }
                web.callAsyncJavaScript("return addToClaudeFinishVisibleExport(page, token)",
                                        arguments: ["page": page, "token": token], in: nil,
                                        in: .defaultClient) { [weak self] result in
                    guard let self, pageKey(self.web?.url) == page, case .success(let value) = result,
                          RenderedImageRegion.read(value, turns: frozen.turns) == regions else {
                        return done(.failure(changed))
                    }
                    guard let export = RenderedImageExport(document: document, screenshot: bitmap, regions: regions) else {
                        return done(.failure("The visible images could not be cropped."))
                    }
                    done(.success(export, title: frozen.title))
                }
            }
            guard !regions.isEmpty else { return finish(nil) }
            let config = WKSnapshotConfiguration()
            config.rect = web.bounds
            config.snapshotWidth = NSNumber(value: min(1000, web.bounds.width))
            config.afterScreenUpdates = false
            web.takeSnapshot(with: config) { image, _ in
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
            self?.web?.reload()
        }
    }

    /// Clears the panel's own cookies and site data, then shows ChatGPT's sign-in page.
    func signOut() {
        guard !signingOut else { return }
        signingOut = true
        cancelHibernationTimer()
        downloadsPopover?.close()
        downloadedArtifacts.removeAll()
        includedDownloads.removeAll()
        rememberedPrepared.removeAll()
        rememberedOrder.removeAll()
        processTerminated = false
        lastURL = URL(string: "https://chatgpt.com/")!
        for key in Array(pageDownloads.keys) { pageDownloads[key]?.availableForSelection = false }
        let store = WKWebsiteDataStore.default()
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
            guard let self else { return }
            self.fileLinks.removeAll()
            self.goneFiles.removeAll()
            self.saved.clear()
            self.lastURL = URL(string: "https://chatgpt.com/")!
            self.signingOut = false
            self.set(.waiting)
            self.web?.load(URLRequest(url: self.lastURL))
        }
    }

    func preferencesChanged() {
        let pinned = Preferences.pinned
        pin.image = glyph(pinned ? "pinned" : "pin")
        pin.contentTintColor = pinned ? .controlAccentColor : nil
        pin.toolTip = pinned ? "Pinned: stays open when you switch apps" : "Keep open when switching apps"
        pin.setAccessibilityValue(pinned ? "on" : "off")
        scheduleHibernationIfIdle()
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
        if let ready = state.prepared, !ready.manuallyCaptured, ready.markdown.utf8.count <= 4 * 1024 * 1024 {
            rememberedPrepared[ready.page] = ready
            rememberedOrder.removeAll { $0 == ready.page }
            rememberedOrder.append(ready.page)
            var totalBytes = rememberedPrepared.values.reduce(0) { $0 + $1.markdown.utf8.count }
            while rememberedOrder.count > 3 || totalBytes > 4 * 1024 * 1024 {
                guard let oldest = rememberedOrder.first, oldest != ready.page else { break }
                rememberedOrder.removeFirst()
                if let dropped = rememberedPrepared.removeValue(forKey: oldest) {
                    totalBytes -= dropped.markdown.utf8.count
                }
            }
        }
        let wasReplying = isReplying
        source = state
        bar.show(state, capturePage: capturePageKey(web?.url))
        if wasReplying && !isReplying { scheduleHibernationIfIdle() }
    }
    private var sourceSince = Date()

    private func retryCapture(on page: String) {
        guard let web, page == source.retryPage, page == pageKey(web.url) else { return }
        HandoffTrace.event("user-retry-capture")
        web.callAsyncJavaScript("return globalThis.addToClaudeRetryCapture?.(page) === true",
                                arguments: ["page": page], in: nil, in: .defaultClient) { [weak self] outcome in
            guard let self, page == self.source.retryPage, page == pageKey(self.web?.url) else { return }
            if case .success(let value) = outcome, value as? Bool == true { return }
            self.set(.unavailable("No readable content yet. Try again shortly.", retryPage: page))
        }
    }

    private func pageMoved(to url: URL?) {
        let page = pageKey(url)
        if let url, page != nil, !signingOut { lastURL = url }
        if page != prepared?.page { downloadsPopover?.close() }
        var next = source.moved(to: page)
        if case .waiting = next, let page, let cached = rememberedPrepared[page] {
            next = .ready(cached)
        }
        set(next)
        let abandoned = waiters.filter { $0.page != page }
        waiters.removeAll { $0.page != page }
        for waiter in abandoned { requested.removeValue(forKey: waiter.page) }
        abandoned.forEach { $0.done() }
        trimInactiveCaches(discardPrepared: false)
        scheduleHibernationIfIdle()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let web, message.webView === web, message.world == .defaultClient, message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.protocol == "https",
              chatHosts.contains(message.frameInfo.securityOrigin.host),
              let body = message.body as? [String: Any], let kind = body["kind"] as? String,
              let page = pageKey(URL(string: body["page"] as? String ?? "")),
              page.hasPrefix("https://\(message.frameInfo.securityOrigin.host)/") else { return }
        switch kind {
        case "ready":
            let manual = body["capture"] as? String == "visible"
            guard page == pageKey(web.url) || (!manual && isChatRoot(web.url)) else { return }
            if !UserDefaults.standard.bool(forKey: Self.signInNoteKey) {
                UserDefaults.standard.set(true, forKey: Self.signInNoteKey)
                notice.dismiss()
            }
            guard let prepared = parseReady(body, page: page) else {
                return set(.unavailable("This conversation could not be read.", retryPage: page))
            }
            set(source.received(prepared))
        case "visible-invalidated":
            guard let current = prepared, current.page == page, let token = current.provisionalToken,
                  let string = body["provisional"] as? String, UUID(uuidString: string) == token else { return }
            set(.waiting)
        case "file":
            // A link the page itself requested for one of its files; only https on ChatGPT's own hosts.
            guard let id = body["id"] as? String, let text = body["url"] as? String, let url = URL(string: text),
                  url.scheme == "https", let host = url.host,
                  chatHosts.contains(host) || host.hasSuffix(".oaiusercontent.com") else {
                return HandoffTrace.event("file-link-refused")
            }
            let key = id + "|" + (body["messageId"] as? String ?? "")
            fileLinks[page, default: [:]][key] = FileLink(url: url, name: body["name"] as? String ?? "", seen: Date(), page: page)
            goneFiles[page]?.remove(key)
            settle(key, on: page)
        case "shape":
            Diagnostics.lastShape = (body["lines"] as? [String] ?? []).prefix(2000).map { safeLabel($0, limit: 600) }
        case "file-missing":
            // The page's answer by fixed name or HTTP status only, so a changed file endpoint shows in the log.
            let status = body["status"] as? String ?? ""
            HandoffTrace.event("file-link-missing status=" + (status.range(of: "^[a-z0-9-]{1,20}$", options: .regularExpression) != nil ? status : "other"))
            let key = (body["id"] as? String ?? "") + "|" + (body["messageId"] as? String ?? "")
            if ["404", "410"].contains(status) { goneFiles[page, default: []].insert(key) }
            settle(key, on: page)
        // A reply, or the page loading this conversation again, keeps what is on the bar until the next result.
        case "changed", "replying": set(source.updating(kind, on: page))
        case "invalid", "unavailable":
            guard page == pageKey(web.url) else { return }
            if kind == "invalid" {
                set(.unavailable(safeLabel(body["message"] as? String ?? "", limit: 160), retryPage: page))
            } else {
                set(source.failed("Waiting for readable chat content.", on: page, refetch: body["refetch"] as? Bool == true))
            }
        default: break
        }
    }

    // MARK: some turns

    /// Asks the compiler, in the isolated world, for these turns of the conversation on screen. It
    /// answers only when each turn still has the hash shown, on the same page; the result is checked here.
    func project(_ prepared: Prepared, turns: [TurnInfo], note: String,
                 done: @escaping (ProjectionResult) -> Void) {
        guard let web, self.prepared?.revision == prepared.revision, !turns.isEmpty else { return done(.failure("The conversation changed.")) }
        web.callAsyncJavaScript("return addToClaudeProject(page, turns, note, token)",
                                arguments: ["page": prepared.page, "turns": turns.map { ["id": $0.id, "sha256": $0.sha256] }, "note": note,
                                            "token": prepared.provisionalToken?.uuidString.lowercased() ?? ""],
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

    private func withFiles(_ prepared: Prepared, relativeTo folder: URL? = nil) -> (HandoffDocument, String) {
        linkFiles(prepared, copies: Dictionary(uniqueKeysWithValues: prepared.attachments.compactMap { file in
            savedFile(file, on: prepared.page).map { (file.key, $0) }
        }), relativeTo: folder)
    }

    /// Download links are scoped to this page and matched by file identity. They last minutes.
    private func link(for file: Attachment, in prepared: Prepared) -> FileLink? {
        chooseLink(fileLinks[prepared.page] ?? [:], for: file, on: prepared.page)
    }

    private func fileRows() -> [FileRow] {
        guard let prepared else { return [] }
        return prepared.attachments.map { file in
            let page = prepared.page
            let path = savedFile(file, on: page)?.path
            return FileRow(id: file.key, name: file.name, turn: file.turn, saved: path) { [weak self] in
                guard let self, let path else { return false }
                return self.prepared?.page == page && self.savedFile(file, on: page)?.path == path
            }
        }
    }

    /// Links the page has been asked for, and who is waiting on which of them.
    private var requested: [String: Set<String>] = [:]
    private var waiters: [(id: UUID, page: String, keys: Set<String>, done: () -> Void)] = []

    /// Asks the page for fresh links to these files, the way it asks when the user opens one.
    /// Calls back when each has answered, or after 30 s.
    private func resolveLinks(_ files: [Attachment], in prepared: Prepared, done: @escaping () -> Void) {
        let page = prepared.page
        let missing = files.filter { link(for: $0, in: prepared) == nil }
        guard !missing.isEmpty else { return done() }
        let keys = Set(missing.map { $0.id + "|" + $0.messageId })
        let ask = missing.filter { requested[page]?.contains($0.id + "|" + $0.messageId) != true }
        requested[page, default: []].formUnion(keys)
        let waiter = UUID()
        waiters.append((waiter, page, keys, done))
        if !ask.isEmpty, let web {
            web.callAsyncJavaScript("addToClaudeResolve(page, files)",
                                    arguments: ["page": page, "files": ask.map { ["id": $0.id, "messageId": $0.messageId] }],
                                    in: nil, in: .defaultClient) { _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, let index = self.waiters.firstIndex(where: { $0.id == waiter }) else { return }
            let late = self.waiters.remove(at: index)
            self.requested[page]?.subtract(late.keys)
            if self.requested[page]?.isEmpty == true { self.requested.removeValue(forKey: page) }
            late.done()
            if self.waiters.isEmpty { self.scheduleHibernationIfIdle() }
        }
    }

    /// One file's link arrived, or the page could not get it.
    private func settle(_ key: String, on page: String) {
        requested[page]?.remove(key)
        if requested[page]?.isEmpty == true { requested.removeValue(forKey: page) }
        for index in waiters.indices where waiters[index].page == page { waiters[index].keys.remove(key) }
        let ready = waiters.filter(\.keys.isEmpty)
        waiters.removeAll { $0.keys.isEmpty }
        ready.forEach { $0.done() }
        if !ready.isEmpty && waiters.isEmpty { scheduleHibernationIfIdle() }
    }

    /// Downloads the chosen files that are not saved yet into the conversation's folder.
    private func downloadSelected(_ keys: [String], done: @escaping (String?) -> Void) {
        guard let prepared, pageKey(web?.url) == prepared.page else { return done(nil) }
        let selected = Set(keys)
        let wanted = prepared.attachments.filter { selected.contains($0.key) && savedFile($0, on: prepared.page) == nil }
        guard !wanted.isEmpty else { return done(nil) }
        resolveLinks(wanted, in: prepared) { [weak self] in self?.download(wanted, of: prepared, done: done) ?? done(nil) }
    }

    private func download(_ wanted: [Attachment], of prepared: Prepared, done: @escaping (String?) -> Void) {
        guard let fetcher, pageKey(web?.url) == prepared.page, self.prepared?.revision == prepared.revision else { return done(nil) }
        let items = wanted.compactMap { file in
            link(for: file, in: prepared).map { FileFetcher.Item(key: file.key, link: FileLink(url: $0.url, name: file.name, seen: $0.seen)) }
        }
        let gone = wanted.filter { link(for: $0, in: prepared) == nil && goneFiles[prepared.page]?.contains($0.id + "|" + $0.messageId) == true }.count
        guard !items.isEmpty else {
            return done(gone == wanted.count
                ? "ChatGPT no longer has \(wanted.count == 1 ? wanted[0].name : "these \(wanted.count) files"): a task's files expire after it ends."
                : "No download link for \(wanted.count == 1 ? wanted[0].name : "\(wanted.count) files"). Use ChatGPT’s Download, then select the file in Downloaded Files.")
        }
        fetcher.fetch(items, into: downloadFolder(prepared.title)) { [weak self] outcomes in
            guard let self else { return done(nil) }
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
            done((failed.isEmpty ? "\(outcomes.count) file\(outcomes.count == 1 ? "" : "s") saved."
                                   : "\(outcomes.count - failed.count) saved; \(failed.count) failed: \(failed[0]).")
                                  + (unlinked > 0 ? (gone == unlinked ? " \(unlinked) no longer on ChatGPT." : " \(unlinked) had no download link.") : ""))
            self.scheduleHibernationIfIdle()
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === web { scheduleHibernationIfIdle() }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === web {
            set(.waiting)
            if !isPanelVisible {
                webView.evaluateJavaScript("globalThis.addToClaudeSetPanelVisible?.(false)", in: nil, in: .defaultClient) { _ in }
            }
            scheduleHibernationIfIdle()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        HandoffTrace.event("web-content-process-terminated")
        guard webView === web else { return }
        processTerminated = true
        set(.unavailable("The page stopped. Reopen or Reload to restore it."))
    }

    /// The panel is about to show: wake WKWebView if hibernated, resume media and DOM observer.
    func willShow() {
        isPanelVisible = true
        cancelHibernationTimer()
        bar.willShow()
        guard let web else {
            mountWebView()
            return
        }
        if processTerminated {
            processTerminated = false
            HandoffTrace.event("auto-reload-after-terminate")
            web.reload()
            return
        }
        web.setAllMediaPlaybackSuspended(false)
        web.evaluateJavaScript("globalThis.addToClaudeSetPanelVisible?.(true)",
                               in: nil, in: .defaultClient) { _ in }
    }

    /// The panel hid: pause media and DOM observation immediately, and schedule idle hibernation.
    func didHide() {
        isPanelVisible = false
        web?.setAllMediaPlaybackSuspended(true)
        web?.evaluateJavaScript("globalThis.addToClaudeSetPanelVisible?.(false)", in: nil, in: .defaultClient) { _ in }
        scheduleHibernationIfIdle()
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
        scheduleHibernationIfIdle()
    }

    func webViewDidClose(_ webView: WKWebView) {
        popups.first { $0.contentView === webView }?.close()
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
            self?.scheduleHibernationIfIdle()
        }
    }

    private struct PageDownload {
        let source: String?
        let folderTitle: String
        var availableForSelection: Bool
        var destination: URL?
    }

    private var pageDownloads: [ObjectIdentifier: PageDownload] = [:]
    private var pageDownloadDestinations: Set<URL> { Set(pageDownloads.values.compactMap(\.destination)) }
    private(set) var downloadedArtifacts: [DownloadedArtifact] = []
    private var includedDownloads: [String: Set<UUID>] = [:]
    private var downloadsPopover: NSPopover?

    private func downloadSource(_ frame: WKFrameInfo) -> String? {
        guard frame.isMainFrame, frame.securityOrigin.protocol == "https",
              frame.securityOrigin.port == 0 || frame.securityOrigin.port == 443,
              let url = frame.request.url, url.host == frame.securityOrigin.host else { return nil }
        return downloadSourcePage(url)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        let origin = downloadSource(navigationAction.sourceFrame)
        var eligible = webView === web && origin != nil
        if #available(macOS 15.2, *) { eligible = eligible && download.isUserInitiated }
        registerPageDownload(download, source: origin, availableForSelection: eligible)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        if #available(macOS 15.2, *) {
            let origin = downloadSource(download.originatingFrame)
            let eligible = webView === web && origin != nil && download.isUserInitiated
            registerPageDownload(download, source: origin, availableForSelection: eligible)
        } else {
            // The response-only delegate on macOS 14 has no initiating frame. Keep the completed file
            // selectable from the main chat view, with no claimed source page.
            let eligible = webView === web && navigationResponse.isForMainFrame && pageKey(webView.url) != nil
            registerPageDownload(download, source: nil, availableForSelection: eligible)
        }
    }

    private func registerPageDownload(_ download: WKDownload, source: String?, availableForSelection: Bool) {
        let sourceKey = source.flatMap { pageKey(URL(string: $0)) }
        let title = prepared.flatMap { $0.page == sourceKey ? $0.title : nil } ?? "ChatGPT"
        pageDownloads[ObjectIdentifier(download)] = PageDownload(source: source, folderTitle: title,
                                                                 availableForSelection: availableForSelection)
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let key = ObjectIdentifier(download)
        guard var item = pageDownloads[key] else { return completionHandler(nil) }
        let folder = downloadFolder(item.folderTitle)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else {
            pageDownloads.removeValue(forKey: key)
            bar.filesChanged("The files folder is not writable. Choose another in Settings.")
            scheduleHibernationIfIdle()
            return completionHandler(nil)
        }
        var reserved = pageDownloadDestinations
        if let other = fetcher?.destination { reserved.insert(other) }
        let path = freePath(in: folder, for: safeFileName(suggestedFilename, fallback: "download"), reserved: reserved)
        item.destination = path
        pageDownloads[key] = item
        completionHandler(path)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = pageDownloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        defer { scheduleHibernationIfIdle() }
        guard let path = item.destination else { return }
        if item.availableForSelection {
            guard let hash = artifactDigest(of: path) else {
                return bar.filesChanged("File saved. Downloads can include local files up to 25 MiB.")
            }
            let file = DownloadedArtifact(id: UUID(), name: path.lastPathComponent, path: path, sha256: hash, source: item.source)
            guard rememberDownload(file) else {
                return bar.filesChanged("File saved. Remove an included file to make room in Downloads.")
            }
        }
        bar.filesChanged("Saved \(path.lastPathComponent) to the files folder.")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard pageDownloads.removeValue(forKey: ObjectIdentifier(download)) != nil else { return }
        bar.filesChanged("The download failed. Try it again in the chat.")
        scheduleHibernationIfIdle()
    }

    func selectedDownloads(for page: String) -> [DownloadedArtifact] {
        guard sourceConversationId(page) != nil else { return [] }
        let selected = includedDownloads[page] ?? []
        return downloadedArtifacts.filter { selected.contains($0.id) }
    }

    @discardableResult
    func includeDownload(_ id: UUID, on page: String, include: Bool) -> Bool {
        guard sourceConversationId(page) != nil, prepared?.page == page, pageKey(web?.url) == page,
              let file = downloadedArtifacts.first(where: { $0.id == id }) else { return false }
        if include {
            guard file.matchesDisk else {
                bar.filesChanged("The local file is missing or changed. Choose it again to include it.")
                return false
            }
            includedDownloads[page, default: []].insert(id)
        } else {
            includedDownloads[page]?.remove(id)
            if includedDownloads[page]?.isEmpty == true { includedDownloads.removeValue(forKey: page) }
        }
        bar.filesChanged(include ? "File included in this hand-off." : "File removed from this hand-off.")
        return true
    }

    @discardableResult
    private func rememberDownload(_ file: DownloadedArtifact) -> Bool {
        if downloadedArtifacts.count >= 12 {
            guard let index = downloadedArtifacts.firstIndex(where: { file in
                !includedDownloads.values.contains { $0.contains(file.id) }
            }) else { return false }
            downloadedArtifacts.remove(at: index)
        }
        downloadedArtifacts.append(file)
        return true
    }

    @objc private func showDownloads() {
        downloadsPopover?.close()
        let page = prepared.flatMap { $0.sourceId != nil && $0.page == pageKey(web?.url) ? $0.page : nil }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = downloadedFilesContent(Array(downloadedArtifacts.reversed()),
            included: page.flatMap { includedDownloads[$0] } ?? [], allowsInclusion: page != nil,
            onChange: { [weak self] id, included in
                guard let page else { return false }
                return self?.includeDownload(id, on: page, include: included) ?? false
            }, chooseLocalFile: { [weak self] in self?.chooseLocalDownload() })
        downloadsPopover = popover
        popover.show(relativeTo: downloadsButton.bounds, of: downloadsButton, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === downloadsPopover { downloadsPopover = nil }
    }

    private func chooseLocalDownload() {
        downloadsPopover?.close()
        let panel = NSOpenPanel()
        panel.level = aboveChatPanel
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose File"
        panelOpen = true
        panel.begin { [weak self] response in
            guard let self else { return }
            self.panelOpen = false
            guard response == .OK, let path = panel.url?.resolvingSymlinksInPath() else { return }
            guard let hash = artifactDigest(of: path) else {
                return self.bar.filesChanged("Choose a readable local file up to 25 MiB.")
            }
            let item = DownloadedArtifact(id: UUID(), name: safeLabel(path.lastPathComponent, limit: 120),
                                          path: path, sha256: hash, source: nil, isLocal: true)
            guard self.rememberDownload(item) else {
                return self.bar.filesChanged("Remove an included file to make room in Downloads.")
            }
            self.showDownloads()
        }
    }
}
