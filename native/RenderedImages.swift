import AppKit

struct RenderedImageRegion: Equatable {
    let turn: Int
    let message: String
    let visual: Int
    let rect: CGRect

    static func read(_ value: Any, turns: Int) -> [Self]? {
        guard let rows = value as? [[String: Any]], rows.count <= 24 else { return nil }
        var regions: [Self] = []
        for row in rows {
            guard let turn = row["turn"] as? Int, (1...max(1, turns)).contains(turn), turns > 0,
                  let message = row["message"] as? String,
                  message.range(of: #"^[A-Za-z0-9_-]{1,200}$"#, options: .regularExpression) != nil,
                  let visual = row["visual"] as? Int, (1...20_000).contains(visual),
                  let x = row["x"] as? Double, let y = row["y"] as? Double,
                  let width = row["width"] as? Double, let height = row["height"] as? Double,
                  x >= 0, y >= 0, width > 0, height > 0,
                  x + width <= 1.0002, y + height <= 1.0002 else { return nil }
            regions.append(Self(turn: turn, message: message, visual: visual,
                                rect: CGRect(x: x, y: y, width: width, height: height)))
        }
        return regions
    }
}

struct RenderedImageExport {
    let markdown: String
    let images: [(name: String, png: Data)]

    init?(document: HandoffDocument, screenshot: CGImage?, regions: [RenderedImageRegion]) {
        if regions.isEmpty {
            self.markdown = document.indexed()
            self.images = []
            return
        }
        guard let screenshot else { return nil }
        let pixelBounds = CGRect(x: 0, y: 0, width: screenshot.width, height: screenshot.height)
        var text = "## Visible image captures\n\n"
        text += "PNG crops show what was visible when captured, including any clipping by the page.\n"
        var countByTurn: [Int: Int] = [:]
        var images: [(name: String, png: Data)] = []
        for region in regions {
            let rect = region.rect.applying(CGAffineTransform(scaleX: pixelBounds.width, y: pixelBounds.height))
                .integral.intersection(pixelBounds)
            guard let image = screenshot.cropping(to: rect),
                  let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
            let index = countByTurn[region.turn, default: 0] + 1
            countByTurn[region.turn] = index
            let name = "turn-\(region.turn)-image-\(index).png"
            if index == 1 { text += "\n### Turn \(region.turn)\n\n" }
            text += "- [Image \(index)](\(name)) <!-- message \(region.message) · visual \(region.visual) -->\n"
            images.append((name, data))
        }
        self.markdown = document.indexed(preface: text + "\n---\n\n")
        self.images = images
    }

    func save(in parent: URL, title: String) throws -> URL {
        let manager = FileManager.default
        let staging = parent.appendingPathComponent(".add-to-claude-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        try Data(markdown.utf8).write(to: staging.appendingPathComponent("conversation.md"), options: .atomic)
        for image in images {
            try image.png.write(to: staging.appendingPathComponent(image.name), options: .atomic)
        }
        let name = safeFileName(title, fallback: "ChatGPT") + " · visible chat"
        let folder = freePath(in: parent, for: name)
        try manager.moveItem(at: staging, to: folder)
        return folder
    }
}
