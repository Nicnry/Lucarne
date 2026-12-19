import Foundation

public struct ClaudeSession: Sendable {
    public let id: String
    public let title: String
    public let directory: String
    public let modified: Date
    public let file: String
}

public struct TranscriptLine: Sendable { public let isUser: Bool; public let text: String }

/// Lit les sessions que Claude Code conserve déjà dans ~/.claude/projects.
public final class ClaudeSessions: @unchecked Sendable {
    private let root: String
    private let lock = NSLock()
    private var cache: [String: ClaudeSession] = [:]

    public init(root: String = NSHomeDirectory() + "/.claude/projects") { self.root = root }

    public func clearCache() { lock.lock(); cache = [:]; lock.unlock() }

    public func recent(_ limit: Int = 200) -> [ClaudeSession] {
        let fm = FileManager.default
        var files: [(String, Date)] = []
        for dir in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            for f in (try? fm.contentsOfDirectory(atPath: "\(root)/\(dir)")) ?? [] where f.hasSuffix(".jsonl") {
                let p = "\(root)/\(dir)/\(f)"
                if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date { files.append((p, d)) }
            }
        }
        lock.lock(); defer { lock.unlock() }
        return files.sorted { $0.1 > $1.1 }.prefix(limit).compactMap { path, date in
            if let c = cache[path], c.modified == date { return c }
            guard let s = Self.read(path, date) else { return nil }
            cache[path] = s
            return s
        }
    }

    static func read(_ path: String, _ date: Date) -> ClaudeSession? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 512 * 1024)) ?? Data()
        for line in head.split(separator: 10) {
            guard let (o, text) = userText(line), let cwd = o["cwd"] as? String else { continue }
            let id = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let title = text.split(separator: "\n").first.map(String.init) ?? text
            return ClaudeSession(id: id, title: String(title.prefix(140)), directory: cwd, modified: date, file: path)
        }
        return nil
    }

    private static func userText(_ line: Data) -> ([String: Any], String)? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["type"] as? String == "user",
              o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true, let m = o["message"] as? [String: Any] else { return nil }
        let raw = m["content"] as? String
            ?? (m["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        let text = raw.replacingOccurrences(of: #"(?s)<system-reminder>.*?</system-reminder>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.hasPrefix("<") ? nil : (o, text)
    }

    /// Derniers échanges, pour réafficher une conversation reprise.
    public static func transcript(_ file: String, last: Int = 30) -> [TranscriptLine] {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: file), options: .mappedIfSafe) else { return [] }
        var lines: [TranscriptLine] = []
        for l in d.split(separator: 10) {
            if let (_, t) = userText(l) { lines.append(.init(isUser: true, text: t)); continue }
            guard let o = try? JSONSerialization.jsonObject(with: l) as? [String: Any], o["type"] as? String == "assistant", o["isSidechain"] as? Bool != true else { continue }
            let t = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if !t.isEmpty { lines.append(.init(isUser: false, text: t)) }
        }
        return Array(lines.suffix(last))
    }
}
