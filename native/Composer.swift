import AppKit
import ApplicationServices

let maximumTextBytes = 2 * 1024 * 1024
let accessibilityTimeout: Float = 0.15

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    guard AXUIElementSetMessagingTimeout(element, accessibilityTimeout) == .success else { return nil }
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func axElement(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    let result = value as! AXUIElement
    guard AXUIElementSetMessagingTimeout(result, accessibilityTimeout) == .success else { return nil }
    return result
}

func axString(_ element: AXUIElement, _ name: String) -> String? {
    attribute(element, name) as? String
}

func sameTextUnits(_ actual: String?, _ expected: String) -> Bool {
    guard let actual else { return false }
    // Swift String equality accepts canonical normalization; AX offsets and exact receipts cannot.
    return actual.utf16.elementsEqual(expected.utf16)
}

func axSettable(_ element: AXUIElement, _ name: String) -> Bool {
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
}

func selectedRange(_ element: AXUIElement) -> CFRange? {
    guard let value = attribute(element, kAXSelectedTextRangeAttribute),
          CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    return range
}

func same(_ lhs: AXUIElement?, _ rhs: AXUIElement) -> Bool {
    guard let lhs else { return false }
    return CFEqual(lhs, rhs)
}

func safeLabel(_ text: String, limit: Int = 90) -> String {
    let visible = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    return String(String.UnicodeScalarView(visible)).prefix(limit).description
}

func isTerminal(_ app: NSRunningApplication) -> Bool { isTerminalBundle(app.bundleIdentifier ?? "") }

/// A terminal app by a whole word of its bundle id (`com.apple.Terminal`, `com.mitchellh.ghostty`,
/// `dev.warp.Warp-Stable`), so an app that merely has such a word inside a longer one is not taken for one.
func isTerminalBundle(_ id: String) -> Bool {
    let words = Set(id.lowercased().split { $0 == "." || $0 == "-" || $0 == "_" }.map(String.init))
    return !words.isDisjoint(with: ["terminal", "iterm2", "warp", "alacritty", "kitty", "wezterm", "ghostty", "hyper", "tabby", "rio", "termius"])
}

final class WindowChoice: NSObject {
    let app: NSRunningApplication
    let launchDate: Date
    let window: AXUIElement
    let title: String
    var identityOrdinal = 0
    var needsIdentityCue = false

    convenience init?(app: NSRunningApplication, window: AXUIElement) {
        guard let launchDate = app.launchDate else { return nil }
        self.init(app: app, launchDate: launchDate, window: window, title: axString(window, kAXTitleAttribute) ?? "Untitled window")
    }

    init(app: NSRunningApplication, launchDate: Date, window: AXUIElement, title: String) {
        self.app = app
        self.launchDate = launchDate
        self.window = window
        self.title = title
    }

    func displayLabel(limit: Int = 90) -> String {
        let label = safeLabel(title, limit: limit)
        return needsIdentityCue ? "\(label) · #\(identityOrdinal)" : label
    }
}

struct Composer {
    let choice: WindowChoice
    let editor: AXUIElement
    var initialFocus: ComposerFocus? = nil
}


func validWindow(_ choice: WindowChoice) -> Bool {
    guard !choice.app.isTerminated, choice.app.launchDate == choice.launchDate, !isTerminal(choice.app) else { return false }
    let app = AXUIElementCreateApplication(choice.app.processIdentifier)
    guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement], windows.contains(where: { CFEqual($0, choice.window) }) else { return false }
    return (axString(choice.window, kAXTitleAttribute) ?? "Untitled window") == choice.title
}

private enum WindowWalk { case descend, skipChildren, stop }

/// Visit accessible nodes breadth-first. An interrupted walk cannot prove uniqueness.
private func walkWindow(_ window: AXUIElement, limit: Int, depthLimit: Int,
                        visit: (AXUIElement, String) -> WindowWalk) -> Bool {
    var queue: [(AXUIElement, Int)] = [(window, 0)]
    let deadline = ContinuousClock.now + .seconds(1)
    var index = 0
    while index < queue.count {
        let (element, depth) = queue[index]
        index += 1
        guard ContinuousClock.now < deadline, let role = axString(element, kAXRoleAttribute) else { return false }
        switch visit(element, role) {
        case .stop: return false
        case .skipChildren: continue
        case .descend: break
        }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) {
        case .noValue, .attributeUnsupported: continue
        case .success:
            guard let children = value as? [AXUIElement] else { return false }
            if children.isEmpty { continue }
            guard depth < depthLimit, children.count <= limit - queue.count else { return false }
            queue.append(contentsOf: children.map { ($0, depth + 1) })
        default: return false
        }
    }
    return true
}

/// The window's message box when the app reports no focused element: the text area marked focused,
/// or else the only writable text area in the window. Ambiguity returns nil. Bounded walk.
func windowTextArea(in window: AXUIElement) -> AXUIElement? {
    var focused: [AXUIElement] = [], writable: [AXUIElement] = []
    let complete = walkWindow(window, limit: 4000, depthLimit: 60) { element, role in
        if role == kAXTextAreaRole, axSettable(element, kAXSelectedTextAttribute) {
            writable.append(element)
            if attribute(element, kAXFocusedAttribute) as? Bool == true { focused.append(element) }
        }
        return focused.count > 1 ? .stop : .descend
    }
    guard complete else { return nil }
    if focused.count == 1 { return focused[0] }
    return focused.isEmpty && writable.count == 1 ? writable[0] : nil
}

/// The chosen window's message box, read without activating its app.
func focusedComposer(_ choice: WindowChoice) -> AXUIElement? { inspectComposer(choice).field }

/// The chosen window's message box, or why there is none, in words the bar can show. The box the window
/// has focus in counts first; otherwise the text area marked focused, or the window's only writable text
/// area (`windowTextArea`), so a window chosen without clicking into its box still works when its box
/// is unambiguous. Several boxes and none focused is not guessed at.
func inspectComposer(_ choice: WindowChoice) -> (field: AXUIElement?, problem: String) {
    guard AXIsProcessTrusted() else { return (nil, "Accessibility is off") }
    guard validWindow(choice) else { return (nil, "the window closed or changed") }
    if let field = keyboardComposer(choice) { return (field, "") }
    guard let field = windowTextArea(in: choice.window) else { return (nil, "click into its message box once") }
    if let problem = messageBoxProblem(field) { return (nil, problem) }
    return (field, "")
}

/// The text area that has the keyboard in the chosen window: where a ⌘V sent to the app lands. Electron
/// apps (Claude, for one) report no focused element while in the background, and drop the text area's
/// own focus mark once another app is used; then the window's message box as `windowTextArea` finds it.
func keyboardComposer(_ choice: WindowChoice) -> AXUIElement? {
    let app = AXUIElementCreateApplication(choice.app.processIdentifier)
    guard same(axElement(app, kAXFocusedWindowAttribute), choice.window),
          let field = axElement(app, kAXFocusedUIElementAttribute) ?? windowTextArea(in: choice.window),
          same(axElement(field, kAXWindowAttribute), choice.window), messageBoxProblem(field) == nil else { return nil }
    return field
}

/// Why this element cannot take the conversation, or nil when it can.
private func messageBoxProblem(_ field: AXUIElement) -> String? {
    let role = axString(field, kAXRoleAttribute) ?? "no role"
    guard role == kAXTextAreaRole else { return "click into its message box once" }
    guard axSettable(field, kAXSelectedTextRangeAttribute), axSettable(field, kAXSelectedTextAttribute) else {
        return "its message box does not accept inserted text"
    }
    let semantics = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, "AXIdentifier"].compactMap { axString(field, $0) }.joined(separator: " ").lowercased()
    // Fail closed for accessible names that explicitly identify a shell or code pane.
    guard !["terminal", "shell", "source editor", "code editor", "source code", "editor contents", "monaco"].contains(where: { semantics.contains($0) }) else {
        return "it looks like a terminal or code editor"
    }
    return nil
}

/// Whether the chosen window has the app's focus on something that takes no typing (not a text field
/// or text area), so focusing its message box takes nothing from the user.
private func focusIsNotTyping(_ choice: WindowChoice) -> Bool {
    let app = AXUIElementCreateApplication(choice.app.processIdentifier)
    guard same(axElement(app, kAXFocusedWindowAttribute), choice.window) else { return false }
    guard let focused = axElement(app, kAXFocusedUIElementAttribute) else { return true }
    let role = axString(focused, kAXRoleAttribute) ?? ""
    return ![kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(role)
}

/// Where the app's keyboard focus is, so Add can detect movement during preparation.
struct ComposerFocus: Equatable {
    let window: AXUIElement?
    let editor: AXUIElement?

    init(_ app: NSRunningApplication) {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        window = axElement(element, kAXFocusedWindowAttribute)
        editor = axElement(element, kAXFocusedUIElementAttribute)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        func matches(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
            if let b { return same(a, b) }
            return a == nil
        }
        return matches(lhs.window, rhs.window) && matches(lhs.editor, rhs.editor)
    }
}


/// What an append ended with. Only `inserted` means the text was read back from the draft; `unconfirmed`
/// means the draft changed but the text could not be confirmed; `failed` means nothing was added.
enum AddOutcome { case inserted, unconfirmed, failed }

/// A stable conversation id read from a target page's URL, or nil. Only exact, known shapes count:
/// a Claude chat (https://claude.ai/chat/<uuid>) and a Claude Code session in Claude for Mac
/// (https://claude.ai/epitaxy/local_<uuid>, seen on the owner's Mac on 2026-10-16).
/// Window titles, app names and paste history never do.
func targetConversationId(_ text: String) -> String? {
    let uuid = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    guard text.utf8.count <= 4096, let url = URL(string: text), url.scheme == "https", url.host == "claude.ai",
          url.user == nil, url.password == nil, url.port == nil,
          url.path.range(of: "^/(chat/\(uuid)|epitaxy/(local_)?\(uuid))/?$", options: .regularExpression) != nil
    else { return nil }
    let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
    return "claude.ai" + path.lowercased()
}

/// The target's own conversation id, when the window shows a web page that names one in its URL
/// (Claude for Mac is a web app: its inner AXWebArea carries `AXURL`, e.g. https://claude.ai/epitaxy/local_<uuid>).
/// Several web areas naming different conversations is ambiguous: no id. Bounded walk, no activation.
func conversationIdentity(in window: AXUIElement) -> String? { conversationPage(in: window, includeTitle: false)?.id }

/// The conversation a window shows: its id and, when the page has one, its title (for the picker only).
func conversationPage(in window: AXUIElement, includeTitle: Bool = true) -> (id: String, title: String?)? {
    var found = axString(window, kAXDocumentAttribute).flatMap(targetConversationId)
    var title: String?
    let complete = walkWindow(window, limit: 2000, depthLimit: 12) { element, role in
        guard role == "AXWebArea" else { return .descend }
        let value = attribute(element, kAXURLAttribute)
        let text = (value as? URL)?.absoluteString ?? value as? String
        if let text, let id = targetConversationId(text) {
            if let found, found != id { return .stop }
            found = id
            if includeTitle { title = axString(element, kAXTitleAttribute).map { safeLabel($0, limit: 60) } }
        }
        return .skipChildren // Its URL identifies the page.
    }
    guard complete, let found else { return nil }
    return (found, title?.isEmpty == false ? title : nil)
}

/// Appends at the end of the chosen composer while its app stays in the background.
/// Never activates, raises, types or sends. It pastes only when the app ignores the AX write (see
/// `fallBack`). Success means the exact text was read back.
func appendToComposer(_ selected: Composer, text: String, operationValid: @escaping () -> Bool,
                      revalidateSource: @escaping (@escaping (Bool) -> Void) -> Void,
                      completion: @escaping (String, AddOutcome) -> Void) {
    guard !text.isEmpty, text.utf8.count <= maximumTextBytes, operationValid() else {
        completion("The context changed or exceeds the native text limit. Use a context file.", .failed); return
    }
    guard AXIsProcessTrusted(), validWindow(selected.choice) else {
        completion("The target window closed or changed, or Accessibility is off. Nothing was added.", .failed); return
    }
    // Focus moving in the target app during an Add (to another window or field) means someone is using
    // it: nothing is written then. Focus moving onto this very box is not that: web editors take focus
    // when their selection is set. The box is checked again as a message box (writable, not a terminal or
    // code pane), since a kept box can change. Cheap checks only: no walk of the window per check.
    let focus = selected.initialFocus ?? ComposerFocus(selected.choice.app)
    let unchanged = {
        let now = ComposerFocus(selected.choice.app)
        let ontoBox = same(now.window, selected.choice.window) && same(now.editor, selected.editor)
        return (now == focus || ontoBox) && same(axElement(selected.editor, kAXWindowAttribute), selected.choice.window)
            && messageBoxProblem(selected.editor) == nil
    }
    revalidateSource { valid in
        DispatchQueue.main.async {
            guard valid, operationValid() else { completion("The source changed. Nothing was added.", .failed); return }
            guard unchanged(), let old = axString(selected.editor, kAXValueAttribute) else {
                completion("The message box changed while adding. Nothing was added; Add again.", .failed); return
            }
            let current = selected.editor
            // A blank draft (rich editors report an empty paragraph as "\n") has nothing to keep.
            let blank = old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let suffix = blank ? text : "\n\n" + text
            guard old.utf8.count + suffix.utf8.count <= maximumTextBytes else {
                completion("The combined draft exceeds the native text limit. Use a context file.", .failed); return
            }
            let combined = blank ? text : old + suffix
            // Never replace AXValue: doing so discards existing rich spans and attachment objects.
            // AX text ranges use UTF-16 offsets, not Swift Character or UTF-8 counts.
            // A blank draft is replaced as a selection; otherwise the caret goes to the end.
            var end = CFRange(location: blank ? 0 : old.utf16.count, length: blank ? old.utf16.count : 0)
            guard operationValid() else { completion("The handoff expired or changed. Nothing was added.", .failed); return }
            let setRange = AXValueCreate(.cfRange, &end).map {
                AXUIElementSetAttributeValue(current, kAXSelectedTextRangeAttribute as CFString, $0)
            }
            let stillFocused = unchanged()
            let after = axString(current, kAXValueAttribute)
            let range = selectedRange(current)
            // Rich editors (ProseMirror in Claude, for one) end the draft with a paragraph marker the caret
            // cannot pass. Inserting just before that final newline is the same end-of-draft position.
            let units = old.utf16
            let beforeFinalBreak = units.last == 10 && range.map { $0.location == units.count - 1 && $0.length == 0 } == true
            guard setRange == .success, stillFocused, sameTextUnits(after, old), let range,
                  (range.location == end.location && range.length == end.length) || beforeFinalBreak,
                  operationValid() else {
                completion("The insertion point or draft changed. Nothing was added; Add again.", .failed); return
            }
            let expected = beforeFinalBreak ? (blank ? text : String(decoding: units.dropLast(), as: UTF16.self) + suffix) + "\n" : combined
            // An app known to ignore AX writes is pasted into, but only once the caret is at the end, as above.
            if ignoresInsertion(selected.choice.app) {
                return fallBack(selected, field: current, old: old, blank: blank, text: text, suffix: suffix,
                                operationValid: operationValid, revalidateSource: revalidateSource, completion: completion)
            }
            let result = AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, suffix as CFString)
            guard result == .success else {
                completion("The app refused the text. Nothing was added.", .failed); return
            }
            // Web-based editors (Chromium, Electron) apply the write asynchronously; wait for the draft to
            // change before reading it back, for up to two seconds.
            confirmWrite(current, old: old, expected: expected, attempts: 20, rich: beforeFinalBreak) { message, success in
                guard success == .failed, message == ignoredMessage else { return completion(message, success) }
                // Some web editors (Claude's ProseMirror prompt) take no AX text writes at all. Remember the
                // app only once a paste has reached it: a field that took nothing at all (read-only for a
                // moment, say) says nothing about the app.
                revalidateSource { currentSource in
                    guard currentSource, operationValid(), unchanged(), sameTextUnits(axString(current, kAXValueAttribute), old) else {
                        return completion("The source or draft changed. Nothing was added.", .failed)
                    }
                    fallBack(selected, field: current, old: old, blank: blank, text: text, suffix: suffix,
                             operationValid: operationValid, revalidateSource: revalidateSource) { message, outcome in
                        if outcome != .failed { rememberIgnoresInsertion(selected.choice.app) }
                        completion(message, outcome)
                    }
                }
            }
        }
    }
}

private let ignoredMessage = "The app did not take the text. Nothing was added."

/// Apps seen to accept AX text insertion calls without applying them; later Adds skip that wait.
let ignoringKey = "AppsIgnoringTextInsertion"
private func ignoresInsertion(_ app: NSRunningApplication) -> Bool {
    app.bundleIdentifier.map { (UserDefaults.standard.stringArray(forKey: ignoringKey) ?? []).contains($0) } ?? false
}
private func rememberIgnoresInsertion(_ app: NSRunningApplication) {
    guard let id = app.bundleIdentifier, !ignoresInsertion(app) else { return }
    UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: ignoringKey) ?? []) + [id], forKey: ignoringKey)
}

/// Line breaks as a rich editor keeps them: trailing spaces dropped, blank lines collapsed, ends trimmed.
/// Leading indentation counts, so code that lost its indentation does not read back as added.
func normalizedReadback(_ text: String) -> String {
    text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        .replacingOccurrences(of: #"\n{2,}"#, with: "\n", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// After an ignored AX write: set the whole value of an empty box, then paste with ⌘V sent to that app
/// alone. The app is never activated and nothing is sent. Unconfirmed, the text stays on the clipboard.
private func fallBack(_ selected: Composer, field: AXUIElement, old: String, blank: Bool, text: String, suffix: String,
                      operationValid: @escaping () -> Bool, revalidateSource: @escaping (@escaping (Bool) -> Void) -> Void,
                      completion: @escaping (String, AddOutcome) -> Void) {
    let landed: (String?) -> Bool = { written in
        guard let written, !sameTextUnits(written, old) else { return false }
        return normalizedReadback(written) == normalizedReadback(blank ? text : old + suffix)
    }
    func paste() {
        // ⌘V lands where the app has the keyboard, so only when that is this box as far as AX can tell (an
        // Electron app in the background reports no focus; then the window's one message box is assumed,
        // as before). If the window's focus is on something that takes no typing (its conversation, a
        // button), the box is asked to take focus, without activating the app; it is never moved off
        // another window or another text field.
        if keyboardComposer(selected.choice) == nil, focusIsNotTyping(selected.choice) {
            AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        guard keyboardComposer(selected.choice).map({ CFEqual($0, field) }) == true else {
            let app = safeLabel(selected.choice.app.localizedName ?? "The app", limit: 24)
            return completion("\(app) takes text only by pasting, and its message box does not have the keyboard. Click into it once, then Add again. Nothing was added.", .failed)
        }
        // Taking focus can move a web editor's caret, so it goes to the end again here. The last check
        // before a keystroke: the source, the target conversation, the draft and the caret at its end (or
        // just before a rich editor's final paragraph mark) are unchanged.
        let units = Array(old.utf16)
        if !blank {
            var end = CFRange(location: units.count, length: 0)
            if let range = AXValueCreate(.cfRange, &end) {
                AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, range)
            }
        }
        let caretAtEnd = blank || selectedRange(field).map {
            $0.length == 0 && ($0.location == units.count || (units.last == 10 && $0.location == units.count - 1))
        } == true
        guard operationValid(), sameTextUnits(axString(field, kAXValueAttribute), old), caretAtEnd else {
            return completion("The target or its draft changed. Nothing was added; Add again.", .failed)
        }
        let board = NSPasteboard.general
        let saved = board.pasteboardItems?.map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } } ?? []
        board.clearContents()
        board.setString(blank ? text : suffix, forType: .string)
        let ours = board.changeCount
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down) // V
            event?.flags = .maskCommand
            event?.postToPid(selected.choice.app.processIdentifier)
        }
        waitForChange(field, old: old, attempts: 20) { written in
            guard let written, !sameTextUnits(written, old) else {
                return completion("This app takes text only by pasting. The conversation is on the clipboard: click its message box and press ⌘V.", .failed)
            }
            // Restore what was there, unless something else was copied in the meantime.
            if board.changeCount == ours {
                board.clearContents()
                board.writeObjects(saved.map { pairs in
                    let item = NSPasteboardItem()
                    for (type, data) in pairs { item.setData(data, forType: type) }
                    return item
                })
            }
            // Editors that turn pasted Markdown into formatting (Claude's does) cannot read back exactly,
            // so the draft changed but whether all of it landed is not known.
            if landed(written) { return completion("Added by pasting into the app. Review the draft there; nothing was sent.", .inserted) }
            completion("The app reformatted the paste. Check the draft; nothing was sent.", .unconfirmed)
        }
    }
    guard blank, axSettable(field, kAXValueAttribute) else { return paste() }
    guard operationValid() else { return completion("The handoff expired or changed. Nothing was added.", .failed) }
    // An empty box has no rich content to lose, so replacing its whole value is safe here.
    AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFString)
    waitForChange(field, old: old, attempts: 10) { written in
        if landed(written) { return completion("Added. Review the draft there; nothing was sent.", .inserted) }
        if let written, !sameTextUnits(written, old) {
            return completion("Text was added but reads back differently. Check the draft before retrying.", .unconfirmed)
        }
        revalidateSource { currentSource in
            guard currentSource, operationValid() else {
                return completion("The source changed. Nothing was added.", .failed)
            }
            paste()
        }
    }
}

private func waitForChange(_ field: AXUIElement, old: String, attempts: Int, then: @escaping (String?) -> Void) {
    let written = axString(field, kAXValueAttribute)
    if sameTextUnits(written, old) && attempts > 0 {
        return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForChange(field, old: old, attempts: attempts - 1, then: then) }
    }
    then(written)
}

private func confirmWrite(_ field: AXUIElement, old: String, expected: String, attempts: Int, rich: Bool,
                          completion: @escaping (String, AddOutcome) -> Void) {
    let written = axString(field, kAXValueAttribute)
    if sameTextUnits(written, old) && attempts > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            confirmWrite(field, old: old, expected: expected, attempts: attempts - 1, rich: rich, completion: completion)
        }
        return
    }
    if sameTextUnits(written, expected) { return completion("Added. Review the draft there; nothing was sent.", .inserted) }
    if sameTextUnits(written, old) { return completion(ignoredMessage, .failed) }
    completion("Text was added but reads back differently. Check the draft before retrying.", .unconfirmed)
}
