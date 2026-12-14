import AppKit
import ApplicationServices

/// The strip under the chat: what will be handed off, to which window, and Add.
final class HandoffBar: NSViewController, NSPopoverDelegate {
    var retryCapture: (String) -> Void = { _ in }
    var captureVisible: (String, @escaping (Bool) -> Void) -> Void = { _, done in done(false) }
    /// Whether this exact preparation is still what the page shows. Checked again just before writing.
    var isCurrent: (Prepared) -> Bool = { _ in false }
    var checkProvisional: (Prepared, @escaping (Bool) -> Void) -> Void = { _, done in done(false) }
    /// The Markdown with each saved file's line pointing at its local copy (relative when co-located with
    /// a hand-off file folder), and a note on how many.
    var withFiles: (Prepared, URL?) -> (HandoffDocument, String) = { prepared, _ in (prepared.document, "") }
    var selectedDownloads: (Prepared) -> [DownloadedArtifact] = { _ in [] }
    /// The files list: what the conversation refers to and what can be downloaded now.
    var fileRows: () -> [FileRow] = { [] }
    var downloadFiles: ([String], @escaping (String?) -> Void) -> Void = { _, done in done(nil) }
    /// Some turns of a preparation, projected by the compiler in the page's isolated world.
    var project: (Prepared, [TurnInfo], String, @escaping (ProjectionResult) -> Void) -> Void = { _, _, _, done in
        done(.failure("Choosing turns is not available here."))
    }
    /// Whether this app may use Accessibility; replaceable so snapshots can show the trusted bar.
    var isTrusted: () -> Bool = { AXIsProcessTrusted() }
    var copyPasteboard = NSPasteboard.general
    var log = DeliveryLog.shared
    private var filesPopover: NSPopover?
    private var turnsPopover: NSPopover?
    /// What the scope menu says for the next Add. Not saved; back to Auto after an Add lands and when
    /// the source conversation or the target changes.
    private var scopeChoice = ScopeChoice.auto
    private var useSavedFilesOnly = false
    private var automaticDownloads: Bool { UserDefaults.standard.bool(forKey: Preferences.downloadOnAdd) }
    /// Which conversation the chosen window shows, as far as it can be told (see `identify`).
    private(set) var target: TargetIdentity?
    private var sessions: [WindowSession] = []
    private var scopeSignature = ""
    private var sourceKey: String?
    private var source = SourceState.waiting
    private var capturePage: String?
    private var visibleRequest: UUID?
    private var copyRequest: UUID?
    private let registry = ComposerRegistry()
    private var targets: [Target] = []
    /// The chosen destination: a composer window, or a terminal window. Never both. A composer window's
    /// message box is found when Add runs (`inspectComposer`), so choosing a window never fails on it.
    private var composer: WindowChoice?
    /// Shown while the chosen window has no message box Add could use, until it has one.
    private var statusIsBoxHint = false
    /// The box the last Add into this window used: kept while it exists, so a box opened later (an edit
    /// field, say) does not take the next Add.
    private var lastBox: (box: AXUIElement, conversation: String)?
    /// Each off-main read of the chosen window; only the latest may settle the target.
    private var readSequence = 0
    private var terminal: WindowChoice?
    private var hasDestination: Bool { composer != nil || terminal != nil }
    private var deliveryMode: DeliveryMode { DeliveryMode.current }
    private var usesFilePath: Bool { terminal != nil || deliveryMode == .filePath }
    private var discovering = false
    var onWorkFinished: () -> Void = {}
    private(set) var busy = false {
        didSet { if oldValue && !busy { onWorkFinished() } }
    }
    private var operation = UUID()
    private var waitingForFiles: (id: UUID, revision: UUID, done: (FileWaitResult) -> Void)?
    private(set) var panelOpen = false

    private let sourceTitle = label(size: 13, weight: .semibold)
    private let sourceDetail = label(size: 11, color: .secondaryLabelColor)
    private let tag = Tag()
    private lazy var retry = NSButton(title: "Retry Capture", target: self, action: #selector(retrySource))
    private lazy var capture = NSButton(title: "Capture Visible", target: self, action: #selector(captureSource))
    private lazy var captureIcon = iconButton("capture-text", "Capture visible text", #selector(captureSource), self)
    private lazy var preview = iconButton("preview", "Preview the whole conversation as read", #selector(showPreview), self)
    private lazy var save = iconButton("save", "Save Markdown…", #selector(saveMarkdown), self)
    private lazy var copy: NSButton = {
        let button = iconButton("copy", "Copy conversation", #selector(copyMarkdown), self)
        button.toolTip = "Copy conversation. Option-click to copy the latest exchange."
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy Latest Exchange", action: #selector(copyLatestExchange), keyEquivalent: "").target = self
        button.menu = menu
        return button
    }()
    private lazy var copyLatest = NSButton(title: "Copy Latest", target: self, action: #selector(copyLatestExchange))
    private lazy var filesButton: NSButton = {
        let button = NSButton(title: "", image: glyph("attach") ?? NSImage(), target: self, action: #selector(showFiles))
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageLeading
        button.toolTip = "Files in this conversation"
        return button
    }()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let targetRow = NSStackView()
    private lazy var add = NSButton(title: "Add", target: self, action: #selector(addContext))
    private lazy var allow = NSButton(title: "Allow…", target: self, action: #selector(allowAccess))
    private let access = NSStackView()
    private let statusGlyph = NSImageView()
    private let statusText = label(size: 11, color: .secondaryLabelColor)
    private let statusRow = NSStackView()
    private let statusActions = NSStackView()
    private let scopeButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let scopeDetail = label(size: 11, color: .secondaryLabelColor)
    private lazy var bindButton = NSButton(title: "Continue in this conversation", target: self, action: #selector(toggleBinding))
    private let scopeRow = NSStackView()
    private var pickerSignature = ""
    private var statusIsResult = false
    private var statusIsAccessHint = false
    private var repeatOffer: UUID?

    override func loadView() {
        let chatIcon = NSImageView(image: glyph("chat", size: 15) ?? NSImage())
        chatIcon.contentTintColor = .tertiaryLabelColor
        statusGlyph.contentTintColor = .secondaryLabelColor

        let facts = NSStackView(views: [sourceDetail, tag, NSView()])
        facts.alignment = .centerY
        facts.spacing = 6
        let text = NSStackView(views: [sourceTitle, facts])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        for button in [retry, capture] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        retry.toolTip = "Read the conversation on this page again"
        capture.toolTip = "Use the text currently visible in ChatGPT as an unverified snapshot"
        let sourceRow = NSStackView(views: [chatIcon, text, NSView(), retry, capture, captureIcon, filesButton, preview, copy, save])
        sourceRow.alignment = .centerY
        sourceRow.spacing = 2
        sourceRow.setCustomSpacing(9, after: chatIcon)

        picker.setAccessibilityLabel("Composer window")
        picker.target = self
        picker.action = #selector(choose)
        picker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        add.bezelStyle = .rounded
        add.setContentCompressionResistancePriority(.required, for: .horizontal)
        add.setContentHuggingPriority(.required, for: .horizontal)
        scopeButton.setAccessibilityLabel("Turns to add")
        scopeButton.toolTip = "Which turns Add puts into the draft"
        scopeButton.setContentHuggingPriority(.required, for: .horizontal)
        scopeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        targetRow.setViews([picker, scopeButton, add], in: .leading)
        targetRow.spacing = 6
        targetRow.setCustomSpacing(8, after: picker)
        targetRow.setCustomSpacing(4, after: scopeButton)
        bindButton.bezelStyle = .accessoryBarAction
        bindButton.controlSize = .small
        bindButton.font = .systemFont(ofSize: 11)
        bindButton.setContentHuggingPriority(.required, for: .horizontal)
        bindButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        scopeDetail.toolTip = nil
        scopeRow.setViews([scopeDetail, NSView(), bindButton], in: .leading)
        scopeRow.spacing = 6
        scopeRow.edgeInsets = NSEdgeInsets(top: 0, left: 22, bottom: 0, right: 0)
        let lockIcon = NSImageView(image: glyph("lock") ?? NSImage())
        lockIcon.contentTintColor = .systemOrange
        let accessText = label("Allow Accessibility for Add.", size: 11, color: .secondaryLabelColor)
        allow.bezelStyle = .rounded
        allow.controlSize = .small
        allow.setContentHuggingPriority(.required, for: .horizontal)
        copyLatest.bezelStyle = .rounded
        copyLatest.controlSize = .small
        copyLatest.toolTip = "Copy the latest exchange for pasting in another app"
        copyLatest.setContentHuggingPriority(.required, for: .horizontal)
        copyLatest.setContentCompressionResistancePriority(.required, for: .horizontal)
        access.setViews([lockIcon, accessText, NSView(), copyLatest, allow], in: .leading)
        access.spacing = 6

        statusText.maximumNumberOfLines = 2
        statusText.lineBreakMode = .byWordWrapping
        statusText.cell?.truncatesLastVisibleLine = true
        statusActions.spacing = 4
        statusActions.isHidden = true
        statusActions.setContentHuggingPriority(.required, for: .horizontal)
        statusText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusText.preferredMaxLayoutWidth = 250 // Wraps beside a question's buttons; the row widens it when there are none.
        statusRow.setViews([statusGlyph, statusText, statusActions], in: .leading)
        statusRow.alignment = .centerY
        statusRow.spacing = 6
        // The scope line and the status share one block that keeps its height when empty: the web view
        // above never changes height (and ChatGPT never scrolls or reflows) because the bar said something.
        // 38pt fits both a 16pt scope line and a 16pt status line (or two lines of status alone) without clipping.
        scopeRow.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let notes = NSStackView(views: [scopeRow, statusRow])
        notes.orientation = .vertical
        notes.alignment = .leading
        notes.spacing = 3
        notes.heightAnchor.constraint(equalToConstant: 38).isActive = true
        for row in [scopeRow, statusRow] { row.widthAnchor.constraint(equalTo: notes.widthAnchor).isActive = true }

        let column = NSStackView(views: [sourceRow, targetRow, access, notes])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(5, after: targetRow)
        column.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 8, right: 14)
        for row in [sourceRow, targetRow, access, notes] {
            row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -28).isActive = true
        }
        view = SurfaceBar(role: .footer, border: .top, content: column)
        // The system announces Accessibility list changes; pick up a new grant without a restart.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.accessibility.api"),
                                                            object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.findWindows() }
        }
        render()
    }

    // MARK: state

    func show(_ state: SourceState, capturePage: String? = nil) {
        if self.capturePage != capturePage && visibleRequest != nil {
            visibleRequest = nil
            say("")
        }
        self.capturePage = capturePage
        if prepared?.revision != state.prepared?.revision { copyRequest = nil }
        if repeatOffer != nil && prepared?.revision != state.prepared?.revision { say("") }
        source = state
        let key = prepared.map { $0.provisionalToken?.uuidString ?? $0.sourceId ?? $0.page }
        let moved = key != sourceKey
        // An Add or Save result belongs to the conversation it was about, and stays while that conversation
        // is shown, through its replies and reloads; target problems stay.
        if moved && !busy && statusIsResult { say("") }
        // The turn picker chooses from what the bar shows; with nothing shown, or another conversation, it closes.
        if moved { turnsPopover?.close(); filesPopover?.close() }
        // A manual scope is for this conversation only.
        if moved && key != nil {
            sourceKey = key
            scopeChoice = .auto
            useSavedFilesOnly = false
        }
        if let wait = waitingForFiles, wait.revision != prepared?.revision {
            resolveFileWait(wait.id, result: .obsolete)
        }
        render()
    }

    private var lastHandoffCleanup = Date.distantPast

    /// Re-read what can change while the panel is hidden.
    func willShow() {
        let now = Date()
        if now.timeIntervalSince(lastHandoffCleanup) >= 3600 {
            lastHandoffCleanup = now
            HandoffFiles.shared.remove(olderThan: 24 * 3600)
        }
        findWindows()
    }

    private var prepared: Prepared? { source.prepared }

    private func revalidate(_ capture: Prepared, done: @escaping (Bool) -> Void) {
        guard isCurrent(capture) else { return done(false) }
        if capture.provisionalToken != nil { checkProvisional(capture, done) }
        else { done(true) }
    }

    @objc private func retrySource() {
        if let page = source.retryPage { retryCapture(page) }
    }

    @objc private func captureSource() {
        guard let page = capturePage, visibleRequest == nil, !busy else { return }
        copyRequest = nil
        let id = UUID()
        visibleRequest = id
        say("Reading visible text…", glyph: "waiting")
        render()
        captureVisible(page) { [weak self] success in
            guard let self, self.visibleRequest == id else { return }
            self.visibleRequest = nil
            if success { self.say("") }
            else { self.say("No readable text is visible yet. Scroll to the chat and try again.", glyph: "info", result: true) }
            self.render()
        }
    }

    private func render() {
        guard isViewLoaded else { return }
        let trusted = isTrusted()
        if !trusted, let wait = waitingForFiles {
            return resolveFileWait(wait.id, result: .accessRevoked)
        }
        var sourceHelp: String?
        switch source {
        case .waiting:
            sourceTitle.stringValue = "No conversation yet"
            sourceDetail.stringValue = "Open or start a chat above."
        case .replying:
            sourceTitle.stringValue = "Reply in progress"
            sourceDetail.stringValue = "Waiting for the final reply."
        case .unavailable(let reason, _):
            sourceTitle.stringValue = "Conversation unavailable"
            sourceDetail.stringValue = reason
        case .ready(let prepared, let replying):
            sourceTitle.stringValue = prepared.title
            // Only inline paste is held to the 2 MB a message box takes; file-path delivery writes up to 16 MB.
            let tooLong = !usesFilePath && prepared.markdown.utf8.count > maximumTextBytes
            let files = prepared.files + selectedDownloads(prepared).count
            let counts = "\(prepared.turns) turns · \(files) file\(files == 1 ? "" : "s")"
            let size = tooLong ? " · too long for inline paste: use file path, choose turns, or save" : ""
            sourceDetail.stringValue = prepared.provisionalToken != nil ? "New chat" : replying ? "Replying" : prepared.manuallyCaptured ? "Visible text" : counts + size
            sourceHelp = [counts + size,
                          replying ? "Add, Copy and Save use the current capture. Choose Capture visible text to update it while the reply runs." : nil,
                          prepared.manuallyCaptured ? "A snapshot of the text visible when you captured it." : nil]
                .compactMap { $0 }.joined(separator: "\n")
        }
        sourceTitle.toolTip = prepared?.page
        sourceDetail.toolTip = sourceHelp ?? sourceDetail.stringValue
        if let prepared {
            if prepared.verification == "verified" { tag.show("Verified", glyph: "done", dashed: false) }
            else if prepared.verification == "unverified" {
                tag.show("Unverified", glyph: "unverified", dashed: true, help: prepared.issues.joined(separator: "\n"))
            }
            else { tag.show("Partial", glyph: "unverified", dashed: true, help: prepared.issues.joined(separator: "\n")) }
        }
        tag.isHidden = prepared == nil
        retry.isHidden = source.retryPage == nil
        retry.isEnabled = visibleRequest == nil
        capture.isHidden = capturePage == nil || prepared != nil
        captureIcon.isHidden = capturePage == nil || prepared == nil
        capture.isEnabled = visibleRequest == nil && !busy
        captureIcon.isEnabled = capture.isEnabled
        preview.isHidden = prepared == nil
        save.isHidden = prepared == nil
        copy.isHidden = prepared == nil
        save.isEnabled = !busy
        copy.isEnabled = !busy
        filesButton.isHidden = (prepared?.attachments.isEmpty ?? true)
        filesButton.title = "\(prepared?.attachments.count ?? 0)"
        filesButton.setAccessibilityLabel("Files: \(prepared?.attachments.count ?? 0)")

        if trusted && statusIsAccessHint { say("") }
        access.isHidden = trusted
        copyLatest.isHidden = prepared?.turnList.isEmpty != false
        copyLatest.isEnabled = !busy
        allow.isEnabled = !busy
        targetRow.isHidden = !trusted
        renderPicker(trusted: trusted)
        picker.isEnabled = !targets.isEmpty && !busy
        let destination = (composer ?? terminal).map { safeLabel($0.app.localizedName ?? "app", limit: 24) }
        add.title = destination.map { "Add to \($0)" } ?? "Add"
        let scope = currentScope
        renderScope(scope, trusted: trusted)
        let what = scope.map { $0.everything ? "this conversation" : $0.detail.lowercased() } ?? "this conversation"
        add.toolTip = composer.map {
            deliveryMode == .filePath
                ? "Saves \(what) to a local file and adds its @\"…\" path to \($0.displayLabel(limit: 60)) without sending it"
                : "Pastes \(what) into \($0.displayLabel(limit: 60)) without sending it"
        } ?? terminal.map { "Saves \(what) as a hand-off file, copies a one-line mention of it, and brings \($0.displayLabel(limit: 60)) forward for you to paste" }
        // Only inline paste is held to the 2 MB a message box takes; file-path delivery writes up to 16 MB.
        let limit = usesFilePath ? maximumMarkdownBytes : maximumTextBytes
        let addable = scope.map { scope in
            scope.everything ? prepared.map { $0.markdown.utf8.count <= limit } == true
                : !scope.turns.isEmpty || (scope.mode == "new" && !(analysis?.lastBatch.isEmpty ?? true))
        } ?? false
        // A window just chosen is read off the main thread first; until then Add waits for it.
        let reading = composer != nil && target == nil
        add.isEnabled = addable && hasDestination && !busy && !reading && visibleRequest == nil
        if reading { add.toolTip = "Reading the window…" }
        // Accent only when it can act; a disabled accent button reads as pale text on blue.
        add.bezelColor = add.isEnabled ? .controlAccentColor : nil
        add.contentTintColor = add.isEnabled ? .white : nil
    }

    // MARK: scope

    /// What the log knows about this capture in the chosen target.
    private var analysis: ScopeAnalysis? {
        guard let prepared else { return nil }
        return log.scopeAnalysis(revision: prepared.revision, turns: prepared.turnList, source: prepared.sourceId, target: target)
    }

    private var currentScope: ResolvedScope? {
        guard let prepared, let analysis else { return nil }
        return resolveScope(scopeChoice, turns: prepared.turnList, analysis: analysis)
    }

    /// The pull-down left of Add, and the line under it. The menu is rebuilt only when it would change.
    private func renderScope(_ scope: ResolvedScope?, trusted: Bool) {
        scopeButton.isHidden = scope == nil
        scopeButton.isEnabled = !busy
        let analysis = analysis
        let canBind = target?.confidence == .unconfirmed && !(analysis?.added.isEmpty ?? true)
        let bound = target?.confidence == .confirmed
        bindButton.isHidden = !(canBind || bound) || busy
        bindButton.title = bound ? "Stop continuing" : "Continue in this conversation"
        bindButton.toolTip = bound
            ? "Add stops treating this window as the conversation you added to, and offers all turns again"
            : "This app does not say which conversation the window shows. Confirm it is still the one you added to, so Add offers only what is new"
        var detail = scope?.detail ?? ""
        if bound { detail = "Same conversation (your choice) · " + detail }
        else if canBind && scope?.mode == "all" { detail += " · target not identified" }
        // Adding everything again still says how much of it this target already has, for review.
        if let scope, let analysis, scope.mode == "all" || scope.mode == "chosen", !analysis.added.isEmpty {
            let already = scope.turns.filter { analysis.added.contains($0.id) }.count
            if already > 0 { detail += " · \(already) already added" }
        }
        let inlinePaste = composer != nil && deliveryMode == .pasteText
        if inlinePaste { detail = detail.isEmpty ? "Paste full text" : "\(detail) · paste full text" }
        let existingOnly = useSavedFilesOnly && automaticDownloads && prepared?.attachments.isEmpty == false
        if existingOnly { detail += " · using existing files" }
        scopeDetail.stringValue = detail
        scopeDetail.toolTip = detail
        let quiet = !trusted || scope == nil || !hasDestination
            || (scope?.mode == "all" && scope?.automatic == true && !canBind && !bound && !inlinePaste && !existingOnly)
        scopeDetail.isHidden = quiet
        if quiet { bindButton.isHidden = true }
        fitNotes()

        guard let scope, let analysis, let prepared else { return }
        let signature = [scope.label, "\(scopeChoice)", "\(analysis.newApplicable)", "\(analysis.newTurns.count)", "\(String(describing: target?.confidence))",
                         "\(analysis.changedTurns.count)", "\(prepared.turnList.count)", "\(terminal != nil)", deliveryMode.rawValue,
                         "\(automaticDownloads && !prepared.attachments.isEmpty)", "\(existingOnly)"].joined(separator: "|")
        guard signature != scopeSignature else { return }
        scopeSignature = signature
        let menu = NSMenu()
        // Items say themselves whether they apply; autoenabling would show an inapplicable one as clickable.
        menu.autoenablesItems = false
        // Each scope keeps one glyph wherever it appears: the button, its menu, the picker.
        let scopeGlyph = { (mode: String) in glyph(mode.hasPrefix("new") ? "scope-new" : mode == "all" ? "scope-all" : "scope-choose", size: 14) }
        menu.addItem(withTitle: scope.label, action: nil, keyEquivalent: "") // A pull-down's title item.
        menu.items[0].image = scopeGlyph(scope.mode)
        let auto = resolveScope(.auto, turns: prepared.turnList, analysis: analysis)
        let item = { (title: String, choice: ScopeChoice?, enabled: Bool, action: Selector) in
            let entry = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            entry.image = choice.map { choice -> String in
                switch choice { case .new, .newAndChanged, .latest: return "new"; case .all: return "all"; case .chosen, .again: return "chosen"; case .auto: return "" }
            }.flatMap { $0.isEmpty ? nil : scopeGlyph($0) }
            entry.target = self
            entry.isEnabled = enabled
            entry.representedObject = choice.map { ScopeBox($0) }
            if let choice { entry.state = self.scopeChoice == choice ? .on : .off }
            menu.addItem(entry)
        }
        item("Auto: \(auto.mode == "new" ? "New since last add" : "All turns")", .auto, true, #selector(pickScope(_:)))
        menu.addItem(.separator())
        if analysis.newApplicable {
            item("New since last add · \(analysis.newTurns.count)", .new, true, #selector(pickScope(_:)))
        } else {
            // Say why rather than offer a count that clicking cannot give.
            item("New since last add", .new, false, #selector(pickScope(_:)))
            menu.items.last?.toolTip = target?.confidence == .unconfirmed
                ? "This window does not say which conversation it shows. After an Add, choose Continue in this conversation."
                : "Offered once this conversation has been added to this target."
            let why = NSMenuItem(title: target?.confidence == .unconfirmed ? "After an Add, Continue in this conversation enables it"
                                 : "Available after the first Add here", action: nil, keyEquivalent: "")
            why.isEnabled = false
            why.indentationLevel = 1
            why.attributedTitle = NSAttributedString(string: why.title, attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                                                     .foregroundColor: NSColor.tertiaryLabelColor])
            menu.addItem(why)
        }
        if analysis.newApplicable && !analysis.changedTurns.isEmpty {
            item("New and changed · \(analysis.newTurns.count + analysis.changedTurns.count)", .newAndChanged, true, #selector(pickScope(_:)))
        }
        item("All turns · \(prepared.turnList.count)", .all, true, #selector(pickScope(_:)))
        item("Latest exchange", .latest, !prepared.turnList.isEmpty, #selector(pickScope(_:)))
        let chosen: Bool = { if case .chosen = scopeChoice { return true }; return false }()
        let choose = NSMenuItem(title: "Choose turns…", action: #selector(chooseTurns), keyEquivalent: "")
        choose.image = scopeGlyph("chosen")
        choose.target = self
        choose.state = chosen ? .on : .off
        menu.addItem(choose)
        if automaticDownloads && !prepared.attachments.isEmpty {
            menu.addItem(.separator())
            let files = menu.addItem(withTitle: "Use Existing Files for This Add", action: #selector(toggleUseSavedFiles), keyEquivalent: "")
            files.target = self
            files.state = existingOnly ? .on : .off
            files.toolTip = "Include saved files and keep other files as references. Skip new downloads for this Add."
        }
        if terminal == nil {
            menu.addItem(.separator())
            for mode in DeliveryMode.allCases {
                let entry = NSMenuItem(title: mode == .filePath ? "Insert as file path (@\"…\")" : "Paste full text",
                                       action: #selector(pickDeliveryMode(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = mode.rawValue
                entry.state = deliveryMode == mode ? .on : .off
                menu.addItem(entry)
            }
        }
        scopeButton.menu = menu
        scopeButton.setTitle(scope.label)
    }

    @objc private func toggleUseSavedFiles() {
        useSavedFilesOnly.toggle()
        if statusIsResult { say("") }
        render()
    }

    @objc private func pickDeliveryMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = DeliveryMode(rawValue: raw) else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: Preferences.deliveryMode)
        if statusIsResult { say("") }
        render()
    }

    @objc private func pickScope(_ sender: NSMenuItem) {
        guard let choice = (sender.representedObject as? ScopeBox)?.choice else { return }
        scopeChoice = choice
        if statusIsResult { say("") }
        render()
    }

    @objc private func chooseTurns() {
        guard let prepared, let analysis else { return }
        if repeatOffer != nil { say("") }
        turnsPopover?.close()
        // Start from what the scope offers now, plus the earlier turns whose text changed since added.
        let start: Set<String> = {
            if case .chosen(let ids) = scopeChoice { return Set(ids) }
            return Set((currentScope?.turns ?? []).map(\.id)).union(analysis.changedTurns.map(\.id))
        }()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        let picker = TurnPicker(turns: prepared.turnList, added: analysis.added, lastAdd: Set(analysis.lastBatch.map(\.id)),
                                changed: Set(analysis.changedTurns.map(\.id)),
                                selected: start,
                                changedSelection: { [weak self] ids in
                                    guard let self, let turns = self.prepared?.turnList else { return }
                                    self.scopeChoice = .chosen(turns.filter { ids.contains($0.id) }.map(\.id))
                                    self.render()
                                },
                                done: { [weak popover] in popover?.close() })
        popover.contentViewController = picker
        turnsPopover = popover
        scopeChoice = .chosen(prepared.turnList.filter { start.contains($0.id) }.map(\.id))
        render()
        popover.show(relativeTo: scopeButton.bounds, of: scopeButton, preferredEdge: .maxY)
    }

    // MARK: target identity

    /// One chosen composer or terminal window, from when it was chosen until it closes (or a composer window
    /// changes its title: one that does not name its conversation may show another one by then). Ids name it in the log; `bound` is the user's "Continue in this conversation".
    private final class WindowSession {
        /// The app instance.
        let slot: String
        let window: AXUIElement?
        let title: String
        let id = UUID().uuidString.lowercased()
        var bound = false
        init(slot: String, window: AXUIElement?, title: String) {
            self.slot = slot
            self.window = window
            self.title = title
        }
        func sameSlot(_ slot: String, _ window: AXUIElement?) -> Bool {
            guard self.slot == slot else { return false }
            switch (self.window, window) {
            case (nil, nil): return true
            case let (mine?, theirs?): return CFEqual(mine, theirs)
            default: return false
            }
        }
    }

    private func session(slot: String, window: AXUIElement?, title: String) -> WindowSession {
        let session = sessions.first { $0.sameSlot(slot, window) && $0.title == title } ?? {
            let session = WindowSession(slot: slot, window: window, title: title)
            sessions.append(session)
            return session
        }()
        sessions.removeAll { $0 !== session && $0.sameSlot(slot, window) }
        return session
    }

    private func session(for choice: WindowChoice, title: String) -> WindowSession {
        session(slot: "\(choice.app.processIdentifier)|\(choice.launchDate.timeIntervalSince1970)", window: choice.window, title: title)
    }

    /// What identifying a composer window reads over AX: the conversation its page names, and its title.
    /// The page walk can take up to a second, so the bar reads it off the main thread (`select`).
    struct WindowReading {
        let conversation: String?
        let title: String
        init(_ choice: WindowChoice) {
            conversation = conversationIdentity(in: choice.window)
            title = axString(choice.window, kAXTitleAttribute) ?? choice.title
        }
    }

    /// A terminal window's session lasts while the window lives; its title is not part of it, since
    /// terminals retitle windows by what runs in them.
    private func session(forTerminal choice: WindowChoice) -> WindowSession {
        session(slot: "\(choice.app.processIdentifier)|\(choice.launchDate.timeIntervalSince1970)", window: choice.window, title: "")
    }

    /// Which conversation the window shows: verified when the window names it (its page URL), else this
    /// window session, confirmed only if the user said so. App, pid, window and title never decide sameness.
    private func identify(composer: WindowChoice, reading: WindowReading? = nil) -> TargetIdentity {
        let app = composer.app.bundleIdentifier ?? "pid-\(composer.app.processIdentifier)"
        let reading = reading ?? WindowReading(composer)
        if let id = reading.conversation {
            return TargetIdentity(app: app, conversation: id, confidence: .verified)
        }
        let session = session(for: composer, title: reading.title)
        return TargetIdentity(app: app, conversation: "window:\(session.id)", confidence: session.bound ? .confirmed : .unconfirmed)
    }

    /// A terminal never says which conversation an agent in it holds: always this window's session.
    private func identify(terminal choice: WindowChoice) -> TargetIdentity {
        let session = session(forTerminal: choice)
        return TargetIdentity(app: choice.app.bundleIdentifier ?? "pid-\(choice.app.processIdentifier)", conversation: "window:\(session.id)",
                              confidence: session.bound ? .confirmed : .unconfirmed)
    }

    private func identifyDestination() -> TargetIdentity? { composer.map { identify(composer: $0) } ?? terminal.map { identify(terminal: $0) } }

    /// Uses this composer window as the target, with its identity read now (or as given, for snapshots),
    /// and says if it has no message box Add could use yet.
    func select(_ chosen: WindowChoice?, identity: TargetIdentity? = nil) {
        let sameWindow: Bool
        if let chosen, let composer, CFEqual(chosen.window, composer.window) { sameWindow = true } else { sameWindow = false }
        if !sameWindow && (chosen != nil || composer != nil) {
            lastBox = nil
            useSavedFilesOnly = false
        }
        composer = chosen
        if chosen != nil { terminal = nil }
        if let identity { return settle(identity) }
        guard let chosen else { return settle(identifyDestination()) } // A terminal or nothing: no walk.
        // Another window has no identity until it is read; Add reads it again itself before writing.
        if !sameWindow { settle(nil) }
        checkMessageBox()
        render()
        readSequence += 1
        let sequence = readSequence
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reading = WindowReading(chosen)
            DispatchQueue.main.async {
                guard let self, self.composer === chosen, self.readSequence == sequence, !self.busy else { return }
                self.settle(self.identify(composer: chosen, reading: reading))
            }
        }
    }

    /// The target's identity is now `identity`; a different one starts the scope over.
    private func settle(_ identity: TargetIdentity?) {
        let before = target
        target = identity
        if target != before {
            if repeatOffer != nil { say("") }
            scopeChoice = .auto; turnsPopover?.close(); lastBox = nil
            useSavedFilesOnly = false
            if let wait = waitingForFiles { resolveFileWait(wait.id, result: .obsolete) }
        }
        render()
    }

    /// A hint, not an error: the window stays chosen, and Add looks for its box again when pressed.
    /// Read off the main thread: a large window's accessibility tree can take a moment to walk.
    private func checkMessageBox() {
        guard let composer, !busy, AXIsProcessTrusted() else { return clearBoxHint() }
        let window = titledNow(composer)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (field, problem) = inspectComposer(window)
            DispatchQueue.main.async {
                guard let self, self.composer === composer, !self.busy else { return }
                guard field == nil else { return self.clearBoxHint() }
                guard self.statusText.stringValue.isEmpty || self.statusIsBoxHint else { return }
                let app = safeLabel(composer.app.localizedName ?? "the app", limit: 24)
                self.say(problem == "click into its message box once" ? "Click once into the message box in \(app); Add will use it."
                         : "\(app): \(problem). Choose another window, or click into the message box you mean.", glyph: "info")
                self.statusIsBoxHint = true
            }
        }
    }

    /// The chosen window with its title as it is now: a window keeps being the one chosen when the app
    /// retitles it. Whether it still shows the same conversation is `identify`'s question, not this one's.
    private func titledNow(_ choice: WindowChoice) -> WindowChoice {
        WindowChoice(app: choice.app, launchDate: choice.launchDate, window: choice.window,
                     title: axString(choice.window, kAXTitleAttribute) ?? choice.title)
    }

    private func clearBoxHint() {
        if statusIsBoxHint { say("") }
    }

    /// Uses this terminal window as the target.
    func select(terminal choice: WindowChoice) {
        composer = nil
        terminal = choice
        useSavedFilesOnly = false
        select(nil)
    }

    @objc private func toggleBinding() {
        guard let session = composer.map({ session(for: $0, title: axString($0.window, kAXTitleAttribute) ?? $0.title) }) ?? terminal.map({ session(forTerminal: $0) }) else { return }
        if repeatOffer != nil { say("") }
        session.bound.toggle()
        scopeChoice = .auto
        useSavedFilesOnly = false
        settle(identifyDestination())
    }

    /// Rebuilt only when its rows change, so page updates never disturb an open menu.
    private func renderPicker(trusted: Bool) {
        let selected = composer.flatMap { registry.id(ofComposer: $0) } ?? terminal.flatMap { registry.id(ofTerminal: $0) }
        // A scan in progress changes only an empty list's title: a list being re-read stays as it is.
        let signature = "\(trusted)|\(targets.isEmpty && discovering)|\(selected ?? "")|"
            + targets.map { "\($0.id)\u{1F}\($0.app)\u{1F}\($0.window)" }.joined(separator: "\u{1E}")
        guard signature != pickerSignature else { return }
        pickerSignature = signature
        picker.removeAllItems()
        picker.addItem(withTitle: discovering ? "Finding windows…" : targets.isEmpty ? "No open windows" : "Choose a window…")
        picker.item(at: 0)?.isEnabled = false
        // Added as menu items: `addItem(withTitle:)` drops an earlier item with the same title.
        let row = { (target: Target) in
            let title = target.window.isEmpty ? target.app : "\(target.window) · \(target.app)"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = target.id
            item.image = target.icon
            self.picker.menu?.addItem(item)
        }
        targets.filter { !$0.terminal }.forEach(row)
        // Terminals get a one-line mention of a hand-off file to paste; the header says so before one is chosen.
        let terminals = targets.filter(\.terminal)
        if !terminals.isEmpty {
            picker.menu?.addItem(.separator())
            picker.addItem(withTitle: "Terminals · a one-line file mention for you to paste")
            picker.lastItem?.isEnabled = false
            terminals.forEach(row)
        }
        picker.menu?.addItem(.separator())
        picker.addItem(withTitle: "Refresh Window List")
        picker.lastItem?.representedObject = "refresh"
        picker.lastItem?.image = glyph("refresh", size: 14)
        if let selected, let index = picker.itemArray.firstIndex(where: { $0.representedObject as? String == selected }) {
            picker.selectItem(at: index)
        } else { picker.selectItem(at: 0) }
    }

    /// The status line, with up to two small buttons for a question it asks.
    private func say(_ text: String, glyph name: String? = nil, result: Bool = false, actions: [(String, () -> Void)] = []) {
        repeatOffer = nil
        statusIsResult = result
        statusIsAccessHint = false
        statusIsBoxHint = false
        statusText.stringValue = text
        statusText.toolTip = text
        statusGlyph.image = name.flatMap { glyph($0, size: 13) }
        statusGlyph.contentTintColor = switch name {
        case "done": .systemGreen
        case "unverified": .systemOrange
        case "error": .systemRed
        default: .secondaryLabelColor
        }
        statusGlyph.isHidden = name == nil
        statusActions.setViews(actions.map { title, run in
            let button = ClosureButton(title: title, run: run)
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            return button
        }, in: .leading)
        statusActions.isHidden = actions.isEmpty
        fitNotes()
    }

    /// The scope line shows only with something on it, and not under a question (Add Again says it
    /// already); the status gets the second line when it is alone.
    private func fitNotes() {
        scopeRow.isHidden = (scopeDetail.isHidden && bindButton.isHidden) || !statusActions.isHidden
        statusRow.isHidden = statusText.stringValue.isEmpty && statusActions.isHidden
        statusText.maximumNumberOfLines = scopeRow.isHidden ? 2 : 1
    }

    // MARK: targets

    @objc private func findWindows() {
        guard AXIsProcessTrusted(), !discovering else { return render() }
        discovering = true
        render()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = ComposerRegistry.discover()
            DispatchQueue.main.async {
                guard let self else { return }
                self.discovering = false
                self.apply(found)
            }
        }
    }

    /// Takes a discovery as the picker's rows. Internal so snapshots can show rows without real windows.
    func apply(_ found: Discovery) {
        registry.apply(found)
        targets = found.targets
        let aliveSlots = Set(NSWorkspace.shared.runningApplications.compactMap { app in
            app.launchDate.map { "\(app.processIdentifier)|\($0.timeIntervalSince1970)" }
        })
        sessions.removeAll { !aliveSlots.contains($0.slot) }
        // A window that closed takes its identity and box with it before anything else is chosen.
        if let composer, registry.id(ofComposer: composer) == nil { self.composer = nil; lastBox = nil; settle(nil) }
        if let terminal, registry.id(ofTerminal: terminal) == nil { self.terminal = nil; settle(nil) }
        let next = hasDestination ? composer : restoredTarget()
        // The target may show another conversation by now; read it again.
        if busy { return render() }
        select(next)
    }

    @objc private func choose() {
        guard let id = picker.selectedItem?.representedObject as? String else { return }
        if id == "refresh" {
            pickerSignature = "" // Re-render restores the selection the refresh item displaced.
            return findWindows()
        }
        if let choice = registry.terminal(id) {
            say("")
            return select(terminal: choice)
        }
        guard let chosen = registry.choice(id) else { return findWindows() }
        terminal = nil
        remember(chosen)
        say("")
        select(chosen)
    }

    // The last window used, by app and window title, so the next session starts there if it is open.
    private func remember(_ composer: WindowChoice) {
        UserDefaults.standard.set(["app": composer.app.bundleIdentifier ?? "", "title": composer.title],
                                  forKey: "LastTarget")
    }

    private func restoredTarget() -> WindowChoice? {
        guard UserDefaults.standard.bool(forKey: Preferences.restoreLastWindow),
              let last = UserDefaults.standard.dictionary(forKey: "LastTarget") as? [String: String],
              let app = last["app"], !app.isEmpty, let title = last["title"] else { return nil }
        return registry.restorableChoice(app: app, title: title)
    }

    @objc private func allowAccess() {
        guard !busy else { return }
        // macOS shows its prompt in an ordinary window; the floating panel would cover it.
        view.window?.orderOut(nil)
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        say("Turn on Add to Claude in System Settings → Privacy & Security → Accessibility, then reopen this panel.")
        statusIsAccessHint = true
    }

    // MARK: context

    @objc private func showPreview() {
        guard let prepared else { return }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.autoresizingMask = [.width]
        text.string = includingArtifacts(selectedDownloads(prepared), in: prepared.markdown)
        scroll.documentView = text
        let content = NSViewController()
        content.view = scroll
        let popover = NSPopover()
        popover.contentViewController = content
        popover.behavior = .transient
        popover.show(relativeTo: preview.bounds, of: preview, preferredEdge: .maxY)
    }

    // MARK: files

    @objc private func showFiles() {
        filesPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = filesList()
        filesPopover = popover
        popover.show(relativeTo: filesButton.bounds, of: filesButton, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) {
        if notification.object as? NSPopover === filesPopover { filesPopover = nil }
        if notification.object as? NSPopover === turnsPopover { turnsPopover = nil }
    }

    /// One row per file: saved (with its path), downloadable now, or waiting for the chat to fetch it.
    private func filesList() -> NSViewController {
        let rows = fileRows()
        var boxes: [(NSButton, String)] = []
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        for row in rows {
            let box = NSButton(checkboxWithTitle: "\(row.name) · turn \(row.turn)", target: nil, action: nil)
            box.isEnabled = row.saved == nil
            box.state = box.isEnabled ? .on : .off
            box.lineBreakMode = .byTruncatingMiddle
            let state: NSView = row.saved.map { FileDrag($0, verify: row.canDrag) } ?? label("Not downloaded", size: 11, color: .secondaryLabelColor)
            let line = NSStackView(views: [box, NSView(), state])
            line.widthAnchor.constraint(equalToConstant: 380).isActive = true
            list.addArrangedSubview(line)
            if box.isEnabled { boxes.append((box, row.id)) }
        }
        let scroll = NSScrollView()
        scroll.documentView = list
        scroll.hasVerticalScroller = rows.count > 10
        scroll.drawsBackground = false
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(rows.count, 10)) * 26).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 388).isActive = true
        let note = NSTextField(wrappingLabelWithString: "Saved to \(FilesFolder.root.path). Drag a saved file into a chat app's message box.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 388
        let downloadButton = ClosureButton(title: "Download Selected", glyph: "download") { [weak self] in
            let ids = boxes.filter { $0.0.state == .on }.map(\.1)
            guard let self, !ids.isEmpty, !self.busy else { return }
            let page = self.capturePage
            self.say("Downloading \(ids.count) file\(ids.count == 1 ? "" : "s")…", glyph: "waiting")
            self.downloadFiles(ids) { [weak self, weak popover = self.filesPopover] report in
                guard let self, page == self.capturePage else { return }
                if self.filesPopover === popover { popover?.close() }
                self.filesChanged(report)
            }
        }
        downloadButton.isEnabled = !boxes.isEmpty
        let showFolder = ClosureButton(title: "Show Folder", glyph: "folder") {
            try? FileManager.default.createDirectory(at: FilesFolder.root, withIntermediateDirectories: true)
            NSWorkspace.shared.open(FilesFolder.root)
        }
        let headerIcon = NSImageView(image: glyph("attach", size: 14) ?? NSImage())
        headerIcon.contentTintColor = .secondaryLabelColor
        let header = NSStackView(views: [headerIcon, label("Files in this conversation", size: 12, weight: .semibold)])
        header.spacing = 6
        let column = NSStackView(views: [header, scroll, note,
                                         NSStackView(views: [showFolder, NSView(), downloadButton])])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let controller = NSViewController()
        controller.view = column
        // A popover takes its size from here; without it the insets can be clipped.
        column.layoutSubtreeIfNeeded()
        controller.preferredContentSize = column.fittingSize
        return controller
    }

    func filesChanged(_ message: String?) {
        if let message, !busy, statusActions.isHidden { say(message, glyph: "done", result: true) }
        render()
    }

    func saveStatus(_ message: String, success: Bool) {
        guard !busy, statusActions.isHidden else { return }
        say(message, glyph: success ? "done" : "error", result: true)
    }

    @objc private func copyMarkdown() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { return copyLatestExchange() }
        guard !busy, let prepared else { return }
        copyCapture(prepared, scope: nil)
    }

    @objc private func copyLatestExchange() {
        guard !busy, let prepared, let analysis, !prepared.turnList.isEmpty else { return }
        copyCapture(prepared, scope: resolveScope(.latest, turns: prepared.turnList, analysis: analysis))
    }

    private func copyCapture(_ capture: Prepared, scope: ResolvedScope?) {
        let request = UUID()
        copyRequest = request
        let board = copyPasteboard
        let clipboard = board.changeCount
        let files = selectedDownloads(capture)
        let copyText = { [weak self] (markdown: String) in
            guard let self, self.copyRequest == request, !self.busy else { return }
            self.revalidate(capture) { [weak self] current in
                guard let self, self.copyRequest == request, !self.busy else { return }
                self.copyRequest = nil
                guard current else { return self.say("The capture changed. Copy again from the current chat.", glyph: "info", result: true) }
                let text = includingArtifacts(files, in: markdown)
                guard board.changeCount == clipboard else {
                    return self.say("The clipboard changed. Copy again to replace it.", glyph: "info", result: true)
                }
                board.clearContents()
                guard board.setString(text, forType: .string) else {
                    return self.say("Could not write to the clipboard. Try Copy again.", glyph: "error", result: true)
                }
                let message = scope == nil ? "Conversation copied." : "Latest exchange copied."
                self.say("\(message) Paste it where it should go.", glyph: "done", result: true)
            }
        }
        guard let scope, !scope.everything else { return copyText(capture.markdown) }
        project(capture, scope.turns, scope.note) { [weak self] result in
            guard let self, self.copyRequest == request, !self.busy else { return }
            switch result {
            case .success(let text): copyText(text.markdown)
            case .failure(let message):
                self.copyRequest = nil
                self.say(message, glyph: "error", result: true)
            }
        }
    }

    @objc private func saveMarkdown() {
        guard !busy, let prepared else { return }
        let downloads = selectedDownloads(prepared)
        let panel = NSSavePanel()
        panel.level = aboveChatPanel
        panel.nameFieldStringValue = safeLabel(prepared.title, limit: 60).replacingOccurrences(of: "/", with: "-") + ".md"
        panel.allowedContentTypes = [.init(filenameExtension: "md")!]
        panelOpen = true
        panel.begin { [weak self] response in
            self?.panelOpen = false
            guard response == .OK, let url = panel.url else { return }
            let write = { [weak self] (current: Bool) in
                guard current else {
                    self?.saveStatus("The new-chat capture changed. Capture it again before saving.", success: false)
                    return
                }
                do {
                    try Data(includingArtifacts(downloads, in: prepared.markdown).utf8).write(to: url, options: .atomic)
                    self?.saveStatus("Saved \(url.lastPathComponent).", success: true)
                } catch { self?.saveStatus("Could not save there. Choose another folder.", success: false) }
            }
            if prepared.provisionalToken != nil { self?.revalidate(prepared, done: write) }
            else { write(true) }
        }
    }

    // MARK: add

    enum FileWaitResult {
        case downloaded(String?), existing, obsolete, accessRevoked
    }

    /// Wait for attachments unless the user proceeds first. Only the winning event can continue Add.
    func waitForFiles(_ keys: [String], revision: UUID, done: @escaping (FileWaitResult) -> Void) {
        let id = UUID()
        waitingForFiles = (id, revision, done)
        say("Preparing \(keys.count) file\(keys.count == 1 ? "" : "s")…", glyph: "waiting", actions: [
            ("Add with Existing Files", { [weak self] in self?.resolveFileWait(id, result: .existing) })
        ])
        let help = "Add now with saved files and references. Already requested downloads can finish separately."
        statusText.toolTip = help
        if let button = statusActions.views(in: .leading).first as? NSButton {
            button.toolTip = help
            button.setAccessibilityHelp(help)
        }
        downloadFiles(keys) { [weak self] report in self?.resolveFileWait(id, result: .downloaded(report)) }
    }

    private func resolveFileWait(_ id: UUID, result: FileWaitResult) {
        guard let wait = waitingForFiles, wait.id == id else { return }
        waitingForFiles = nil
        wait.done(result)
    }

    /// Add: the scope shown, unless it is exactly what was just added (then it asks first), or there is
    /// nothing new (then it offers the last batch again).
    @objc private func addContext() {
        guard !busy, visibleRequest == nil, hasDestination, let prepared, let scope = currentScope, let analysis else { return }
        if scope.mode == "new" && scope.turns.isEmpty {
            guard !analysis.lastBatch.isEmpty else { return }
            let again = resolveScope(.again, turns: prepared.turnList, analysis: analysis)
            let count = again.turns.count
            return offerRepeat(again, revision: prepared.revision,
                               message: "Nothing new since last add. Add the last \(count == 1 ? "turn" : "\(count) turns") again?")
        }
        if isAlreadyAdded(scope, analysis: analysis) {
            let again = ResolvedScope(mode: "again", turns: scope.turns, note: "added again", everything: scope.everything,
                                      label: scope.label, detail: scope.detail, automatic: false)
            return offerRepeat(again, revision: prepared.revision, message: "Already added — Add again?")
        }
        run(scope)
    }

    private func offerRepeat(_ scope: ResolvedScope, revision: UUID, message: String) {
        let id = UUID()
        let mode = deliveryMode
        say(message, glyph: "info", result: true, actions: [("Add Again", { [weak self] in
            guard let self, self.repeatOffer == id else { return }
            self.say("")
            guard self.prepared?.revision == revision, self.deliveryMode == mode else { return }
            self.run(scope)
        }), ("Cancel", { [weak self] in self?.say("") })])
        repeatOffer = id
    }

    private struct AddIntent {
        let id = UUID()
        let trace = HandoffTrace()
        let capture: Prepared
        let scope: ResolvedScope
        let identity: TargetIdentity
        let useFile: Bool
        let fetchFiles: Bool
        let downloads: [DownloadedArtifact]
    }

    /// Check the selected target without making the panel wait for the other app's AX tree.
    private func run(_ scope: ResolvedScope) {
        guard !busy, hasDestination, let frozen = prepared, let target, !scope.turns.isEmpty else { return }
        let chosen = composer, tab = terminal
        let intent = AddIntent(capture: frozen, scope: scope, identity: target, useFile: usesFilePath,
                               fetchFiles: automaticDownloads && !useSavedFilesOnly, downloads: selectedDownloads(frozen))
        busy = true
        operation = intent.id
        say("Checking the target window…", glyph: "waiting")
        render()
        intent.trace.record(.started, turns: scope.turns.count, scope: scope.mode, target: (chosen ?? tab)?.app.bundleIdentifier)

        let ready: (WindowReading?, Composer?, String) -> Void = { [weak self] reading, selected, problem in
            guard let self, self.operation == intent.id else { return }
            guard self.isTrusted() else { return self.finish("Turn on Accessibility, then Add again.", glyph: "error") }
            guard self.isCurrent(frozen), self.composer === chosen, self.terminal === tab else {
                return self.finish("The source or target changed. Nothing was added.", glyph: "error")
            }
            let identity = chosen.flatMap { choice in reading.map { self.identify(composer: choice, reading: $0) } }
                ?? tab.map { self.identify(terminal: $0) }
            guard identity == target else {
                self.settle(identity)
                return self.finish("The target conversation changed. Check the turns to add, then Add again.", glyph: "error")
            }
            if let chosen, selected == nil {
                let app = safeLabel(chosen.app.localizedName ?? "the app", limit: 24)
                let message = problem == "click into its message box once"
                    ? "Click once into the message box in \(app), then Add again. Nothing was added."
                    : "\(app): \(problem). Nothing was added."
                return self.finish(message, glyph: "error")
            }
            if let selected { self.lastBox = (selected.editor, target.conversation) }
            self.useSavedFilesOnly = false
            intent.trace.record(.targetChecked)
            self.performAdd(intent, selected: selected, tab: tab)
        }

        guard let chosen else { return ready(nil, nil, "") }
        let kept = lastBox.flatMap { $0.conversation == target.conversation ? $0.box : nil }
        DispatchQueue.global(qos: .userInitiated).async {
            let initialFocus = ComposerFocus(chosen.app)
            let reading = WindowReading(chosen)
            let window = WindowChoice(app: chosen.app, launchDate: chosen.launchDate, window: chosen.window, title: reading.title)
            let field: AXUIElement?
            let problem: String
            if let kept, same(axElement(kept, kAXWindowAttribute), window.window),
               axString(kept, kAXRoleAttribute) == kAXTextAreaRole, validWindow(window) {
                field = kept
                problem = ""
            } else {
                (field, problem) = inspectComposer(window)
            }
            guard ComposerFocus(chosen.app) == initialFocus else {
                return DispatchQueue.main.async { ready(reading, nil, "the focus changed while checking the window") }
            }
            let selected = field.map { Composer(choice: window, editor: $0, initialFocus: initialFocus) }
            DispatchQueue.main.async { ready(reading, selected, problem) }
        }
    }

    /// Project the frozen scope and hand it to the same checked editor after any file work.
    private func performAdd(_ intent: AddIntent, selected: Composer?, tab: WindowChoice?) {
        let frozen = intent.capture, scope = intent.scope, identity = intent.identity, trace = intent.trace
        let useFile = intent.useFile
        let downloads = intent.downloads
        let receipt = frozen.sourceId.map {
            log.begin(source: $0, target: identity, mode: scope.mode, turns: scope.turns, attachments: scope.turns.flatMap(\.files))
        }
        let sourceValid: () -> Bool = { [weak self] in
            guard let self, self.operation == intent.id, let current = self.prepared else { return false }
            return current.revision == frozen.revision && self.isCurrent(frozen)
        }
        let valid: () -> Bool = { [weak self] in
            // Files can take a while: confirm the destination again before writing.
            guard let self, self.isTrusted(), sourceValid() else { return false }
            return self.identifyDestination() == identity
        }
        let app = safeLabel((selected?.choice ?? tab)?.app.localizedName ?? "the app", limit: 24)
        let what = scope.everything ? "all \(scope.turns.count) turn\(scope.turns.count == 1 ? "" : "s")"
            : "\(scope.turns.count) turn\(scope.turns.count == 1 ? "" : "s")"
        say("Preparing \(what)…", glyph: "waiting")
        render()

        // For a terminal, the line can always be copied again once the file is written.
        var mention = ""
        let copyLine = { [weak self] (copied: @escaping () -> Void) in
            guard let self, !self.busy else { return }
            let board = NSPasteboard.general
            let change = board.changeCount
            let write = { [weak self] (current: Bool) in
                guard let self, !self.busy else { return }
                guard current, board.changeCount == change else {
                    return self.say("The capture or clipboard changed. Copy again from the current chat.", glyph: "info", result: true)
                }
                board.clearContents()
                guard board.setString(mention, forType: .string) else {
                    return self.say("Could not write the line to the clipboard.", glyph: "error", result: true)
                }
                copied()
            }
            if frozen.provisionalToken != nil { self.revalidate(frozen, done: write) }
            else { write(true) }
        }
        let fail = { [weak self] (message: String) in
            trace.record(.failed)
            if let receipt { self?.log.move(receipt, to: .failed) }
            self?.finish("Failed: \(message)", glyph: "error", actions: mention.isEmpty ? [] : [("Copy Line", { [weak self] in
                copyLine {
                    self?.say("The line is on the clipboard: click where it should go and press ⌘V. Nothing was run.", glyph: "done", result: true)
                }
            })])
        }
        let appendPrepared = { [weak self] (text: Prepared, downloadReport: String?) in
            guard let self, valid() else { return fail("The conversation changed. Nothing was added.") }
            let targetFolder = useFile ? FilesFolder.folder(for: frozen.title) : nil
            let (body, filesNote) = self.withFiles(text, targetFolder)
            let appendix = includingArtifacts(downloads, in: "")
            let markdown = useFile ? body.indexed(appendix: appendix) : body.markdown + appendix
            guard markdown.utf8.count <= maximumMarkdownBytes else {
                return fail("This hand-off exceeds 16 MiB. Choose fewer turns.")
            }
            guard useFile || markdown.utf8.count <= maximumTextBytes else {
                return fail("\(what.prefix(1).uppercased() + what.dropFirst()) come to \(ByteCountFormatter.string(fromByteCount: Int64(markdown.utf8.count), countStyle: .file)), over the 2 MB a message box takes. Switch to File path, choose fewer turns, or Save.")
            }
            // Default for local agents (and always for terminals): write the hand-off to a local file
            // and deliver a one-line `@"<path>"` mention.
            var fileName = ""
            var filePath = ""
            if useFile {
                let scopeTag = HandoffFiles.scopeTag(turns: scope.turns, everything: scope.everything)
                let name = HandoffFiles.name(conversation: frozen.sourceId, window: identity.conversation, unsaved: frozen.revision.uuidString, scope: scopeTag)
                switch HandoffFiles.shared.write(markdown, title: frozen.title, name: name) {
                case .failure(let problem): return fail(problem.message)
                case .success(let path):
                    // The path was checked before writing; a mention of it always exists.
                    mention = handoffMention(path.path) ?? ""
                    fileName = path.lastPathComponent
                    filePath = path.path
                }
            }
            trace.record(.insertAttempted, files: text.attachments.count + downloads.count, bytes: markdown.utf8.count, checks: text.checks)
            if let receipt { self.log.move(receipt, to: .insertionAttempted) }
            self.say("Adding \(what) to \(app)…", glyph: "waiting")
            let payload = useFile ? mention : markdown
            let deliver = { (done: @escaping (String, AddOutcome) -> Void) in
                if let selected {
                    appendToComposer(selected, text: payload, operationValid: valid, revalidateSource: { reply in
                        if frozen.provisionalToken != nil { self.revalidate(frozen, done: reply) }
                        else { reply(sourceValid()) }
                    }, completion: done)
                } else if let tab {
                    let copy = { (current: Bool) in
                        guard current else { return done("The new-chat capture changed. Nothing was copied.", .failed) }
                        handToTerminal(tab, line: mention, operationValid: valid, completion: done)
                    }
                    if frozen.provisionalToken != nil { self.revalidate(frozen, done: copy) }
                    else { copy(true) }
                }
            }
            deliver { [weak self] message, outcome in
                guard let self else { return }
                let files = filesNote.isEmpty ? "" : " " + filesNote
                switch outcome {
                case .inserted:
                    trace.record(.inserted)
                    if let receipt { self.log.move(receipt, to: .composerInserted) }
                    self.scopeChoice = .auto
                    if useFile {
                        self.finish("Added \(what) as \(fileName) to \(app). Nothing was sent.\(files)", glyph: "done")
                        self.statusText.toolTip = "Saved \(what) to \(filePath) and inserted \(mention).\(files)"
                    } else {
                        self.finish("Added \(what) to the draft in \(app). Nothing was sent.\(files)", glyph: "done")
                    }
                case .unconfirmed:
                    trace.record(.unconfirmed)
                    if let receipt { self.log.move(receipt, to: .unknown) }
                    let there = { [weak self] (receipt: String) in
                        ("It's There", { trace.record(.confirmedByUser); self?.settle(receipt, inserted: true) })
                    }
                    guard tab != nil else {
                        return self.finish("Could not confirm. \(message)\(files)", glyph: "unverified", actions: receipt.map { receipt in
                            [there(receipt),
                             ("It's Not", { [weak self] in trace.record(.declinedByUser); self?.settle(receipt, inserted: false) })]
                        } ?? [])
                    }
                    // A terminal's line is pasted by the user, so whether it landed is theirs to say. Copying
                    // again keeps the question open, so a second paste can still be counted.
                    func ask(_ text: String) {
                        self.finish(text, glyph: "info", actions: (receipt.map { [there($0)] } ?? []) + [("Copy Again", {
                            copyLine { ask("Line copied again: click where it goes and press ⌘V. Nothing runs.") }
                        })])
                    }
                    // Two lines fit beside the buttons; the file's name is in the tooltip.
                    ask("\(message)\(files)")
                    self.statusText.toolTip = "Saved \(what) as \(fileName). \(message)\(files)"
                case .failed:
                    fail(message)
                }
                if let downloadReport, outcome != .failed, let detail = self.statusText.toolTip {
                    self.statusText.toolTip = detail + "\n" + downloadReport
                }
            }
        }
        let append = { [weak self] (text: Prepared, downloadReport: String?) in
            if frozen.provisionalToken == nil { return appendPrepared(text, downloadReport) }
            guard let self else { return }
            self.revalidate(frozen) { current in
                guard current else { return fail("The new-chat capture changed. Capture it again before adding.") }
                appendPrepared(text, downloadReport)
            }
        }
        let withFiles = { [weak self] (text: Prepared) in
            // Files first, so their lines can point at local copies.
            guard let self, intent.fetchFiles, !text.attachments.isEmpty else { return append(text, nil) }
            self.waitForFiles(text.attachments.map(\.key), revision: frozen.revision) { result in
                guard self.isTrusted() else { return fail("Turn on Accessibility to add to the target again.") }
                switch result {
                case .downloaded(let report):
                    trace.record(.filesFetched, files: text.attachments.count)
                    append(text, report)
                case .existing:
                    trace.record(.filesSkipped, files: text.attachments.count)
                    append(text, nil)
                case .obsolete:
                    fail("The source or target changed. Nothing was added.")
                case .accessRevoked:
                    fail("Turn on Accessibility to add to the target again.")
                }
            }
        }
        if scope.everything { return withFiles(frozen) }
        project(frozen, scope.turns, scope.note) { result in
            switch result {
            case .success(let text):
                trace.record(.projected, turns: scope.turns.count, bytes: text.markdown.utf8.count)
                withFiles(frozen.projected(text))
            case .failure(let message): fail(message)
            }
        }
    }

    /// The user's answer to "Could not confirm": it is in the draft, or it is not.
    private func settle(_ receipt: String, inserted: Bool) {
        log.move(receipt, to: inserted ? .composerInserted : .failed, byUser: true)
        if inserted { scopeChoice = .auto }
        say(inserted ? "Marked as added. Nothing was sent." : "Marked as not added. Add again when ready.",
            glyph: inserted ? "done" : "info", result: true)
        render()
    }

    private func finish(_ message: String, glyph name: String, actions: [(String, () -> Void)] = []) {
        busy = false
        say(message, glyph: name, result: true, actions: actions)
        render()
    }
}

/// A scope choice carried by a menu item.
private final class ScopeBox: NSObject {
    let choice: ScopeChoice
    init(_ choice: ScopeChoice) { self.choice = choice }
}
