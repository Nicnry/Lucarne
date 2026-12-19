import Foundation

public struct Snippet: Codable, Identifiable, Equatable, Sendable {
    public var id: String, name: String, text: String
    public init(id: String = "snippet:" + UUID().uuidString, name: String, text: String) { self.id = id; self.name = name; self.text = text }

    public static let placeholders = ["{date}", "{heure}", "{presse-papiers}"]
    /// Remplace les variables en un seul passage : un texte copié contenant « {date} » reste tel quel.
    public func expanded(now: Date = .now, clipboard: String?, locale: Locale = Locale(identifier: "fr_FR"), zone: TimeZone = .current) -> String {
        func format(_ date: Date.FormatStyle.DateStyle, _ time: Date.FormatStyle.TimeStyle) -> String {
            var f = Date.FormatStyle(date: date, time: time, locale: locale); f.timeZone = zone; return now.formatted(f)
        }
        var out = "", rest = text[...]
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]; rest = rest[open...]
            guard let p = Self.placeholders.first(where: rest.hasPrefix) else { out.append("{"); rest = rest.dropFirst(); continue }
            out += p == "{date}" ? format(.long, .omitted) : p == "{heure}" ? format(.omitted, .shortened) : clipboard ?? ""
            rest = rest.dropFirst(p.count)
        }
        return out + rest
    }
}

public struct QuickLink: Codable, Identifiable, Equatable, Sendable {
    public var id: String, name: String, address: String
    public init(id: String = "link:" + UUID().uuidString, name: String, address: String) { self.id = id; self.name = name; self.address = address }

    public var takesQuery: Bool { address.contains("{q}") }
    public func url(_ query: String = "") -> URL? {
        // Tout est encodé : la recherche ne peut ni ajouter de paramètre ni changer de site.
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return URL(string: address.replacingOccurrences(of: "{q}", with: query.addingPercentEncoding(withAllowedCharacters: safe) ?? ""))
    }
    /// « github.com » → « https://github.com ». `nil` si ce n'est pas une adresse.
    public static func clean(_ s: String) -> String? {
        var a = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !a.contains(where: \.isWhitespace) else { return nil }
        if a.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:(?![0-9]+(/|$))"#, options: .regularExpression) == nil { a = "https://" + a }
        guard let u = QuickLink(name: "", address: a).url("x"), u.scheme != nil else { return nil }
        // Le site lui-même ne peut pas dépendre de ce qui est tapé.
        if ["http", "https"].contains(u.scheme?.lowercased()) { guard let h = u.host(), !h.isEmpty, QuickLink(name: "", address: a).url("y")?.host() == h else { return nil } }
        return a
    }
}

/// Raccourci clavier et alias d'un élément : app, commande, fichier, texte type ou lien.
public struct Shortcut: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Sendable {
        public var code: Int, modifiers: Int, label: String
        public init(code: Int, modifiers: Int, label: String) { self.code = code; self.modifiers = modifiers; self.label = label }
    }
    public var title: String, alias: String, key: Key?
    public init(title: String, alias: String = "", key: Key? = nil) { self.title = title; self.alias = alias; self.key = key }
}

public struct Library: Codable, Equatable, Sendable {
    public var snippets: [Snippet] = [], links: [QuickLink] = [], shortcuts: [String: Shortcut] = [:]
    public init() {}

    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// « gh lucarne » → l'élément d'alias « gh », et « lucarne ». Le nom complet d'un lien convient aussi.
    public func match(_ query: String) -> (id: String, rest: String)? {
        let q = query.drop { $0 == " " }, names = shortcuts.filter { !$0.value.alias.isEmpty }.map { ($0.key, $0.value.alias) } + links.map { ($0.id, $0.name) }
        for (id, name) in names.sorted(by: { $0.1.count > $1.1.count }) where q.count >= name.count && Self.fold(String(q.prefix(name.count))) == Self.fold(name) {
            let rest = q.dropFirst(name.count)
            if rest.isEmpty || rest.first == " " { return (id, rest.trimmingCharacters(in: .whitespaces)) }
        }
        return nil
    }

    /// Message si l'alias ou le raccourci est déjà pris.
    public func conflict(_ s: Shortcut, for id: String) -> String? {
        if s.alias.contains(where: \.isWhitespace) { return "Un alias s'écrit en un seul mot." }
        if s.alias.contains(":") { return "Un alias ne peut pas contenir « : »." }
        for (other, x) in shortcuts where other != id {
            if !s.alias.isEmpty, Self.fold(x.alias) == Self.fold(s.alias) { return "L'alias « \(s.alias) » sert déjà à « \(x.title) »." }
            if let k = s.key, let l = x.key, k.code == l.code, k.modifiers == l.modifiers { return "\(k.label) sert déjà à « \(x.title) »." }
        }
        return nil
    }

    public mutating func remove(_ id: String) {
        snippets.removeAll { $0.id == id }; links.removeAll { $0.id == id }; shortcuts[id] = nil
    }
}

/// Fichier local, droits 0600.
public final class LibraryStore {
    public private(set) var library = Library()
    private let url: URL
    public init(url: URL) {
        self.url = url
        guard let d = try? Data(contentsOf: url) else { return }
        if let l = try? JSONDecoder().decode(Library.self, from: d) { library = l }
        // Illisible : mis de côté plutôt qu'écrasé au prochain enregistrement.
        else { try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("illisible-\(Int(Date().timeIntervalSince1970))")) }
    }
    public func update(_ change: (inout Library) -> Void) {
        change(&library)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(library) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
