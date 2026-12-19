import LucarneCore
import SwiftUI

/// Réponses de l'IA : titres, listes, tableaux, citations et code coloré.
struct MarkdownView: View {
    let text: String

    private func inline(_ s: String) -> Text {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for r in a.runs where r.inlinePresentationIntent?.contains(.code) == true { a[r.range].foregroundColor = Theme.accent }
        return Text(a)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, b in
                switch b {
                case .heading(let s, let level): inline(s).font(.app(size: level == 1 ? 18 : level == 2 ? 16 : 14.5, weight: .semibold)).padding(.top, 5)
                case .code(let s, let language): CodeBlock(code: s, language: language)
                case .table(let header, let rows, let trailing): table(header, rows, trailing)
                case .quote(let s):
                    inline(s).foregroundStyle(Theme.muted).padding(.leading, 12)
                        .overlay(alignment: .leading) { Theme.accent.opacity(0.5).frame(width: 3).clipShape(Capsule()) }
                case .rule: Theme.line.frame(height: 1).padding(.vertical, 4)
                case .line(let s, let marker, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let marker { Text(marker).foregroundStyle(Theme.accent).monospacedDigit() }
                        inline(s).lineSpacing(3.5)
                    }
                    .padding(.leading, CGFloat(indent) * 16)
                }
            }
        }
        .font(.app(size: 14)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func table(_ header: [String], _ rows: [[String]], _ trailing: [Bool]) -> some View {
        func cell(_ s: String, _ i: Int) -> some View {
            inline(s).font(.app(size: 13)).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(trailing[i] ? .trailing : .leading)
                .padding(.horizontal, 12).padding(.vertical, 7).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: trailing[i] ? .topTrailing : .topLeading)
        }
        return Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { ForEach(header.indices, id: \.self) { i in cell(header[i], i).fontWeight(.semibold).gridColumnAlignment(trailing[i] ? .trailing : .leading) } }
                .background(Theme.fill)
            ForEach(rows.indices, id: \.self) { r in
                Theme.line.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                GridRow { ForEach(header.indices, id: \.self) { i in cell(rows[r][i], i) } }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
    }
}

struct CodeBlock: View {
    let code: String, language: String
    @State private var copied = false

    private var colored: AttributedString {
        var out = AttributedString(), at = code.startIndex
        let c = Theme.syntax
        for s in Highlighter.spans(code, language: language) {
            out += AttributedString(code[at..<s.range.lowerBound])
            var part = AttributedString(code[s.range])
            part.foregroundColor = switch s.kind { case .comment: c.comment; case .string: c.string; case .number: c.number; case .keyword: c.keyword }
            out += part; at = s.range.upperBound
        }
        return out + AttributedString(code[at...])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "Texte" : language)
                Spacer()
                Button { copyToClipboard(code); copied = true; DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false } } label: {
                    Label(copied ? "Copié" : "Copier", systemImage: copied ? "checkmark" : "doc.on.doc").contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(copied ? Theme.accent : Theme.muted)
            }
            .font(.app(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted).padding(.horizontal, 12).frame(height: 28)
            Theme.line.frame(height: 1)
            ScrollView(.horizontal) { Text(colored).font(Theme.mono(12.5)).lineSpacing(2.5).padding(12) }
        }
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
    }
}

struct ChangeCount: View {
    let change: FileChange
    var body: some View {
        HStack(spacing: 6) {
            if change.added > 0 { Text("+\(change.added)").foregroundStyle(Theme.added) }
            if change.removed > 0 { Text("−\(change.removed)").foregroundStyle(Theme.removed) }
        }
        .font(Theme.mono(12, .medium)).fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel("\(change.added) lignes ajoutées, \(change.removed) retirées")
    }
}

/// Lignes retirées et ajoutées. Le signe et la couleur disent la même chose.
struct DiffView: View {
    let lines: [FileChange.Line], height: CGFloat

    private func look(_ k: FileChange.Line.Kind) -> (sign: String, text: Color, back: Color) {
        switch k {
        case .added: ("+", Theme.added, Theme.added.opacity(0.13))
        case .removed: ("−", Theme.removed, Theme.removed.opacity(0.13))
        case .same: (" ", Theme.text, .clear)
        case .gap, .title: ("", Theme.muted, Theme.fill)
        }
    }

    var body: some View {
        let digits = String(lines.compactMap(\.number).max() ?? 0).count, row = 18 * Appearance.shared.text.scale
        // Lignes longues : elles passent à la ligne plutôt que de sortir du cadre sans qu'on le voie.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    let s = look(l.kind)
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        if l.kind != .gap, l.kind != .title {
                            if digits > 0, lines.contains(where: { $0.number != nil }) {
                                Text(l.number.map(String.init) ?? "").foregroundStyle(Theme.muted).frame(width: CGFloat(digits) * 7.5 * Appearance.shared.text.scale, alignment: .trailing)
                            }
                            Text(s.sign).foregroundStyle(s.text).frame(width: 9)
                        }
                        Text(l.text.isEmpty ? " " : l.text.replacingOccurrences(of: "\t", with: "    ")).foregroundStyle(s.text).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 1.5).frame(minHeight: row).background(s.back)
                }
            }
            .font(Theme.mono(12)).textSelection(.enabled)
        }
        .frame(height: min(height, CGFloat(lines.count + lines.reduce(0) { $0 + $1.text.count / 90 }) * row + 4))
        .background(Theme.fill.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }
}

/// La comparaison lit le fichier : une seule fois par demande, pas à chaque redessin.
enum DiffCache {
    private static var last: (id: String, change: FileChange?)?
    static func clear() { last = nil }
    static func change(_ r: PermissionRequest, _ directory: String) -> FileChange? {
        if let last, last.id == r.id { return last.change }
        let c = FileChange(tool: r.tool, input: r.input, directory: directory)
        last = (r.id, c)
        return c
    }
}
