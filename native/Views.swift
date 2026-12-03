import AppKit

/// Each icon is read once; UI chrome uses macOS native SF Symbols for uniform optical weight,
/// while the custom brand mark keeps its SVG.
private var glyphs: [String: NSImage] = [:]

private let sfSymbols: [String: String] = [
    "back": "chevron.left",
    "refresh": "arrow.clockwise",
    "external": "arrow.up.right.square",
    "camera": "camera",
    "capture-text": "text.viewfinder",
    "download": "arrow.down.circle",
    "pin": "pin",
    "pinned": "pin.fill",
    "settings": "gearshape",
    "preview": "eye",
    "copy": "doc.on.doc",
    "save": "square.and.arrow.down",
    "attach": "paperclip",
    "chat": "bubble.left.and.bubble.right",
    "done": "checkmark.circle.fill",
    "unverified": "exclamationmark.triangle.fill",
    "info": "info.circle",
    "error": "xmark.circle.fill",
    "waiting": "clock",
    "lock": "lock.fill",
    "close": "xmark",
    "folder": "folder",
    "scope-new": "sparkles",
    "scope-all": "square.stack.3d.up",
    "scope-choose": "checklist",
]

func glyph(_ name: String, size: CGFloat = 16) -> NSImage? {
    if let symbol = sfSymbols[name] {
        let config = NSImage.SymbolConfiguration(pointSize: max(10, size * 0.82), weight: .medium)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            image.isTemplate = true
            return image
        }
    }
    let image: NSImage
    if let cached = glyphs[name] { image = cached } else {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icons"),
              let loaded = NSImage(contentsOf: url) else { return nil }
        loaded.isTemplate = true
        glyphs[name] = loaded
        image = loaded
    }
    let copy = image.copy() as! NSImage
    copy.size = NSSize(width: size, height: size)
    return copy
}

/// Continuous-corner rounded container for the borderless menu-bar panel with crisp hairline rim.
final class PanelContainer: NSView {
    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.backgroundColor = (dark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1) : NSColor.white).cgColor
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.borderWidth = 0.5
        // The system separator as is (10% black, 12% white in dark): `withAlphaComponent` replaces its alpha.
        layer.borderColor = NSColor.separatorColor.cgColor
    }
}

/// The panel's opaque header or footer surface, with an optional hairline on one edge.
final class SurfaceBar: NSView {
    enum BorderEdge { case none, top, bottom }
    enum Role { case header, footer }

    private let role: Role

    init(role: Role, border: BorderEdge = .none, content: NSView) {
        self.role = role
        super.init(frame: .zero)
        wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if border != .none {
            let line = Hairline()
            line.translatesAutoresizingMaskIntoConstraints = false
            addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: leadingAnchor),
                line.trailingAnchor.constraint(equalTo: trailingAnchor),
                line.heightAnchor.constraint(equalToConstant: 0.5),
                border == .top ? line.topAnchor.constraint(equalTo: topAnchor) : line.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color: NSColor = switch (role, dark) {
        case (.header, false): NSColor(srgbRed: 0.985, green: 0.985, blue: 0.988, alpha: 1)
        case (.footer, false): NSColor(srgbRed: 0.978, green: 0.978, blue: 0.982, alpha: 1)
        case (.header, true):  NSColor(srgbRed: 0.135, green: 0.135, blue: 0.142, alpha: 1)
        case (.footer, true):  NSColor(srgbRed: 0.125, green: 0.125, blue: 0.132, alpha: 1)
        }
        layer?.backgroundColor = color.cgColor
    }
}

/// A separator line painted as its own layer's background. Filling `dirtyRect` in `draw(_:)` is wrong here:
/// views no longer clip to bounds (macOS 14), and AppKit hands this view the whole window as its dirty rect,
/// so the translucent separator color veiled the entire panel.
private final class Hairline: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
}

/// Subtle vertical separator between toolbar icon groups.
func toolbarDivider() -> NSView {
    let view = Hairline()
    view.translatesAutoresizingMaskIntoConstraints = false
    view.widthAnchor.constraint(equalToConstant: 1).isActive = true
    view.heightAnchor.constraint(equalToConstant: 14).isActive = true
    view.alphaValue = 0.55
    return view
}

func label(_ text: String = "", size: CGFloat = 12, weight: NSFont.Weight = .regular,
                   color: NSColor = .labelColor) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
}

func iconButton(_ name: String, _ title: String, _ action: Selector, _ target: AnyObject) -> NSButton {
    let button = NSButton(image: glyph(name, size: 15) ?? NSImage(), target: target, action: action)
    button.bezelStyle = .accessoryBarAction
    button.isBordered = true
    button.showsBorderOnlyWhileMouseInside = true
    button.toolTip = title
    button.setAccessibilityLabel(title)
    button.widthAnchor.constraint(equalToConstant: 28).isActive = true
    button.heightAnchor.constraint(equalToConstant: 26).isActive = true
    return button
}

/// A one-line note above the chat with a dismiss button; hidden until shown.
final class Notice: NSView {
    private let text = label(size: 11, color: .secondaryLabelColor)
    private var dismissed: () -> Void = {}

    init() {
        super.init(frame: .zero)
        let icon = NSImageView(image: glyph("info", size: 14) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        text.maximumNumberOfLines = 3
        text.lineBreakMode = .byWordWrapping
        text.cell?.truncatesLastVisibleLine = true
        let close = iconButton("close", "Dismiss", #selector(dismiss), self)
        let row = NSStackView(views: [icon, text, close])
        row.alignment = .top
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        wantsLayer = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.08).cgColor
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ message: String, onDismiss: @escaping () -> Void = {}) {
        text.stringValue = message
        text.toolTip = message
        dismissed = onDismiss
        isHidden = false
    }

    @objc func dismiss() {
        isHidden = true
        dismissed()
    }
}

/// Semantic capsule badge for verification state (Verified / Partial / Unverified).
final class Tag: NSView {
    enum Tone { case positive, caution, neutral }
    private let image = NSImageView()
    private let text = label(size: 10.5, weight: .medium, color: .secondaryLabelColor)
    var dashed = false { didSet { needsDisplay = true } }
    private var tone = Tone.neutral { didSet { applyTone(); needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        text.setContentHuggingPriority(.required, for: .horizontal)
        text.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [image, text])
        row.spacing = 3.5
        row.edgeInsets = NSEdgeInsets(top: 1.5, left: 6, bottom: 1.5, right: 7)
        row.translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        applyTone()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ word: String, glyph name: String, dashed: Bool, help: String? = nil) {
        text.stringValue = word
        image.image = glyph(name, size: 11)
        self.dashed = dashed
        self.tone = !dashed ? .positive : (word == "Partial" ? .caution : .neutral)
        toolTip = help
        setAccessibilityLabel(word)
    }

    private func applyTone() {
        let fg: NSColor = switch tone {
        case .positive: .systemGreen
        case .caution: .systemOrange
        case .neutral: .secondaryLabelColor
        }
        image.contentTintColor = fg
        text.textColor = fg
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        let fill: NSColor = switch tone {
        case .positive: NSColor.systemGreen.withAlphaComponent(0.11)
        case .caution: NSColor.systemOrange.withAlphaComponent(0.11)
        case .neutral: NSColor.quaternaryLabelColor.withAlphaComponent(0.14)
        }
        let stroke: NSColor = switch tone {
        case .positive: NSColor.systemGreen.withAlphaComponent(0.28)
        case .caution: NSColor.systemOrange.withAlphaComponent(0.30)
        case .neutral: NSColor.tertiaryLabelColor // About as strong as the green and orange strokes.
        }
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

/// A push button that runs a closure; keeps small popover controls free of selector plumbing.
final class ClosureButton: NSButton {
    private var run: () -> Void = {}
    convenience init(title: String, glyph name: String? = nil, run: @escaping () -> Void) {
        self.init(frame: .zero)
        self.title = title
        if let name {
            image = glyph(name, size: 14)
            imagePosition = .imageLeading
        }
        bezelStyle = .rounded
        self.run = run
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { run() }

    /// A borderless-until-hover glyph button with a tooltip, for actions whose meaning is stable.
    static func icon(_ name: String, _ help: String, run: @escaping () -> Void) -> ClosureButton {
        let button = ClosureButton(title: "", glyph: name, run: run)
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.imagePosition = .imageOnly
        button.toolTip = help
        button.setAccessibilityLabel(help)
        return button
    }
}

/// A saved file's mark in the files list: its icon and "Saved", dragged out as the file itself. A chat app's
/// message box cannot read a path in the text, so the user drags the file in, as from Finder.
final class FileDrag: NSStackView, NSDraggingSource {
    private let url: URL
    private let verify: () -> Bool
    init(_ url: URL, verify: @escaping () -> Bool = { true }) {
        self.url = url
        self.verify = verify
        super.init(frame: .zero)
        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        setViews([icon, label("Saved", size: 11, color: .secondaryLabelColor)], in: .leading)
        spacing = 4
        toolTip = "Drag into a message box · \(url.path)"
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Saved: \(url.lastPathComponent)")
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The whole mark takes the press, not its icon or text, and the first one counts: the panel's app is
    /// rarely active.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        // A copy deleted since it was saved has nothing to drag.
        guard FileDrag.dragging == nil, FileManager.default.fileExists(atPath: url.path), verify() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
        FileDrag.dragging = self // The popover may close mid-drag; the source lives until the drop.
        beginDraggingSession(with: [item], event: event, source: self)
    }
    private static var dragging: FileDrag?
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        FileDrag.dragging = nil
    }
}

/// What the panel's header shows about an update.
enum UpdateOffer: Equatable {
    case none
    case available(String)   // Found; clicking shows Sparkle's alert.
    case downloading(String) // Downloading in the background.
    case ready(String)       // Downloaded; installs on quit, or now by relaunching.
}

/// The header's update button: absent until there is an update. It fades in and changes with a crossfade,
/// without either when Reduce Motion is on.
final class UpdateButton: NSStackView {
    var onClick: () -> Void = {}
    private let spinner = NSProgressIndicator()
    private let button = NSButton(title: "", target: nil, action: nil)
    private(set) var offer = UpdateOffer.none

    init() {
        super.init(frame: .zero)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11, weight: .medium)
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(clicked)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        setViews([spinner, button], in: .leading)
        spacing = 4
        wantsLayer = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func clicked() { onClick() }

    func show(_ next: UpdateOffer) {
        guard next != offer else { return }
        let appearing = offer == .none
        offer = next
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        switch next {
        case .none:
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            guard !still else { isHidden = true; return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.2
                animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.offer == .none else { return }
                self.isHidden = true
                self.alphaValue = 1
            })
            return
        case let .available(version):
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            set("Update", image: "download", enabled: true, accent: false,
                tip: "Version \(version) is available. Click to see what is new and install it.")
        case let .downloading(version):
            spinner.isHidden = false
            spinner.startAnimation(nil)
            set("Downloading…", image: nil, enabled: false, accent: false,
                tip: "Version \(version) is downloading. It installs when Add to Claude quits.")
        case let .ready(version):
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            set("Relaunch to Update", image: "refresh", enabled: true, accent: true,
                tip: "Version \(version) is downloaded. It installs when Add to Claude quits; click to relaunch into it now.")
        }
        if still { isHidden = false; alphaValue = 1; return }
        if appearing {
            alphaValue = 0
            isHidden = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                animator().alphaValue = 1
            }
        } else {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            button.wantsLayer = true
            button.layer?.add(fade, forKey: "change")
        }
    }

    private func set(_ title: String, image: String?, enabled: Bool, accent: Bool, tip: String) {
        button.title = title
        button.image = image.flatMap { glyph($0, size: 12) }
        button.isEnabled = enabled
        button.isBordered = enabled // Downloading is a note beside the spinner, not something to press.
        button.bezelColor = accent ? .controlAccentColor : nil
        button.toolTip = tip
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(tip)
    }
}
