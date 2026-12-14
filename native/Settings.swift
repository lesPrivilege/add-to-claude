import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import Security
import SwiftUI

/// What the user can change, kept in UserDefaults. The files folder lives with `FilesFolder`.
enum Preferences {
    static let keepPanelOpen = "KeepPanelOpen"
    static let showAtLaunch = "ShowAtLaunch"
    static let shortcut = "ToggleShortcut"
    static let restoreLastWindow = "RestoreLastWindow"
    static let downloadOnAdd = "DownloadOnAdd"
    static let deliveryMode = "DeliveryMode"
    static let hibernateAfter = "HibernateAfterSeconds"
    /// Apps seen to ignore AX text insertion; Add pastes into them without waiting first.
    static let appsUsingPaste = ignoringKey

    static func register() {
        let defaults: [String: Any] = [keepPanelOpen: false, showAtLaunch: true, shortcut: Shortcut.none.rawValue,
                                       restoreLastWindow: true, downloadOnAdd: true,
                                       deliveryMode: DeliveryMode.filePath.rawValue,
                                       hibernateAfter: HibernateDelay.fiveMinutes.rawValue]
        UserDefaults.standard.register(defaults: defaults.merging(HistoryKeys.defaults) { $1 })
    }

    static var pinned: Bool {
        get { UserDefaults.standard.bool(forKey: keepPanelOpen) }
        set { UserDefaults.standard.set(newValue, forKey: keepPanelOpen) }
    }
}

/// How long after hiding an idle panel before unloading the embedded WKWebView to release WebKit memory.
enum HibernateDelay: Int, CaseIterable, Identifiable {
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1800
    case never = 0

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .oneMinute: "After 1 minute"
        case .fiveMinutes: "After 5 minutes"
        case .fifteenMinutes: "After 15 minutes"
        case .thirtyMinutes: "After 30 minutes"
        case .never: "Never"
        }
    }
    var seconds: TimeInterval { TimeInterval(rawValue) }
    static var current: HibernateDelay {
        if UserDefaults.standard.object(forKey: Preferences.hibernateAfter) == nil { return .fiveMinutes }
        return HibernateDelay(rawValue: UserDefaults.standard.integer(forKey: Preferences.hibernateAfter)) ?? .fiveMinutes
    }
}

/// How Add delivers a conversation to a composer window. Terminals always receive a one-line file mention.
enum DeliveryMode: String, CaseIterable, Identifiable {
    case filePath = "file_path"
    case pasteText = "paste_text"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .filePath: "File path (@\"…\")"
        case .pasteText: "Paste full text"
        }
    }
    static var current: DeliveryMode {
        DeliveryMode(rawValue: UserDefaults.standard.string(forKey: Preferences.deliveryMode) ?? "") ?? .filePath
    }
}

/// A few fixed global shortcuts for showing the panel; no recorder, no conflicts to manage.
enum Shortcut: String, CaseIterable, Identifiable {
    case none, optionSpace, controlOptionSpace, shiftCommandSpace
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "None"
        case .optionSpace: "⌥ Space"
        case .controlOptionSpace: "⌃⌥ Space"
        case .shiftCommandSpace: "⇧⌘ Space"
        }
    }
    fileprivate var modifiers: Int? {
        switch self {
        case .none: nil
        case .optionSpace: optionKey
        case .controlOptionSpace: controlKey | optionKey
        case .shiftCommandSpace: shiftKey | cmdKey
        }
    }
    static var current: Shortcut { Shortcut(rawValue: UserDefaults.standard.string(forKey: Preferences.shortcut) ?? "") ?? .none }
}

/// One system-wide hot key through Carbon, which needs no Accessibility or input-monitoring grant.
final class Hotkey {
    private var key: EventHotKeyRef?
    private var registered = Shortcut.none
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<Hotkey>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { hotkey.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    /// Returns false when another app already holds the combination.
    @discardableResult
    func use(_ shortcut: Shortcut) -> Bool {
        guard shortcut != registered else { return true }
        if let key { UnregisterEventHotKey(key) }
        key = nil
        registered = .none
        guard let modifiers = shortcut.modifiers else { return true }
        let id = EventHotKeyID(signature: OSType(0x6768_6F66), id: 1) // "ghof"
        guard RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &key) == noErr
        else { key = nil; return false }
        registered = shortcut
        return true
    }
}

/// What Settings shows of the updater (Updates.swift, which links Sparkle); nil in tests and snapshots.
protocol UpdateControls: AnyObject {
    var automaticallyChecks: Bool { get set }
    var automaticallyInstalls: Bool { get set }
    var lastCheck: Date? { get }
    var canCheck: Bool { get }
    func checkNow()
}

/// The separate Settings window. Releases its SwiftUI hosting hierarchy on close so zero background timers or state remain.
final class SettingsWindow: NSObject, NSWindowDelegate {
    var reload: () -> Void = {}
    var signOut: () -> Void = {}
    var clearWebCache: () -> Void = {}
    var sleepPage: (@escaping (String?) -> Void) -> Void = { $0(nil) }
    var isSleeping: () -> Bool = { false }
    var shortcutTaken: () -> Bool = { false }
    var updates: UpdateControls?
    /// Called when the window closes, so whatever it stood in for can come back.
    var closed: () -> Void = {}
    private var window: NSPanel?

    var isKey: Bool { window?.isKeyWindow == true }
    var isVisible: Bool { window?.isVisible == true }
    func close() { window?.close() }

    /// Shows Settings with its top-left corner at `topLeft` (screen coordinates), or centred.
    func show(at topLeft: NSPoint? = nil) {
        if window == nil {
            let view = SettingsView(
                reload: { [weak self] in self?.reload() },
                signOut: { [weak self] in self?.signOut() },
                clearWebCache: { [weak self] in self?.clearWebCache() },
                sleepPage: { [weak self] done in
                    guard let self else { return done("The chat page is closed.") }
                    self.sleepPage(done)
                },
                isSleeping: { [weak self] in self?.isSleeping() ?? false },
                shortcutTaken: { [weak self] in self?.shortcutTaken() ?? false },
                updates: updates)
            let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: view)
            window.setContentSize(NSSize(width: 480, height: 560))
            window.hidesOnDeactivate = false
            window.becomesKeyOnlyIfNeeded = false
            window.title = "Add to Claude Settings"
            window.level = aboveChatPanel
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.delegate = self
            window.center()
            self.window = window
        }
        if let topLeft { window?.setFrameTopLeftPoint(topLeft) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        closed()
    }
}

/// How this copy is signed: a stable identity keeps macOS permissions across updates; ad-hoc does not.
struct Signing {
    let summary: String
    let stable: Bool

    static let current: Signing = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any] else { return Signing(summary: "Unsigned", stable: false) }
        if let leaf = (values[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
           let name = SecCertificateCopySubjectSummary(leaf) as String? {
            return Signing(summary: "Signed by \(name)", stable: true)
        }
        return Signing(summary: "Ad-hoc · permissions reset on update", stable: false)
    }()
}

private struct SettingsView: View {
    private let signing = Signing.current
    let reload: () -> Void
    let signOut: () -> Void
    let clearWebCache: () -> Void
    let sleepPage: (@escaping (String?) -> Void) -> Void
    let isSleeping: () -> Bool
    let shortcutTaken: () -> Bool
    let updates: UpdateControls?

    @AppStorage(Preferences.keepPanelOpen) private var pinned = false
    @AppStorage(Preferences.showAtLaunch) private var showAtLaunch = true
    @AppStorage(Preferences.shortcut) private var shortcut = Shortcut.none
    @AppStorage(Preferences.restoreLastWindow) private var restoreLast = true
    @AppStorage(Preferences.downloadOnAdd) private var downloadOnAdd = true
    @AppStorage(Preferences.deliveryMode) private var deliveryMode = DeliveryMode.filePath
    @AppStorage(Preferences.hibernateAfter) private var hibernateAfter = HibernateDelay.fiveMinutes.rawValue
    @AppStorage(HistoryKeys.remember) private var rememberAdded = true
    @AppStorage(HistoryKeys.days) private var historyDays = 30
    @State private var confirmClear = false
    @State private var cacheCleared = false
    @State private var sleeping = false
    @State private var sleepMessage: String?
    @State private var checkingSleep = false
    private let statusTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    @State private var pasteApps = SettingsView.pastedApps()
    @State private var login = SMAppService.mainApp.status
    @State private var loginProblem = false
    @State private var folder = FilesFolder.root
    @State private var trusted = AXIsProcessTrusted()
    @State private var confirmSignOut = false
    @State private var taken = false
    @State private var lastCheck: Date?
    @State private var canCheck = true
    @State private var checksDaily = true
    @State private var installsOnQuit = true

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { login == .enabled || login == .requiresApproval },
                                                      set: setLogin))
                if login == .requiresApproval {
                    note("Approve Add to Claude in System Settings → General → Login Items.")
                } else if loginProblem {
                    note("macOS did not accept the login item. Move Add to Claude to Applications and try again.")
                }
                Toggle("Show the panel when Add to Claude opens", isOn: $showAtLaunch)
                Toggle("Keep the panel open when switching apps", isOn: $pinned)
                Picker("Shortcut to show the panel", selection: $shortcut) {
                    ForEach(Shortcut.allCases) { Text($0.title).tag($0) }
                }
                if taken { note("Another app uses \(shortcut.title). Choose another.") }
            } header: { sectionHeader("General", glyph: "settings") }

            Section {
                Picker("Add to composer as", selection: $deliveryMode) {
                    ForEach(DeliveryMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Start with the last window used", isOn: $restoreLast)
                Toggle("Download the conversation's files when adding", isOn: $downloadOnAdd)
                LabeledContent("Files folder") {
                    HStack(spacing: 6) {
                        Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(folder.path)
                        Button("Choose…") { FilesFolder.choose(); folder = FilesFolder.root }
                        Button { reveal(folder) } label: { glyphImage("folder") }
                            .buttonStyle(.borderless).help("Show in Finder")
                    }
                }
                if !pasteApps.isEmpty {
                    LabeledContent("Pasted with ⌘V") {
                        HStack(spacing: 6) {
                            Text(pasteApps.joined(separator: ", ")).lineLimit(1).foregroundStyle(.secondary)
                            Button("Reset") {
                                UserDefaults.standard.removeObject(forKey: Preferences.appsUsingPaste)
                                pasteApps = []
                            }
                                .help("Try typing into these apps again before pasting")
                        }
                    }
                }
            } header: { sectionHeader("Hand-off", glyph: "brand") }

            Section {
                Toggle("Remember what was added", isOn: $rememberAdded)
                    .onChange(of: rememberAdded) {
                        DeliveryLog.shared.preferencesChanged()
                        SavedFiles.shared.preferencesChanged()
                    }
                Picker("Keep for", selection: $historyDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                .disabled(!rememberAdded)
                .onChange(of: historyDays) {
                    DeliveryLog.shared.prune()
                    SavedFiles.shared.prune()
                }
                LabeledContent("History") {
                    Button("Clear History…") { confirmClear = true }
                }
                note(rememberAdded
                     ? "So Add can offer only what is new in a conversation it can identify, and reuse files it already saved. Kept on this Mac: ids, positions, hashes, times and where files were saved, never message text."
                     : "Add remembers what was added only until you quit.")
            } header: { sectionHeader("History", glyph: "waiting") }

            Section {
                Picker("Unload ChatGPT when hidden", selection: $hibernateAfter) {
                    ForEach(HibernateDelay.allCases) { Text($0.title).tag($0.rawValue) }
                }
                LabeledContent("WebKit page") {
                    HStack(spacing: 6) {
                        Text(sleeping ? "Sleeping" : "Active").foregroundStyle(.secondary)
                        Button("Sleep Now") {
                            checkingSleep = true
                            sleepPage { message in
                                sleepMessage = message
                                sleeping = isSleeping()
                                checkingSleep = false
                            }
                        }.disabled(sleeping || checkingSleep || pinned)
                    }
                }
                note(sleepMessage ?? "The page stays active while pinned, replying, downloading, or holding an unsent draft.")
                LabeledContent("Web cache") {
                    Button(sleeping ? "Clear Cache" : "Clear and Reload") { clearWebCache(); cacheCleared = true; sleeping = isSleeping() }
                }
                note(cacheCleared ? "Cleared. Your ChatGPT sign-in is kept."
                     : "Try this first if the ChatGPT page misbehaves. Your sign-in is kept.")
                LabeledContent("Diagnostics") {
                    Button("Export…") { Diagnostics.export() }
                }
                note("This session's hand-off steps, times and sizes. Never message text, titles, file names or paths.")
                note("Clearing never touches files you downloaded, your settings or your sign-in.")
            } header: { sectionHeader("Storage & Memory", glyph: "folder") }

            Section {
                LabeledContent("Accessibility") {
                    HStack(spacing: 6) {
                        Label { Text(trusted ? "Allowed" : "Not allowed") } icon: { glyphImage(trusted ? "done" : "lock") }
                            .foregroundStyle(trusted ? Color.secondary : Color.orange)
                        if !trusted {
                            Button("Open System Settings…") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                            }
                        }
                    }
                }
                LabeledContent("ChatGPT") {
                    HStack(spacing: 6) {
                        Button("Reload") { reload(); sleeping = isSleeping() }
                        Button("Sign Out…", role: .destructive) { confirmSignOut = true }
                    }
                }
            } header: { sectionHeader("Access", glyph: "lock") }

            Section {
                LabeledContent("Version") {
                    Text([Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                          (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).map { "(\($0))" }]
                        .compactMap { $0 }.joined(separator: " ")).foregroundStyle(.secondary).textSelection(.enabled)
                }
                LabeledContent("Signature") {
                    Label { Text(signing.summary) } icon: { glyphImage(signing.stable ? "done" : "info") }
                        .foregroundStyle(signing.stable ? Color.secondary : Color.orange)
                        .help(signing.stable ? "Updates signed the same way keep the Accessibility permission."
                              : "Ad-hoc builds change their signature, so macOS asks for Accessibility after every update. Run scripts/make-signing-identity.sh once, then rebuild.")
                }
                if let updates {
                    Toggle("Check for updates daily", isOn: $checksDaily)
                        .onChange(of: checksDaily) { updates.automaticallyChecks = checksDaily }
                    Toggle("Download and install updates when quitting", isOn: $installsOnQuit)
                        .onChange(of: installsOnQuit) { updates.automaticallyInstalls = installsOnQuit }
                        .disabled(!checksDaily)
                    LabeledContent("Updates") {
                        HStack(spacing: 6) {
                            if let lastCheck {
                                Text("Checked \(lastCheck.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                            }
                            Button("Check Now") { updates.checkNow() }.disabled(!canCheck)
                        }
                    }
                    note("Each check asks GitHub for this project's update feed. GitHub sees your IP address, this app's and Sparkle's versions, and your preferred languages; nothing else is sent. An update is installed only if it is signed with the project's update key.")
                }
            } header: { sectionHeader("About", glyph: "info") } footer: {
                Text("Add to Claude · reads only the page you are on, never sends for you")
                    .font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 560)
        .onChange(of: shortcut) { taken = shortcut != .none && shortcutTaken() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .onReceive(statusTick) { _ in
            sleeping = isSleeping()
            lastCheck = updates?.lastCheck
            canCheck = updates?.canCheck ?? false
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: NSNotification.Name("com.apple.accessibility.api"))) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { trusted = AXIsProcessTrusted() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            pasteApps = SettingsView.pastedApps()
        }
        .onAppear {
            refresh()
            checksDaily = updates?.automaticallyChecks ?? false
            installsOnQuit = updates?.automaticallyInstalls ?? false
        }
        .confirmationDialog("Clear what Add to Claude remembers adding?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) {
                DeliveryLog.shared.clear()
                SavedFiles.shared.clear()
                HandoffFiles.shared.clear()
            }
        } message: {
            Text("The next Add into any conversation offers all turns again and downloads its files again. The hand-off files written for terminals are removed. Your conversations, drafts and saved files are not touched.")
        }
        .confirmationDialog("Sign out of ChatGPT in Add to Claude?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { signOut(); sleeping = isSleeping() }
        } message: {
            Text("This clears the panel's cookies and site data. Your conversations stay on ChatGPT.")
        }
    }

    private func refresh() {
        trusted = AXIsProcessTrusted()
        login = SMAppService.mainApp.status
        pasteApps = SettingsView.pastedApps()
        lastCheck = updates?.lastCheck
        canCheck = updates?.canCheck ?? false
        sleeping = isSleeping()
        if let updates {
            if checksDaily != updates.automaticallyChecks { checksDaily = updates.automaticallyChecks }
            if installsOnQuit != updates.automaticallyInstalls { installsOnQuit = updates.automaticallyInstalls }
        }
    }

    private static func pastedApps() -> [String] {
        (UserDefaults.standard.stringArray(forKey: Preferences.appsUsingPaste) ?? []).map { id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = false
        } catch { loginProblem = on }
        login = SMAppService.mainApp.status
    }

    private func reveal(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func sectionHeader(_ title: String, glyph name: String) -> some View {
        Label { Text(title) } icon: { glyphImage(name) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func glyphImage(_ name: String) -> Image {
        glyph(name, size: 14).map { Image(nsImage: $0) } ?? Image(nsImage: NSImage())
    }
}
