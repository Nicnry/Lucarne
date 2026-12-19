import Foundation

/// Coloration légère du code : commentaires, textes, nombres et mots-clés. Langage inconnu : aucune couleur.
public enum Highlighter {
    public enum Kind: Sendable { case comment, string, number, keyword }
    public struct Span: Sendable { public let range: Range<String.Index>, kind: Kind }

    private struct Language { var line: [String] = ["//"], block = true, quotes: Set<Character> = ["\"", "'"], words: Set<Substring>, fold = false }
    private static func words(_ s: String) -> Set<Substring> { Set(s.split(separator: " ").map { Substring(String($0)) }) }

    private static let c = words("if else for while do switch case default break continue return goto struct union enum typedef static const extern sizeof void int char float double long short unsigned signed bool auto class public private protected virtual override namespace template typename using new delete this true false nullptr NULL try catch throw import package interface extends implements final abstract instanceof super null boolean byte var foreach in async await func defer go select chan map range type fallthrough nil readonly string object")
    private static let js = words("const let var function return if else for while do switch case default break continue class extends new this super import export from as async await yield try catch finally throw typeof instanceof in of delete void null undefined true false interface type enum implements private public protected readonly static namespace declare")
    private static let swift = words("let var func struct class enum protocol extension actor import return if else guard for while repeat switch case default break continue in where is as try catch throw throws rethrows async await defer do init deinit self Self super nil true false static final private fileprivate internal public open override mutating lazy weak unowned some any inout associatedtype typealias subscript get set willSet didSet")
    private static let rust = words("let mut fn struct enum trait impl mod use pub crate self Self super return if else match for while loop break continue in where as async await move ref const static type dyn unsafe extern true false")
    private static let python = words("def class return if elif else for while break continue pass import from as with try except finally raise lambda yield global nonlocal assert del in is not and or None True False async await match case self")
    private static let shell = words("if then else elif fi for while do done case esac in function return local export set unset echo cd exit source sudo true false")
    private static let ruby = words("def class module end if elsif else unless case when while until do return yield begin rescue ensure raise require include extend attr_accessor self nil true false and or not then in")
    private static let sql = words("select from where insert into update delete set values create table drop alter add join left right inner outer on as and or not null is in like between order by group having limit offset union distinct primary key foreign references default index view with case when then else end")

    private static func language(_ s: String) -> Language? {
        switch s.lowercased() {
        case "swift": Language(quotes: ["\""], words: swift)
        case "rust", "rs": Language(quotes: ["\""], words: rust)   // « ' » marque aussi les durées de vie
        case "js", "jsx", "ts", "tsx", "javascript", "typescript", "mjs": Language(quotes: ["\"", "'", "`"], words: js)
        case "c", "h", "cpp", "c++", "cc", "hpp", "java", "kotlin", "kt", "go", "cs", "csharp", "c#", "objc", "objective-c", "php", "dart", "scala": Language(words: c)
        case "python", "py": Language(line: ["#"], block: false, words: python)
        case "sh", "bash", "zsh", "shell", "fish", "console": Language(line: ["#"], block: false, words: shell)
        case "ruby", "rb": Language(line: ["#"], block: false, words: ruby)
        case "sql": Language(line: ["--"], words: sql, fold: true)
        case "json", "jsonc": Language(quotes: ["\""], words: words("true false null"))
        case "yaml", "yml", "toml", "ini", "conf", "dockerfile", "makefile": Language(line: ["#"], block: false, words: words("true false null yes no on off"))
        case "css", "scss", "less": Language(line: [], words: [])
        default: nil
        }
    }

    public static func spans(_ code: String, language name: String) -> [Span] {
        guard code.utf8.count < 40_000, let l = language(name) else { return [] }
        var out: [Span] = [], i = code.startIndex
        let end = code.endIndex
        func line(from i: String.Index) -> String.Index { code[i...].firstIndex(where: \.isNewline) ?? end }
        while i < end {
            let ch = code[i], rest = code[i...]
            let spaced = i == code.startIndex || code[code.index(before: i)].isWhitespace
            if l.line.contains(where: { rest.hasPrefix($0) && ($0 != "#" || spaced) }) {
                let e = line(from: i); out.append(Span(range: i..<e, kind: .comment)); i = e
            } else if l.block, rest.hasPrefix("/*") {
                let e = rest.dropFirst(2).range(of: "*/")?.upperBound ?? end; out.append(Span(range: i..<e, kind: .comment)); i = e
            } else if l.quotes.contains(ch) {
                let fence = String(repeating: ch, count: 3), triple = rest.hasPrefix(fence)
                var j = code.index(i, offsetBy: triple ? 3 : 1)
                while j < end {
                    if code[j] == "\\" { j = code.index(j, offsetBy: 2, limitedBy: end) ?? end; continue }
                    if triple ? code[j...].hasPrefix(fence) : code[j] == ch { j = code.index(j, offsetBy: triple ? 3 : 1); break }
                    if !triple, ch != "`", code[j].isNewline { break }
                    j = code.index(after: j)
                }
                out.append(Span(range: i..<j, kind: .string)); i = j
            } else if ch.isLetter || ch == "_" || ch == "@" {
                let e = rest.dropFirst().firstIndex { !($0.isLetter || $0.isNumber || $0 == "_") } ?? end
                if l.words.contains(l.fold ? Substring(code[i..<e].lowercased()) : code[i..<e]) { out.append(Span(range: i..<e, kind: .keyword)) }
                i = e
            } else if ch.isASCII, ch.isNumber {
                let e = rest.firstIndex { !($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") } ?? end
                out.append(Span(range: i..<e, kind: .number)); i = e
            } else { i = code.index(after: i) }
        }
        return out
    }
}

/// Markdown des réponses, découpé en blocs.
public enum MarkdownBlock: Equatable, Sendable {
    case code(String, language: String), heading(String, level: Int), line(String, marker: String?, indent: Int), quote(String), rule
    case table(header: [String], rows: [[String]], trailing: [Bool])

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = [], code: (lines: [String], language: String, indent: Int)?
        let all = text.components(separatedBy: "\n")
        var n = 0
        while n < all.count {
            let raw = all[n], t = raw.trimmingCharacters(in: .whitespaces); n += 1
            if t.hasPrefix("```") {
                if let c = code { out.append(.code(c.lines.joined(separator: "\n"), language: c.language)); code = nil }
                else { code = ([], String(t.dropFirst(3).prefix { !$0.isWhitespace && $0 != "{" }), raw.prefix { $0 == " " }.count) }
                continue
            }
            if let c = code { code!.lines.append(String(raw.dropFirst(min(c.indent, raw.prefix { $0 == " " }.count)))); continue }
            if t.isEmpty { continue }
            if t.contains("|"), n < all.count, let align = alignment(all[n]), case let header = cells(t), header.count == align.count {
                n += 1
                var rows: [[String]] = []
                while n < all.count, case let r = all[n].trimmingCharacters(in: .whitespaces), r.contains("|") {
                    // Chaque ligne a autant de cases que l'en-tête.
                    rows.append(Array((cells(r) + Array(repeating: "", count: header.count)).prefix(header.count))); n += 1
                }
                out.append(.table(header: header, rows: rows, trailing: align)); continue
            }
            let indent = raw.prefix { $0 == " " }.count / 2
            if let r = t.range(of: #"^#{1,6} "#, options: .regularExpression) { out.append(.heading(String(t[r.upperBound...]), level: t.prefix { $0 == "#" }.count)) }
            else if t.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil { out.append(.rule) }
            else if t.hasPrefix(">") { out.append(.quote(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))) }
            else if let r = t.range(of: #"^[-*+] "#, options: .regularExpression) { out.append(.line(String(t[r.upperBound...]), marker: "•", indent: indent)) }
            else if let r = t.range(of: #"^\d+[.)] "#, options: .regularExpression) { out.append(.line(String(t[r.upperBound...]), marker: t[r].trimmingCharacters(in: .whitespaces), indent: indent)) }
            else { out.append(.line(t, marker: nil, indent: 0)) }
        }
        if let c = code { out.append(.code(c.lines.joined(separator: "\n"), language: c.language)) }
        return out
    }

    /// « |---|--:| » → colonnes alignées à droite ou non.
    private static func alignment(_ s: String) -> [Bool]? {
        guard s.contains("-"), s.contains("|"), s.allSatisfy({ "|-: \t".contains($0) }) else { return nil }
        let c = cells(s.trimmingCharacters(in: .whitespaces))
        return c.allSatisfy { $0.contains("-") } ? c.map { $0.hasSuffix(":") && !$0.hasPrefix(":") } : nil
    }

    /// Les barres échappées ou entre accents graves ne séparent pas les cases.
    private static func cells(_ s: String) -> [String] {
        var out = [""], tick = false, escaped = false
        for ch in s {
            if escaped { out[out.count - 1] += ch == "|" ? "|" : "\\" + String(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "`" { tick.toggle() }
            if ch == "|", !tick { out.append("") } else { out[out.count - 1].append(ch) }
        }
        if escaped { out[out.count - 1] += "\\" }
        out = out.map { $0.trimmingCharacters(in: .whitespaces) }
        if s.hasPrefix("|") { out.removeFirst() }
        if s.hasSuffix("|"), out.count > 1, out.last == "" { out.removeLast() }
        return out
    }
}
