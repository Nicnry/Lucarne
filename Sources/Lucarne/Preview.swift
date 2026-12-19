import AppKit
import LucarneCore
import QuickLookUI
import SwiftUI

/// Aperçu de macOS, le même que la barre d'espace du Finder. Rien n'est ouvert ni lancé.
struct QuickLook: NSViewRepresentable {
    let path: String
    func makeNSView(context: Context) -> NSView {
        guard let v = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        v.autostarts = false; v.shouldCloseWithWindow = false
        v.previewItem = URL(fileURLWithPath: path) as NSURL
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        let u = URL(fileURLWithPath: path)
        if let v = v as? QLPreviewView, (v.previewItem as? NSURL)?.path != u.path { v.previewItem = u as NSURL }
    }
    static func dismantleNSView(_ v: NSView, coordinator: ()) { (v as? QLPreviewView)?.close() }
}

struct PreviewPane: View {
    let item: Item?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch item?.preview {
            case .file(let p):
                QuickLook(path: p).frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text((p as NSString).lastPathComponent).font(.app(size: 13, weight: .medium)).lineLimit(2).textSelection(.enabled)
                    Text(facts(p)).font(.app(size: 12)).foregroundStyle(Theme.muted)
                }
            case .text(let s):
                ScrollView { Text(s.prefix(20_000)).font(.app(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                Text("\(s.count.formatted()) caractères").font(.app(size: 12)).foregroundStyle(Theme.muted)
            case .image(let i, let note):
                Image(nsImage: i).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 6))
                Text(note).font(.app(size: 12)).foregroundStyle(Theme.muted)
            case nil:
                Text("Pas d'aperçu pour cet élément").font(.app(size: 13)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func facts(_ p: String) -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: p), folder = isFolder(p)
        return [folder ? nil : (a?[.size] as? Int).map(bytes), (a?[.modificationDate] as? Date).map { "modifié " + $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct EditorView: View {
    let model: Model
    @Bindable var editor: Editor
    @FocusState private var focused: Editor.Field?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { model.closeEditor() } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Retour")
                Text(title).font(.app(size: 14, weight: .semibold)).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 16).frame(height: 48).background(DragArea())
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if editor.kind != .shortcut { field("Nom", editor.kind == .link ? "GitHub" : "Signature", $editor.name).focused($focused, equals: .name) }
                    if editor.kind == .snippet { snippet }
                    if editor.kind == .link {
                        field("Adresse", "https://github.com/search?q={q}", $editor.body).focused($focused, equals: .body)
                        note("{q} est remplacé par ce que tu tapes après l'alias, par exemple « gh swift ».")
                    }
                    field("Alias", "Un mot court, facultatif", $editor.alias).focused($focused, equals: .alias)
                    VStack(alignment: .leading, spacing: 6) {
                        label("Raccourci clavier")
                        HStack(spacing: 8) {
                            Button(editor.recording ? "Tape le raccourci…" : editor.key?.label ?? "Enregistrer…") { editor.recording ? model.stopRecordingShortcut() : model.recordShortcut() }
                                .buttonStyle(ActionButton(primary: editor.recording))
                            if editor.key != nil, !editor.recording { Button("Retirer") { editor.key = nil; editor.problem = nil }.buttonStyle(ActionButton()) }
                        }
                        note("Fonctionne partout, même quand Lucarne est fermée à l'écran.")
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            Theme.line.frame(height: 1)
            HStack(spacing: 14) {
                if let p = editor.problem { Label(p, systemImage: "exclamationmark.triangle.fill").font(.app(size: 13, weight: .medium)).foregroundStyle(Theme.warning).lineLimit(2) }
                Spacer()
                Hint("Annuler", "esc")
                Button("Enregistrer  ⌘↩") { model.saveEditor() }.buttonStyle(ActionButton(primary: true))
            }
            .padding(.horizontal, 16).frame(height: 52).background(DragArea())
        }
        .onAppear { DispatchQueue.main.async { focused = editor.field } }
        .onChange(of: editor.field) { _, f in focused = f }
        .onChange(of: focused) { _, f in if let f { editor.field = f } }
    }

    private var title: String {
        switch editor.kind {
        case .snippet: editor.isNew ? "Nouveau texte type" : "Modifier le texte type"
        case .link: editor.isNew ? "Nouveau lien rapide" : "Modifier le lien rapide"
        case .shortcut: editor.name
        }
    }
    private var snippet: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Texte")
            TextEditor(text: $editor.body).focused($focused, equals: .body).font(.app(size: 13)).scrollContentBackground(.hidden).frame(height: 130).padding(6)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line)).accessibilityLabel("Texte")
            HStack(spacing: 8) {
                Text("Ajouter").font(.app(size: 12)).foregroundStyle(Theme.muted)
                ForEach(Snippet.placeholders, id: \.self) { p in
                    Button(p) { editor.body += p }.buttonStyle(.plain).font(Theme.mono(12)).foregroundStyle(Theme.accent)
                }
            }
        }
    }
    private func label(_ s: String) -> some View { Text(s).font(Theme.heading).foregroundStyle(Theme.muted) }
    private func note(_ s: String) -> some View { Text(s).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
    private func field(_ t: String, _ example: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            label(t)
            TextField("", text: value).textFieldStyle(.plain).font(.app(size: 14)).modifier(Placeholder(text: example, visible: value.wrappedValue.isEmpty))
                .accessibilityLabel(t).padding(.horizontal, 10).frame(height: 34)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        }
    }
}

/// Réglages > Raccourcis.
struct ShortcutsView: View {
    let model: Model
    @State private var note: String?

    var body: some View {
        let l = model.library, owned = Set(l.snippets.map(\.id) + l.links.map(\.id))
        let direct = l.shortcuts.filter { !owned.contains($0.key) }.sorted { $0.value.title.localizedStandardCompare($1.value.title) == .orderedAscending }
        VStack(alignment: .leading, spacing: 10) {
            header("Apps, commandes et fichiers") {
                if model.missingWindowKeys { Button("Ajouter ⌃⌥ + flèches pour les fenêtres") { note = model.addWindowKeys() }.buttonStyle(ActionButton()) }
            }
            hint(note ?? "Dans la recherche, ⌘K puis « Raccourci et alias… » sur n'importe quel élément.", warning: note != nil)
            if !direct.isEmpty {
                card(direct.map { ($0.key, $0.value.title, "") }) { id, title in model.editShortcut(id, title) } remove: { id in model.updateLibrary { $0.shortcuts[id] = nil } }
            }
            header("Textes types") { Button("Ajouter…") { model.edit(nil as Snippet?) }.buttonStyle(ActionButton()) }.padding(.top, 10)
            if l.snippets.isEmpty { hint("Signature, adresse, réponse fréquente : insérés dans l'app où tu écris.") }
            else { card(l.snippets.map { ($0.id, $0.name, $0.text) }) { id, t in model.editShortcut(id, t) } remove: { id in model.updateLibrary { $0.remove(id) } } }
            header("Liens rapides") { Button("Ajouter…") { model.edit(nil as QuickLink?) }.buttonStyle(ActionButton()) }.padding(.top, 10)
            if l.links.isEmpty { hint("Cherche directement sur un site : « gh swift » ouvre la recherche de GitHub.") }
            else { card(l.links.map { ($0.id, $0.name, $0.address) }) { id, t in model.editShortcut(id, t) } remove: { id in model.updateLibrary { $0.remove(id) } } }
        }
    }

    private func header(_ s: String, @ViewBuilder _ button: () -> some View) -> some View {
        HStack { Text(s).font(Theme.heading).foregroundStyle(Theme.muted); Spacer(); button() }.frame(minHeight: 28)
    }
    private func hint(_ s: String, warning: Bool = false) -> some View {
        Text(s).font(.app(size: 12)).foregroundStyle(warning ? Theme.warning : Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
    private func card(_ rows: [(id: String, title: String, detail: String)], edit: @escaping (String, String) -> Void, remove: @escaping (String) -> Void) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.id) { r in
                let s = model.library.shortcuts[r.id]
                if r.id != rows.first?.id { Theme.line.frame(height: 1).padding(.leading, 14) }
                HStack(spacing: 10) {
                    Text(r.title).font(.app(size: 13.5)).lineLimit(1).layoutPriority(1)
                    Text(r.detail.replacingOccurrences(of: "\n", with: " ")).font(.app(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    if let a = s?.alias, !a.isEmpty { Text(a).font(Theme.mono(12)).foregroundStyle(Theme.accent).fixedSize() }
                    if let k = s?.key { KeyCap(k.label) }
                    Button("Modifier") { edit(r.id, r.title) }.buttonStyle(.plain).font(.app(size: 12)).foregroundStyle(Theme.accent)
                    DeleteButton(name: r.title) { remove(r.id) }
                }
                .padding(.horizontal, 14).frame(height: 40)
            }
        }
        .background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Deux clics pour supprimer : le premier demande confirmation sur place.
private struct DeleteButton: View {
    let name: String, run: () -> Void
    @State private var sure = false
    var body: some View {
        Button { if sure { run() } else { sure = true; DispatchQueue.main.asyncAfter(deadline: .now() + 3) { sure = false } } } label: {
            if sure { Text("Confirmer").font(.app(size: 12, weight: .medium)).foregroundStyle(Theme.warning) } else { Image(systemName: "minus.circle").foregroundStyle(Theme.muted) }
        }
        .buttonStyle(.plain).accessibilityLabel(sure ? "Confirmer la suppression de \(name)" : "Supprimer \(name)")
    }
}

struct KeyCap: View {
    let label: String
    init(_ l: String) { label = l }
    var body: some View {
        Text(label).font(.app(size: 11.5, weight: .medium)).foregroundStyle(Theme.text).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 4)).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line)).fixedSize()
    }
}
