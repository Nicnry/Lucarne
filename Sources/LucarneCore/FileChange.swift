import Foundation

/// Ce qu'une IA veut changer dans un fichier, en lignes retirées et ajoutées.
/// Les lignes modifiées ne sont jamais tronquées : c'est ce que l'on approuve. Seul l'inchangé est replié.
public struct FileChange: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Kind: Sendable { case same, removed, added, gap, title }
        public let kind: Kind, text: String, number: Int?
        public init(_ kind: Kind, _ text: String, _ number: Int? = nil) { self.kind = kind; self.text = FileChange.visible(text); self.number = number }
    }
    public let path: String
    public let lines: [Line]
    /// Remarque à lire avant d'accepter.
    public let note: String?
    public var added: Int { lines.count { $0.kind == .added } }
    public var removed: Int { lines.count { $0.kind == .removed } }

    static let maxFile = 2_000_000

    /// `nil` si l'outil ne modifie pas de fichier, ou si la demande n'a pas la forme attendue : le texte brut est alors affiché.
    public init?(tool: String, input: [String: Any], directory: String) {
        if tool == "Patch" {
            guard let d = input["diff"] as? String, !d.isEmpty else { return nil }
            self.init(path: (input["files"] as? [String])?.joined(separator: ", ") ?? "", lines: Self.patch(d), note: nil); return
        }
        guard let p = input["file_path"] as? String else { return nil }
        let full = p.hasPrefix("/") ? p : directory + "/" + p
        let exists = (try? FileManager.default.attributesOfItem(atPath: full)) != nil
        let size = (try? FileManager.default.attributesOfItem(atPath: (full as NSString).resolvingSymlinksInPath))?[.size] as? Int ?? 0
        let current = exists && size <= Self.maxFile ? FileManager.default.contents(atPath: full).flatMap { String(data: $0, encoding: .utf8) } : nil
        // Un champ que Lucarne ne connaît pas : tout montrer tel quel plutôt que d'en cacher une partie.
        let known: Set<String> = tool == "Write" ? ["file_path", "content"] : ["file_path", "old_string", "new_string", "replace_all"]
        guard Set(input.keys).isSubset(of: known) else { return nil }
        switch tool {
        case "Write":
            guard let new = input["content"] as? String else { return nil }
            self.init(path: p, lines: Self.diff(current ?? "", new, context: 3),
                      note: !exists ? "Nouveau fichier." : current == nil ? "Remplace un fichier existant que Lucarne ne peut pas comparer." : nil)
        case "Edit":
            guard let old = input["old_string"] as? String, let new = input["new_string"] as? String else { return nil }
            let all = input["replace_all"] as? Bool ?? false, count = old.isEmpty ? 0 : (current?.components(separatedBy: old).count ?? 1) - 1
            if let current, count == 1 || (all && count > 1) {
                let after = all ? current.replacingOccurrences(of: old, with: new) : current.replacingCharacters(in: current.range(of: old)!, with: new)
                self.init(path: p, lines: Self.diff(current, after, context: 3), note: count > 1 ? "\(count) remplacements." : nil)
            } else {
                self.init(path: p, lines: Self.diff(old, new, context: 3).map { Line($0.kind, $0.text) },
                          note: old.isEmpty ? (exists ? nil : "Nouveau fichier.") : "Passage introuvable tel quel dans le fichier : la modification peut échouer.")
            }
        default: return nil
        }
    }

    init(path: String, lines: [Line], note: String?) { self.path = path; self.lines = lines; self.note = note }

    static func split(_ s: String) -> [String] {
        if s.isEmpty { return [] }
        // « \r\n » est un seul caractère pour Swift : on découpe sur les octets de fin de ligne.
        var l = s.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if l.last == "" { l.removeLast() }
        return l
    }

    static func diff(_ old: String, _ new: String, context: Int) -> [Line] {
        let a = split(old), b = split(new)
        var head = 0, tail = 0
        while head < min(a.count, b.count), same(a[head], b[head]) { head += 1 }
        while tail < min(a.count, b.count) - head, same(a[a.count - 1 - tail], b[b.count - 1 - tail]) { tail += 1 }
        let x = Array(a[head..<a.count - tail]), y = Array(b[head..<b.count - tail])

        var gone = Set<Int>(), came = Set<Int>()
        if x.count + y.count > 4000 { gone = Set(x.indices); came = Set(y.indices) }   // trop gros pour chercher les lignes communes
        else { for c in y.difference(from: x, by: same) { switch c { case .remove(let i, _, _): gone.insert(i); case .insert(let i, _, _): came.insert(i) } } }

        var all = (0..<head).map { Line(.same, a[$0], $0 + 1) }, i = 0, j = 0
        while i < x.count || j < y.count {
            if i < x.count, gone.contains(i) { all.append(Line(.removed, x[i], head + i + 1)); i += 1 }
            else if j < y.count, came.contains(j) { all.append(Line(.added, y[j], head + j + 1)); j += 1 }
            else { all.append(Line(.same, y[j], head + j + 1)); i += 1; j += 1 }
        }
        for k in 0..<tail { all.append(Line(.same, b[b.count - tail + k], b.count - tail + k + 1)) }
        if !all.contains(where: { $0.kind != .same }) {
            return [Line(.gap, old == new ? "Aucun changement" : "Seul le saut de ligne final change")]
        }
        return fold(all, context)
    }
    /// Comparaison exacte : pour Swift, deux écritures Unicode d'un même caractère seraient égales.
    private static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    private static func fold(_ all: [Line], _ context: Int) -> [Line] {
        var keep = [Bool](repeating: false, count: all.count)
        for (i, l) in all.enumerated() where l.kind != .same { for k in max(0, i - context)...min(all.count - 1, i + context) { keep[k] = true } }
        var out: [Line] = [], hidden = 0
        func flush() { if hidden > 0 { out.append(Line(.gap, hidden == 1 ? "1 ligne inchangée" : "\(hidden) lignes inchangées")); hidden = 0 } }
        for (i, l) in all.enumerated() { if keep[i] { flush(); out.append(l) } else { hidden += 1 } }
        flush()
        return out
    }

    private static func patch(_ d: String) -> [Line] {
        split(d).map { l in
            if l.hasPrefix("@@") || l.hasPrefix("+++") || l.hasPrefix("---") { return Line(.title, l) }
            if l.hasPrefix("+") { return Line(.added, String(l.dropFirst())) }
            if l.hasPrefix("-") { return Line(.removed, String(l.dropFirst())) }
            return Line(.same, l)
        }
    }

    /// Rend visibles les caractères qui peuvent faire lire autre chose que ce qui sera écrit.
    static func visible(_ s: String) -> String {
        func odd(_ u: Unicode.Scalar) -> Bool {
            switch u.value { case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFEFF, 0x00...0x08, 0x0B...0x1F, 0x7F: true; default: false }
        }
        // Un retour chariot en fin de ligne est la marque des fichiers Windows, pas une ruse.
        let body = s.unicodeScalars.last == "\r" ? String(s.unicodeScalars.dropLast()) : s
        guard body.unicodeScalars.contains(where: odd) else { return body }
        return body.unicodeScalars.map { odd($0) ? "⟨U+\(String(format: "%04X", $0.value))⟩" : String($0) }.joined()
    }
}
