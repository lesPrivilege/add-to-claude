import AppKit

func downloadedFilesContent(_ files: [DownloadedArtifact], included: Set<UUID>, allowsInclusion: Bool,
                            onChange: @escaping (UUID, Bool) -> Bool,
                            chooseLocalFile: (() -> Void)? = nil) -> NSViewController {
    let width: CGFloat = 380
    let title = label("Downloaded files", size: 12, weight: .semibold)
    let column = NSStackView(views: [title])
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 8
    column.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    column.widthAnchor.constraint(equalToConstant: width + 24).isActive = true

    if files.isEmpty {
        column.addArrangedSubview(downloadNote(
            "Download or export a file in ChatGPT or Space. Completed downloads appear here.", width: width))
    } else {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10
        for file in files {
            let name = label(file.name, size: 12, weight: .medium)
            name.lineBreakMode = .byTruncatingMiddle
            name.toolTip = file.name
            name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let top = NSStackView(views: [name, NSView(), FileDrag(file.path) { file.matchesDisk }])

            let sourceURL = file.source.flatMap { URL(string: $0) }
            let sourceName = file.isLocal ? "Local file" : sourceURL.flatMap { url in url.host.map { $0 + url.path } }
            let source = label(sourceName ?? "Source unavailable", size: 11, color: .secondaryLabelColor)
            source.lineBreakMode = .byTruncatingMiddle
            source.toolTip = file.source
            let row = NSStackView(views: [top, source])
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 3
            if allowsInclusion {
                row.addArrangedSubview(DownloadInclusion(name: file.name, included: included.contains(file.id)) {
                    onChange(file.id, $0)
                })
            }
            list.addArrangedSubview(row)
            top.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
            source.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor).isActive = true
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: width),
            scroll.heightAnchor.constraint(equalToConstant: min(286, list.fittingSize.height)),
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        column.addArrangedSubview(scroll)
    }

    if !allowsInclusion {
        column.addArrangedSubview(downloadNote("Open a conversation to include files in its hand-off.", width: width))
    } else if files.isEmpty {
        column.addArrangedSubview(downloadNote("Select a downloaded file to include it in this conversation’s hand-off.", width: width))
    }
    if let chooseLocalFile {
        column.addArrangedSubview(ClosureButton(title: "Choose Local File…", glyph: "folder", run: chooseLocalFile))
    }
    let controller = NSViewController()
    controller.view = column
    column.layoutSubtreeIfNeeded()
    controller.preferredContentSize = column.fittingSize
    return controller
}

private func downloadNote(_ text: String, width: CGFloat) -> NSTextField {
    let note = NSTextField(wrappingLabelWithString: text)
    note.font = .systemFont(ofSize: 11)
    note.textColor = .secondaryLabelColor
    note.preferredMaxLayoutWidth = width
    note.widthAnchor.constraint(equalToConstant: width).isActive = true
    return note
}

private final class DownloadInclusion: NSButton {
    private let change: (Bool) -> Bool

    init(name: String, included: Bool, change: @escaping (Bool) -> Bool) {
        self.change = change
        super.init(frame: .zero)
        setButtonType(.switch)
        title = "Include in hand-off"
        state = included ? .on : .off
        setAccessibilityLabel("Include \(name) in hand-off")
        target = self
        action = #selector(changeInclusion)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func changeInclusion() {
        let included = state == .on
        if !change(included) { state = included ? .off : .on }
    }
}
