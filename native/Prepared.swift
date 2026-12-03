import Foundation

/// The conversation on screen, compiled in the page's isolated content world. Memory only.
struct Prepared {
    let revision: UUID
    let page: String
    let markdown: String
    let title: String
    let turns: Int
    let files: Int
    let verification: String
    let issues: [String]
    let attachments: [Attachment]
    /// Whether only missing local files keep it partial.
    let verifiedWithFiles: Bool
    /// Each turn: id, role, position, preview, hash and file keys, for choosing turns and the log.
    var turnList: [TurnInfo] = []
    /// How many of each content check this text carries, by code, for diagnostics.
    var checks: [String: Int] = [:]
    var turnBounds: [Int] = []
    var manuallyCaptured = false
    var provisionalToken: UUID? = nil

    var document: HandoffDocument { HandoffDocument(markdown: markdown, turnBounds: turnBounds) }

    /// Whether `other` reads the same as this, whatever its revision: a refetch of an unchanged
    /// conversation keeps the revision an Add in progress was started with.
    func sameContent(as other: Prepared) -> Bool {
        page == other.page && markdown == other.markdown && title == other.title && files == other.files
            && verification == other.verification && issues == other.issues && attachments == other.attachments
            && verifiedWithFiles == other.verifiedWithFiles && turnList == other.turnList && checks == other.checks
            && turnBounds == other.turnBounds
            && manuallyCaptured == other.manuallyCaptured && provisionalToken == other.provisionalToken
    }

    /// The ChatGPT conversation id; nil for a chat that has none yet.
    var sourceId: String? { sourceConversationId(page) }

    /// The same preparation carrying another text: some of its turns, projected by the compiler.
    func projected(_ text: ProjectedText) -> Prepared {
        Prepared(revision: revision, page: page, markdown: text.markdown, title: title, turns: turns, files: text.attachments.count,
                 verification: text.verification, issues: issues, attachments: text.attachments,
                 verifiedWithFiles: text.verifiedWithFiles, turnList: turnList, checks: text.checks, turnBounds: text.turnBounds,
                 manuallyCaptured: manuallyCaptured, provisionalToken: provisionalToken)
    }
}

/// Some turns of a prepared conversation as the compiler projected them; line numbers are this text's.
struct ProjectedText {
    let markdown: String
    let attachments: [Attachment]
    let verification: String
    let verifiedWithFiles: Bool
    let checks: [String: Int]
    let turnBounds: [Int]
}

/// The longest hand-off text the app takes, as the compiler's own limit.
let maximumMarkdownBytes = 16 * 1024 * 1024

/// Reads the compiler's "ready" message for `page`: the whole conversation. Nil when anything is malformed.
/// The shape is pinned by tests/fixtures/bridge-messages.json, which the JS and WebKit suites both read.
func parseReady(_ body: [String: Any], page: String) -> Prepared? {
    guard let turnList = parseTurnList(body["turnList"]), turnList.count == body["turns"] as? Int,
          let projection = parseProjection(body, turns: turnList.count) else { return nil }
    let manual = body["capture"] as? String == "visible"
    guard !manual || projection.verification == "unverified" else { return nil }
    let provisional = (body["provisional"] as? String).flatMap(UUID.init(uuidString:))
    if isChatRoot(URL(string: page)) {
        guard manual, provisional != nil else { return nil }
    } else if body["provisional"] != nil { return nil }
    return Prepared(revision: UUID(), page: page, markdown: projection.markdown,
                    title: safeLabel(body["title"] as? String ?? "ChatGPT conversation", limit: 120),
                    turns: turnList.count, files: projection.attachments.count, verification: projection.verification,
                    issues: (body["issues"] as? [String] ?? []).map { safeLabel($0, limit: 200) },
                    attachments: projection.attachments, verifiedWithFiles: projection.verifiedWithFiles,
                    turnList: turnList, checks: projection.checks, turnBounds: projection.turnBounds,
                    manuallyCaptured: manual, provisionalToken: provisional)
}

/// Reads the compiler's projection of `turns` chosen turns. Nil when anything is malformed.
func parseProjection(_ body: [String: Any], turns: Int) -> ProjectedText? {
    guard var markdown = body["markdown"] as? String, body["selectedTurns"] as? Int == turns else { return nil }
    // The bar reads the byte count on each render.
    markdown.makeContiguousUTF8()
    guard markdown.utf8.count <= maximumMarkdownBytes,
          let bounds = body["turnBounds"] as? [Int], bounds.count == (turns > 0 ? turns + 1 : 0),
          zip(bounds, bounds.dropFirst()).allSatisfy({ $0.0 < $0.1 }),
          (bounds.first ?? 0) >= 0, (bounds.last ?? 0) <= markdown.utf8.count,
          let attachments = parseAttachments(body["attachments"], markdown: markdown),
          attachments.allSatisfy({ $0.check < (bounds.first ?? .max) }),
          let verification = body["verification"] as? String else { return nil }
    return ProjectedText(markdown: markdown, attachments: attachments, verification: verification,
                         verifiedWithFiles: body["verifiedWithFiles"] as? Bool ?? false,
                         checks: parseChecks(body["checks"]), turnBounds: bounds)
}

/// How many lines the text splits into at "\n", counted without building them.
func lineCount(_ text: String) -> Int {
    text.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
}

/// Reads a compiler result's file list; nil when any entry is malformed or points outside the text.
func parseAttachments(_ value: Any?, markdown: String) -> [Attachment]? {
    guard let files = value as? [[String: Any]], files.count <= 1000 else { return nil }
    guard !files.isEmpty else { return [] }
    let lineCount = lineCount(markdown)
    var result: [Attachment] = []
    var keys = Set<String>(), fileLines = Set<Int>()
    for file in files {
        guard let key = file["key"] as? String, let id = file["id"] as? String, let line = file["line"] as? Int,
              (0..<lineCount).contains(line), !key.isEmpty, !id.isEmpty, key.utf8.count <= 1024, id.utf8.count <= 1024,
              keys.insert(key).inserted, fileLines.insert(line).inserted else { return nil }
        let check = file["check"] as? Int ?? -1
        guard check == -1 || (0..<lineCount).contains(check) else { return nil }
        result.append(Attachment(key: key, id: id, name: safeLabel(file["name"] as? String ?? "", limit: 200),
                                 label: file["label"] as? String ?? "", turn: file["turn"] as? Int ?? 0,
                                 messageId: file["messageId"] as? String ?? "", line: line, check: check))
    }
    return result
}

/// Reads the compiler's count of content checks by code; codes are the compiler's fixed names, never text.
func parseChecks(_ value: Any?) -> [String: Int] {
    guard let counts = value as? [String: Any], counts.count <= 64 else { return [:] }
    var result: [String: Int] = [:]
    for (code, count) in counts {
        guard code.range(of: "^[a-z][a-z-]{0,63}$", options: .regularExpression) != nil,
              let count = count as? Int, count > 0 else { return [:] }
        result[code] = count
    }
    return result
}

/// Reads the compiler's per-turn list; nil when malformed. Positions must run 1, 2, 3… in order.
func parseTurnList(_ value: Any?) -> [TurnInfo]? {
    guard let rows = value as? [[String: Any]], rows.count <= 5000 else { return nil }
    var result: [TurnInfo] = []
    for (index, row) in rows.enumerated() {
        guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 512,
              let role = row["role"] as? String, role == "user" || role == "assistant",
              row["position"] as? Int == index + 1, let hash = row["sha256"] as? String, isSHA256(hash) else { return nil }
        let files = (row["files"] as? [String] ?? []).prefix(1000).map { String($0.prefix(1024)) }
        result.append(TurnInfo(id: id, role: role, position: index + 1, preview: safeLabel(row["preview"] as? String ?? "", limit: 80),
                               sha256: hash, files: files))
    }
    return Set(result.map(\.id)).count == result.count ? result : nil
}

/// A file the conversation refers to. `key` is unique in the conversation; `id` and `messageId` are how
/// the page fetches it (a file id or sandbox path, and its message); `line` and `check` are the line
/// numbers of its file line and of its "download this file" check (-1 for none) in the Markdown.
struct Attachment: Equatable {
    let key: String
    let id: String
    let name: String
    let label: String
    let turn: Int
    let messageId: String
    let line: Int
    let check: Int
}

enum SourceState {
    case waiting
    /// A reply is streaming on `page` and nothing read there is kept; Add waits for it to finish.
    case replying(page: String)
    /// `replying`: a reply is streaming in this same conversation. The preparation stays usable until
    /// the next one replaces it.
    case ready(Prepared, replying: Bool = false)
    case unavailable(String, retryPage: String? = nil)

    var prepared: Prepared? {
        if case .ready(let prepared, _) = self { return prepared }
        return nil
    }

    var retryPage: String? {
        if case .unavailable(_, let page) = self { return page }
        return nil
    }

    /// The case alone, for the log.
    var name: String {
        switch self {
        case .waiting: return "waiting"
        case .replying: return "replying"
        case .ready(_, let replying): return replying ? "ready-replying" : "ready"
        case .unavailable: return "unavailable"
        }
    }

    /// The page said its data changed (`changed`) or a reply started (`replying`) on `page`. The last
    /// ready preparation of that same page stays until the next one arrives; anything else waits.
    func updating(_ kind: String, on page: String) -> SourceState {
        if let kept = prepared, kept.page == page { return .ready(kept, replying: kind == "replying") }
        return kind == "replying" ? .replying(page: page) : .waiting
    }

    /// A new preparation arrived. One that reads exactly as the one shown keeps the shown one, revision
    /// and all, so an Add already under way is not failed by a refetch that changed nothing.
    func received(_ next: Prepared) -> SourceState {
        if let kept = prepared, kept.sameContent(as: next) { return .ready(kept) }
        return .ready(next)
    }

    /// The page could not read the conversation. When it only failed to load again the conversation whose
    /// preparation is shown (`refetch`: after waking, before the network is back), that preparation stays,
    /// as what was read; a failed reply or replay leaves nothing shown that may not hold.
    func failed(_ reason: String, on page: String, refetch: Bool) -> SourceState {
        if refetch, let kept = prepared, kept.page == page { return .ready(kept) }
        return .unavailable(reason, retryPage: page)
    }

    /// The panel's address is now `page` (nil: not a chat page).
    func moved(to page: String?) -> SourceState {
        guard let page else { return .waiting }
        switch self {
        // The observer can report a new chat before WebKit updates the URL.
        case .ready(let kept, _) where kept.page == page: return self
        case .replying(let on) where on == page: return self
        case .unavailable(_, let on) where on == page: return self
        // A new chat is given its address while its first reply streams: still that reply.
        case .replying(let on) where isChatRoot(URL(string: on)) && sourceConversationId(page) != nil:
            return .replying(page: page)
        default: return .waiting
        }
    }
}

struct FileRow {
    let id: String
    let name: String
    let turn: Int
    let saved: URL?
    let canDrag: () -> Bool
}

struct HandoffDocument {
    let markdown: String
    /// Zero-based turn heading lines followed by the first line after the final turn.
    let turnBounds: [Int]

    func indexed(preface: String = "", appendix: String = "") -> String {
        let text = preface + markdown + appendix
        guard let first = turnBounds.first, let end = turnBounds.last else { return text }
        var lines = text.components(separatedBy: "\n")
        let offset = lineCount(preface) - 1
        guard first >= 0, end + offset <= lines.count, turnBounds.count >= 5 || lines.count >= 120 else { return text }
        let inserted = turnBounds.count + 2 // The index entries, comment delimiters and a blank line.
        let entries = zip(turnBounds, turnBounds.dropFirst()).map { start, end in
            let heading = start + offset
            var last = end + offset - 1
            while last > heading && lines[last].isEmpty { last -= 1 }
            let preview = lines[(heading + 1)..<(last + 1)].lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first {
                !$0.isEmpty && !$0.hasPrefix("<!--") && !$0.hasPrefix("_Content:")
            }?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
            let excerpt = preview.count > 72 ? String(preview.prefix(71)) + "…" : preview
            let label = lines[heading].dropFirst(3) + (excerpt.isEmpty ? "" : " | \(excerpt)")
            return "L\(heading + 1 + inserted)-L\(last + 1 + inserted) | \(label.replacingOccurrences(of: "--", with: "- -"))"
        }
        lines.insert(contentsOf: ["<!-- turn-index"] + entries + ["-->", ""], at: first + offset)
        return lines.joined(separator: "\n")
    }
}

/// Each saved file's line points at its local copy, and a "download this file" check goes once
/// every file it was about has a copy. When only the files kept it partial, it reads verified.
/// When `baseFolder` is given, copies living in that exact folder are written as `./<filename>` so the
/// hand-off folder can be moved into a project directory without breaking links.
func linkFiles(_ prepared: Prepared, copies: [String: (path: URL, sha256: String)],
               relativeTo baseFolder: URL? = nil) -> (HandoffDocument, String) {
    let total = prepared.attachments.count
    guard total > 0 else { return (prepared.document, "") }
    let remaining = { (linked: Int) in "\(linked) of \(total) files linked; the rest are references (download them from the Files list)." }
    guard !copies.isEmpty else { return (prepared.document, remaining(0)) }
    var lines = prepared.markdown.components(separatedBy: "\n")
    var linked = Set<String>(), dropped = Set<Int>()
    let base = baseFolder?.standardizedFileURL
    for file in prepared.attachments where lines.indices.contains(file.line) {
        guard let copy = copies[file.key] else { continue }
        let rawPath: String
        if let base, copy.path.deletingLastPathComponent().standardizedFileURL == base {
            rawPath = "./" + copy.path.lastPathComponent
        } else {
            rawPath = copy.path.path
        }
        guard let path = markdownFilePath(rawPath) else { continue }
        lines[file.line] = "- \(file.label) — \(path) · sha256 \(copy.sha256)"
        linked.insert(file.key)
    }
    var retained = Set<Int>()
    for file in prepared.attachments where file.check >= 0 {
        if linked.contains(file.key) { dropped.insert(file.check) }
        else { retained.insert(file.check) }
    }
    dropped.subtract(retained)
    if let first = dropped.min(), let header = lines[..<first].firstIndex(of: "## Content checks"), header > 0,
       let after = lines[(header + 2)...].firstIndex(of: ""), (header + 2..<after).allSatisfy(dropped.contains) {
        dropped.formUnion((header - 1)...(header + 1))
    }
    if linked.count == total, prepared.verifiedWithFiles, let source = lines.firstIndex(where: { $0.hasPrefix("Source: ") }) {
        lines[source] = lines[source].replacingOccurrences(of: " · verification: partial", with: " · verification: verified")
    }
    if !dropped.isEmpty { lines = lines.enumerated().filter { !dropped.contains($0.offset) }.map(\.element) }
    let document = HandoffDocument(markdown: lines.joined(separator: "\n"), turnBounds: prepared.turnBounds.map { $0 - dropped.count })
    return (document, linked.count == total ? "\(total) file\(total == 1 ? "" : "s") linked." : remaining(linked.count))
}

/// What the compiler gave for a choice of turns.
enum ProjectionResult {
    case success(ProjectedText)
    case failure(String)
}
