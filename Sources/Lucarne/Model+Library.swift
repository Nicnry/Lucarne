import AppKit
import Carbon.HIToolbox
import LucarneCore
import Observation

/// Formulaire ouvert : un texte type, un lien, ou seulement le raccourci et l'alias d'un élément.
@Observable final class Editor {
    enum Kind { case snippet, link, shortcut }
    let kind: Kind, id: String, isNew: Bool
    var name = ""
    var body = ""
    var alias = ""
    var key: Shortcut.Key?
    enum Field { case name, body, alias }
    /// Champ actif. macOS ne sait pas passer de l'un à l'autre avec ⇥ dans cette fenêtre.
    var field: Field
    private var fields: [Field] { kind == .shortcut ? [.alias] : [.name, .body, .alias] }
    func next(_ d: Int) { let n = fields.count; field = fields[((fields.firstIndex(of: field) ?? 0) + d + n) % n] }
    var recording = false
    var problem: String?
    init(kind: Kind, id: String, isNew: Bool) { self.kind = kind; self.id = id; self.isNew = isNew; field = kind == .shortcut ? .alias : .name }
}

extension HotKey {
    var key: Shortcut.Key { .init(code: code, modifiers: modifiers, label: label) }
    /// Un raccourci global retire la combinaison à toutes les autres apps : ⌘C, ⌥E ou ⌃C doivent leur rester.
    var isSafe: Bool { label.range(of: #"^F\d+$"#, options: .regularExpression) != nil || [cmdKey, optionKey, controlKey].count { modifiers & $0 != 0 } >= 2 }
}

extension Model {
    var library: Library { _ = libraryTick; return store.library }
    func updateLibrary(_ change: (inout Library) -> Void) {
        store.update(change); libraryTick += 1
        failedKeys = applyShortcuts(store.library.shortcuts.compactMapValues(\.key))
        refresh()
    }

    // MARK: Éléments

    func snippetItem(_ s: Snippet, section: String) -> Item {
        let app = targetApp?.localizedName, direct = Desktop.trusted && app != nil
        let copy = ItemAction(title: "Copier", symbol: "doc.on.doc") { copyToClipboard(s.expanded(clipboard: NSPasteboard.general.string(forType: .string))) }
        let insert = ItemAction(title: "Insérer dans \(app ?? "l'app")", symbol: "text.insert") { [weak self] in self?.insert(s) }
        return Item(id: s.id, title: s.name, subtitle: String(s.text.prefix(90)).replacingOccurrences(of: "\n", with: " "), kind: section == "Résultats" ? "Texte type" : "", section: section,
                    icon: .symbol("text.quote", NSColor(Theme.accent)), preview: .text(s.text), actions: (direct ? [insert, copy] : [copy]) + [
            ItemAction(title: "Modifier…", symbol: "pencil", keepsOpen: true, learns: false) { [weak self] in self?.edit(s) },
            remove(s.id, "Supprimer le texte « \(s.name) » ?"),
        ])
    }

    func linkItem(_ l: QuickLink, _ query: String? = nil, section: String) -> Item {
        let q = query ?? "", waits = l.takesQuery && q.isEmpty
        return Item(id: l.id, title: q.isEmpty ? l.name : "\(l.name) : \(q)", subtitle: URL(string: l.address.replacingOccurrences(of: "{q}", with: ""))?.host() ?? l.address, kind: section == "Résultats" ? "Lien" : "", section: section,
                    icon: .symbol("link", NSColor(Theme.accent)), actions: [
            waits ? ItemAction(title: "Saisir la recherche", symbol: "magnifyingglass", keepsOpen: true) { [weak self] in
                guard let self else { return }
                self.screen = .search; self.filter = .all
                self.query = (self.library.shortcuts[l.id].map(\.alias).flatMap { $0.isEmpty ? nil : $0 } ?? l.name) + " "; self.show(); self.focusTick += 1
            } : ItemAction(title: "Ouvrir", symbol: "arrow.up.forward.square") { if let u = l.url(q) { NSWorkspace.shared.open(u) } },
            ItemAction(title: "Modifier…", symbol: "pencil", keepsOpen: true, learns: false) { [weak self] in self?.edit(l) },
            remove(l.id, "Supprimer le lien « \(l.name) » ?"),
        ])
    }

    private func remove(_ id: String, _ question: String) -> ItemAction {
        ItemAction(title: "Supprimer", symbol: "trash", keepsOpen: true, learns: false, confirm: question) { [weak self] in
            self?.updateLibrary { $0.remove(id) }; self?.show()
        }
    }

    /// Alias tapé en entier : l'élément passe en tête, avec la suite de la saisie pour un lien.
    func aliased(_ q: String) -> Item? {
        guard let (id, rest) = library.match(q) else { return nil }
        if let l = library.links.first(where: { $0.id == id }) { return rest.isEmpty || l.takesQuery ? linkItem(l, rest, section: "Alias") : nil }
        return rest.isEmpty ? item(id, section: "Alias") : nil
    }

    /// Ajoute à chaque élément son raccourci, son alias et l'action pour les changer.
    func dressed(_ items: [Item]) -> [Item] {
        let shortcuts = library.shortcuts
        return items.map { i in
            guard isBindable(i.id) else { return i }
            var i = i, title = i.title
            if let l = library.links.first(where: { $0.id == i.id }) { title = l.name }
            if let s = shortcuts[i.id] { i.keys = s.key?.label; i.alias = s.alias }
            let id = i.id
            i.actions.append(ItemAction(title: "Raccourci et alias…", symbol: "keyboard", keepsOpen: true, learns: false) { [weak self] in self?.editShortcut(id, title) })
            return i
        }
    }
    private func isBindable(_ id: String) -> Bool { !["calc", "ask", "web"].contains(id) && !["clip:", "session:", "agent:"].contains(where: id.hasPrefix) }

    // MARK: Lancement direct

    /// Raccourci global : même effet que de choisir l'élément dans la recherche.
    func launch(_ id: String) {
        guard let item = item(id, section: ""), let a = item.actions.first else {
            screen = .search; show(); notice = "« \(library.shortcuts[id]?.title ?? "Élément") » n'est pas disponible."; return
        }
        usage.record(id, query: "")
        if let text = a.confirm {
            screen = .search; query = ""; show()
            var c = a; c.title = text; confirming = c
            return
        }
        hide()
        a.run()
        // Les commandes sur la sélection ouvrent elles-mêmes la fenêtre, une fois le texte lu dans l'autre app.
        if a.keepsOpen, !id.hasPrefix("ai.sel.") { show() }
    }

    /// Texte type inséré dans l'app au premier plan ; sans autorisation, il est seulement copié.
    func insert(_ s: Snippet) {
        let text = s.expanded(clipboard: NSPasteboard.general.string(forType: .string))
        guard Desktop.trusted, let app = targetApp else {
            copyToClipboard(text); screen = .search; show()
            notice = "« \(s.name) » est copié : colle-le avec ⌘V."; return
        }
        paste(into: app, { $0.setString(text, forType: .string) }) { [weak self] why in
            copyToClipboard(text); self?.screen = .search; self?.show(); self?.notice = why + " Le texte est copié."
        }
    }

    // MARK: Formulaire

    private func open(_ e: Editor) {
        if let s = library.shortcuts[e.id] { e.alias = s.alias; e.key = s.key }
        editor = e; showActions = false; returnTo = screen == .settings ? .settings : .search; screen = .editor; show()
    }
    func edit(_ s: Snippet?) {
        let e = Editor(kind: .snippet, id: s?.id ?? Snippet(name: "", text: "").id, isNew: s == nil)
        e.name = s?.name ?? ""; e.body = s?.text ?? ""; open(e)
    }
    func edit(_ l: QuickLink?) {
        let e = Editor(kind: .link, id: l?.id ?? QuickLink(name: "", address: "").id, isNew: l == nil)
        e.name = l?.name ?? ""; e.body = l?.address ?? ""; open(e)
    }
    func editShortcut(_ id: String, _ title: String) {
        if let s = library.snippets.first(where: { $0.id == id }) { return edit(s) }
        if let l = library.links.first(where: { $0.id == id }) { return edit(l) }
        let e = Editor(kind: .shortcut, id: id, isNew: false); e.name = title; open(e)
    }
    func closeEditor() { stopRecordingShortcut(); editor = nil; screen = returnTo; focusTick += 1; refresh() }

    func recordShortcut() { editor?.recording = true; editor?.problem = nil; _ = applyHotKey(nil); _ = applyShortcuts([:]) }
    func stopRecordingShortcut() {
        guard editor?.recording == true else { return }
        editor?.recording = false
        _ = applyHotKey(hotKey); failedKeys = applyShortcuts(library.shortcuts.compactMapValues(\.key))
    }
    func record(_ k: HotKey) {
        guard let e = editor else { return }
        stopRecordingShortcut()
        if !k.isSafe { e.problem = "\(k.label) manquerait aux autres apps : utilise au moins deux touches parmi ⌃ ⌥ ⌘, ou une touche F1 à F12." }
        else if k.code == hotKey.code, k.modifiers == hotKey.modifiers { e.problem = "\(k.label) ouvre déjà Lucarne." }
        else if k.usedBySystem { e.problem = "\(k.label) est utilisé par macOS." }
        else if let c = library.conflict(Shortcut(title: "", key: k.key), for: e.id) { e.problem = c }
        else { e.key = k.key; e.problem = nil }
    }

    func saveEditor() {
        guard let e = editor, !e.recording else { return }
        let name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = Shortcut(title: name, alias: e.alias.trimmingCharacters(in: .whitespaces), key: e.key)
        if name.isEmpty { e.problem = "Donne-lui un nom."; return }
        if let c = library.conflict(s, for: e.id) { e.problem = c; return }
        var address = ""
        switch e.kind {
        case .snippet: if e.body.isEmpty { e.problem = "Le texte est vide."; return }
        case .link:
            guard let a = QuickLink.clean(e.body) else { e.problem = "Cette adresse n'est pas valable."; return }
            address = a
        case .shortcut: break
        }
        updateLibrary { l in
            switch e.kind {
            case .snippet:
                let new = Snippet(id: e.id, name: name, text: e.body)
                if let i = l.snippets.firstIndex(where: { $0.id == e.id }) { l.snippets[i] = new } else { l.snippets.append(new) }
            case .link:
                let new = QuickLink(id: e.id, name: name, address: address)
                if let i = l.links.firstIndex(where: { $0.id == e.id }) { l.links[i] = new } else { l.links.append(new) }
            case .shortcut: break
            }
            l.shortcuts[e.id] = s.alias.isEmpty && s.key == nil ? nil : s
        }
        // macOS peut refuser une combinaison déjà prise par une autre app.
        if let k = e.key, failedKeys.contains(e.id) {
            updateLibrary { $0.shortcuts[e.id]?.key = nil; if s.alias.isEmpty { $0.shortcuts[e.id] = nil } }
            e.key = nil; e.problem = "\(k.label) est déjà pris par une autre app. Le reste est enregistré."; return
        }
        closeEditor()
    }

    // MARK: Fenêtres

    static let windowKeys: [(WindowLayout, Int, String)] = [(.leftHalf, kVK_LeftArrow, "←"), (.rightHalf, kVK_RightArrow, "→"), (.topHalf, kVK_UpArrow, "↑"), (.bottomHalf, kVK_DownArrow, "↓"), (.maximize, kVK_Return, "↩")]
    var missingWindowKeys: Bool { Self.windowKeys.contains { library.shortcuts["win." + $0.0.rawValue]?.key == nil } }
    /// ⌃⌥ et les flèches, sans toucher aux raccourcis déjà choisis. Renvoie ce qui n'a pas pu l'être.
    func addWindowKeys() -> String? {
        var skipped: [String] = []
        updateLibrary { l in
            for (layout, code, symbol) in Self.windowKeys {
                let id = "win." + layout.rawValue, k = HotKey(code: code, modifiers: controlKey | optionKey, label: "⌃⌥ " + symbol)
                guard l.shortcuts[id]?.key == nil else { continue }
                var s = l.shortcuts[id] ?? Shortcut(title: "Fenêtre : " + layout.title.prefix(1).lowercased() + layout.title.dropFirst())
                s.key = k.key
                if k.usedBySystem || k == hotKey || l.conflict(s, for: id) != nil { skipped.append(k.label) } else { l.shortcuts[id] = s }
            }
        }
        for id in failedKeys where id.hasPrefix("win.") { if let k = library.shortcuts[id]?.key { skipped.append(k.label) }; updateLibrary { $0.shortcuts[id] = nil } }
        return skipped.isEmpty ? nil : "Déjà pris ailleurs : " + skipped.joined(separator: ", ") + "."
    }
}
