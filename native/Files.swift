import AppKit
import CryptoKit
import WebKit

/// Dialogs open above the floating chat panel instead of behind it.
let aboveChatPanel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

/// Where downloaded conversation files go: a folder the user can change, one subfolder per conversation.
enum FilesFolder {
    private static let key = "FilesFolder"
    static var root: URL {
        get {
            UserDefaults.standard.string(forKey: key).map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("Add to Claude")
        }
        set { UserDefaults.standard.set(newValue.path, forKey: key) }
    }

    static func choose() {
        let panel = NSOpenPanel()
        panel.level = aboveChatPanel
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = root
        panel.prompt = "Use Folder"
        panel.message = "Files from a conversation are saved in a subfolder here when you add it."
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { root = url }
    }

    /// Without the characters a shell acts on inside double quotes, so a terminal's one-line `@"…"`
    /// mention of a file here stays inert even if Return is pressed at a shell prompt.
    static func folder(for title: String) -> URL {
        let name = safeFileName(String(title.prefix(80)), fallback: "conversation")
            .replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "`", with: "'")
            .replacingOccurrences(of: "$", with: "_").replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: "!", with: "")
        return root.appendingPathComponent(safeFileName(name, fallback: "conversation"), isDirectory: true)
    }
}

/// A file name that stays inside its folder: no separators, never `.`, `..` or hidden.
func safeFileName(_ raw: String, fallback: String = "file") -> String {
    let name = safeLabel(raw, limit: 120).replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
    if name.isEmpty || name == "." || name == ".." { return fallback }
    return name.hasPrefix(".") ? "_" + name.dropFirst() : name
}

/// The first free name in `folder`: `name`, then `name 2`, `name 3`…
func freePath(in folder: URL, for name: String, reserved: Set<URL> = []) -> URL {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var candidate = folder.appendingPathComponent(name), index = 2
    while reserved.contains(candidate) || FileManager.default.fileExists(atPath: candidate.path) {
        candidate = folder.appendingPathComponent("\(base) \(index)" + (ext.isEmpty ? "" : ".\(ext)"))
        index += 1
    }
    return candidate
}

/// A file just saved as "name 2.ext" because "name.ext" was there: when both hold the same bytes
/// (the same file downloaded again), keep the earlier one and remove the new copy.
func reuseIdentical(_ path: URL, sha256 hash: String, name: String) -> URL {
    let earlier = path.deletingLastPathComponent().appendingPathComponent(name)
    guard earlier.standardizedFileURL != path.standardizedFileURL,
          let values = try? earlier.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
          values.isRegularFile == true, values.isSymbolicLink != true,
          sha256(of: earlier) == hash else { return path }
    try? FileManager.default.removeItem(at: path)
    return earlier
}

func sha256(of path: URL) -> String? {
    guard let data = try? Data(contentsOf: path, options: .mappedIfSafe) else { return nil }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// A completed page download or an explicitly chosen local file. Its identity is independent of chat messages.
struct DownloadedArtifact: Equatable {
    let id: UUID
    let name: String
    let path: URL
    let sha256: String
    let source: String?
    var isLocal = false

    var matchesDisk: Bool { artifactDigest(of: path) == sha256 }
}

/// Match the conversation model's file limit before reading a local copy on the UI thread.
func artifactDigest(of fileURL: URL) -> String? {
    var path = fileURL
    path.removeAllCachedResourceValues()
    let limit = 25 * 1024 * 1024
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey]
    guard path.isFileURL, let values = try? path.resourceValues(forKeys: keys),
          values.isRegularFile == true, values.isSymbolicLink != true,
          values.ubiquitousItemDownloadingStatus != .notDownloaded,
          let size = values.fileSize, (0...limit).contains(size),
          let file = try? FileHandle(forReadingFrom: path) else { return nil }
    defer { try? file.close() }
    var digest = SHA256()
    var remaining = size
    do {
        while remaining > 0, let bytes = try file.read(upToCount: min(remaining, 1024 * 1024)), !bytes.isEmpty {
            remaining -= bytes.count
            digest.update(data: bytes)
        }
        guard remaining == 0, try file.read(upToCount: 1)?.isEmpty != false else { return nil }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    } catch { return nil }
}

/// Include selected files in the text without changing conversation evidence or attachment line offsets.
func includingArtifacts(_ artifacts: [DownloadedArtifact], in markdown: String) -> String {
    guard !artifacts.isEmpty else { return markdown }
    let lines = artifacts.map { file in
        let name = file.name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let source = file.source.map { " · Source: <\($0)>" } ?? ""
        guard let path = markdownFilePath(file.path.path), file.matchesDisk else {
            return "- \(name) — local file missing or changed\(source)"
        }
        return "- \(name) — \(path) · sha256 \(file.sha256)\(source)"
    }
    return markdown + "\n\n## Selected files\n\n" + lines.joined(separator: "\n") + "\n"
}

func markdownFilePath(_ path: String) -> String? {
    guard path.rangeOfCharacter(from: .newlines) == nil else { return nil }
    let ticks = path.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
    let fence = String(repeating: "`", count: ticks + 1)
    return ticks == 0 ? "\(fence)\(path)\(fence)" : "\(fence) \(path) \(fence)"
}

extension SavedFiles {
    static let shared = SavedFiles(file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                                       .appendingPathComponent("add-to-claude", isDirectory: true).appendingPathComponent("saved-files.json"),
                                   remember: { UserDefaults.standard.bool(forKey: HistoryKeys.remember) },
                                   retentionDays: { UserDefaults.standard.integer(forKey: HistoryKeys.days) },
                                   hash: sha256(of:))
}

/// A short-lived link the page itself asked for, seen by the observer.
struct FileLink {
    let url: URL
    let name: String
    let seen: Date
    /// The conversation page the link was fetched on: a link is only ever used for that conversation.
    var page: String = ""
}

/// A fresh link fetched on this page for this message and file, or for the same service file ID.
func chooseLink(_ links: [String: FileLink], for file: Attachment, on page: String,
                now: Date = Date()) -> FileLink? {
    func fresh(_ key: String) -> FileLink? {
        guard let link = links[key], link.page == page, now.timeIntervalSince(link.seen) < 240 else { return nil }
        return link
    }
    if let link = fresh(file.id + "|" + file.messageId) { return link }
    var serviceID = file.id
    if let prefix = ["file-service://", "sediment://"].first(where: { serviceID.hasPrefix($0) }) {
        serviceID.removeFirst(prefix.count)
    }
    guard serviceID.range(of: #"^file[-_][A-Za-z0-9_-]{1,200}$"#, options: .regularExpression) != nil else { return nil }
    return fresh(serviceID + "|" + file.messageId) ?? fresh(serviceID + "|")
}

/// Downloads files one at a time through the chat's own WebKit session (no credentials are read or
/// copied) and reports each local path and SHA-256, or why it failed. Batches queue behind each other,
/// and a download that stalls for two minutes is cancelled.
final class FileFetcher: NSObject, WKDownloadDelegate {
    struct Item {
        let key: String
        let link: FileLink
    }
    struct Outcome {
        let path: URL?
        let sha256: String?
        let problem: String?
    }
    private struct Batch {
        let items: [Item]
        let folder: URL
        let done: ([String: Outcome]) -> Void
    }

    private let web: WKWebView
    private let reservedPaths: () -> Set<URL>
    private var batches: [Batch] = []
    private var index = 0
    private var outcomes: [String: Outcome] = [:]
    private var current: URL?
    private var active: WKDownload?
    private var attempt = 0

    init(web: WKWebView, reservedPaths: @escaping () -> Set<URL> = { [] }) {
        self.web = web
        self.reservedPaths = reservedPaths
    }

    var destination: URL? { current }
    var isBusy: Bool { !batches.isEmpty || active != nil }

    func fetch(_ items: [Item], into folder: URL, completion: @escaping ([String: Outcome]) -> Void) {
        batches.append(Batch(items: items, folder: folder, done: completion))
        if batches.count == 1 { start() }
    }

    private func start() {
        guard let batch = batches.first else { return }
        index = 0
        outcomes = [:]
        do { try FileManager.default.createDirectory(at: batch.folder, withIntermediateDirectories: true) }
        catch {
            for item in batch.items { outcomes[item.key] = Outcome(path: nil, sha256: nil, problem: "the files folder is not writable") }
            return endBatch()
        }
        next()
    }

    private func next() {
        guard let batch = batches.first else { return }
        guard index < batch.items.count else { return endBatch() }
        let item = batch.items[index]
        current = freePath(in: batch.folder, for: safeFileName(item.link.name), reserved: reservedPaths())
        attempt += 1
        let this = attempt
        web.startDownload(using: URLRequest(url: item.link.url)) { [weak self] download in
            guard let self, self.attempt == this, self.current != nil else {
                download.cancel { _ in }
                return
            }
            self.active = download
            download.delegate = self
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.attempt == this, self.current != nil else { return }
            self.active?.cancel { _ in }
            self.finish(Outcome(path: nil, sha256: nil, problem: "the download stalled"))
        }
    }

    private func endBatch() {
        let batch = batches.removeFirst()
        let hasQueuedBatch = !batches.isEmpty
        batch.done(outcomes)
        if hasQueuedBatch { start() }
    }

    private func finish(_ outcome: Outcome) {
        guard let batch = batches.first, index < batch.items.count else { return }
        active = nil
        current = nil
        outcomes[batch.items[index].key] = outcome
        index += 1
        next()
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        guard download === active else { return completionHandler(nil) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            completionHandler(nil)
            return finish(Outcome(path: nil, sha256: nil, problem: "the link expired; try again"))
        }
        completionHandler(current)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard download === active else { return }
        guard let path = current, let hash = sha256(of: path), let batch = batches.first, index < batch.items.count else {
            return finish(Outcome(path: nil, sha256: nil, problem: "the download could not be read"))
        }
        finish(Outcome(path: reuseIdentical(path, sha256: hash, name: safeFileName(batch.items[index].link.name)),
                       sha256: hash, problem: nil))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard download === active else { return }
        finish(Outcome(path: nil, sha256: nil, problem: "the download failed"))
    }
}
