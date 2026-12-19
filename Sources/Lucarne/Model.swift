import AppKit
import LucarneCore
import Observation
import SwiftUI

@Observable final class Model {
    enum Screen { case search, chat, settings, editor }
    var screen = Screen.search
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            notice = nil
            if let (f, rest) = SearchFilter.parse(query) { filter = f; query = rest } else { refresh() }
        }
    }
    var filter = SearchFilter.all { didSet { if filter != oldValue { refresh() } } }
    /// Message affiché en bas de la recherche, par exemple quand une commande n'a pas pu agir.
    var notice: String?
    var source: SelectionSource?
    @ObservationIgnored var lastApp: NSRunningApplication?
    @ObservationIgnored var previousFrame: (window: AXUIElement, frame: CGRect)?
    @ObservationIgnored var show: () -> Void = {}
    @ObservationIgnored var pickFolder: (_ message: String, _ start: String?, _ done: @escaping (String) -> Void) -> Void = { _, _, _ in }
    var items: [Item] = []
    var selected: String?
    var showActions = false
    var actionIndex = 0
    var confirming: ItemAction?
    var focusTick = 0
    var fileCount = 0
    /// Conversation de la fenêtre principale. Un agent lancé la quitte pour sa propre fenêtre.
    private(set) var chat = Chat()
    private(set) var agents: [Chat] = []
    var dropping = false
    @ObservationIgnored var openAgent: (Chat) -> Void = { _ in }
    @ObservationIgnored var focusAgent: (Chat) -> Void = { _ in }
    @ObservationIgnored var attention: (Chat) -> Void = { _ in }
    @ObservationIgnored var chooseDirectory: () -> Void = {}
    var statuses: [AIProvider: AIProvider.Status] = [:]
    /// Connu dès le démarrage, sans attendre l'état de connexion. `nil` tant que la recherche n'est pas finie.
    var installed: Set<AIProvider>?
    var versions: [AIProvider: String] = [:]
    var settingsTab = SettingsTab.general
    /// Aperçu de l'élément choisi, à droite de la liste.
    var preview = false
    var editor: Editor?
    @ObservationIgnored var returnTo = Screen.search
    @ObservationIgnored let store = LibraryStore(url: supportDirectory.appendingPathComponent("library.json"))
    var libraryTick = 0
    /// Éléments dont macOS a refusé le raccourci.
    @ObservationIgnored var failedKeys: Set<String> = []
    @ObservationIgnored var applyShortcuts: ([String: Shortcut.Key]) -> Set<String> = { _ in [] }
    var hotKey = HotKey.saved
    var hotKeyProblem: String?
    var recording = false
    /// Spotlight coupé par Lucarne ; `spotlightBusy` pendant la demande à macOS.
    var spotlightOff = Spotlight.isOff
    var spotlightBusy = false
    var spotlightProblem: String?
    @ObservationIgnored var applyHotKey: (HotKey?) -> Bool = { _ in true }

    @ObservationIgnored private(set) var files = FileIndex(roots: SearchFolders.current)
    @ObservationIgnored let usage = UsageStore(url: supportDirectory.appendingPathComponent("usage.json"))
    @ObservationIgnored let sessions = ClaudeSessions()
    @ObservationIgnored let clipboard = ClipboardHistory()
    @ObservationIgnored private let content = ContentSearch()
    @ObservationIgnored private var apps: [AppEntry] = []
    @ObservationIgnored private var recent: [ClaudeSession] = []
    @ObservationIgnored private let queue = DispatchQueue(label: "lucarne.search", qos: .userInteractive)
    @ObservationIgnored private let generation = Generation()
    @ObservationIgnored private var contentWork: DispatchWorkItem?
    @ObservationIgnored var hide: () -> Void = {}

    final class Generation: @unchecked Sendable {
        private let lock = NSLock(); private var v = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; v += 1; return v }
        var value: Int { lock.lock(); defer { lock.unlock() }; return v }
    }

    func start() {
        watch(chat)
        clipboard.apply()
        trackApps()
        if hotKey == .commandSpace, !hotKey.usedBySystem { Spotlight.guardShortcut(true) }
        failedKeys = applyShortcuts(store.library.shortcuts.compactMapValues(\.key))
        startIndex()
        reloadSources()
        findProviders()
    }

    private func startIndex() {
        let index = files
        index.start { [weak self, weak index] in
            DispatchQueue.main.async {
                guard let self, self.files === index else { return }
                self.fileCount = self.files.count
                if !self.query.isEmpty || self.filter.fileKind != .any, self.selected == self.items.first?.id { self.refresh() }
            }
        }
    }

    /// Après un changement de dossiers : nouvel index, l'ancien est libéré une fois les recherches en cours terminées.
    func rebuildIndex() {
        let old = files
        old.stop()
        files = FileIndex(roots: SearchFolders.current)
        fileCount = 0
        startIndex()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { withExtendedLifetime(old) {} }
    }

    private func findProviders() {
        DispatchQueue.global(qos: .utility).async {
            let found = Set(AIProvider.allCases.filter { $0.executable != nil })
            DispatchQueue.main.async {
                self.installed = found
                // Premier lancement sans Claude Code : on prend ce qui est installé.
                if UserDefaults.standard.string(forKey: "provider") == nil, self.chat.isEmpty, !found.contains(self.chat.provider),
                   let p = AIProvider.allCases.first(where: found.contains) { self.chat.use(p, remember: false) }
                self.refresh()
            }
        }
    }

    /// À chaque ouverture : apps et sessions ont pu changer.
    func reloadSources() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let a = AppScanner.scan(), s = sessions.recent()
            DispatchQueue.main.async { self.apps = a; self.recent = s; self.fileCount = self.files.count; self.refresh(keepConfirmation: true) }
        }
    }

    // MARK: Recherche

    func refresh(keepConfirmation: Bool = false) {
        let g = generation.next(), q = query.trimmingCharacters(in: .whitespaces)
        showActions = false; if !keepConfirmation { confirming = nil }
        contentWork?.cancel(); content.cancel()
        let index = files, apps = apps, recent = recent, clips = clipboard.entries, filter = filter, kind = filter.fileKind, hidden = HiddenItems.all
        queue.async { [self] in
            guard generation.value == g else { return }
            let hits = kind.map { k -> [FileHit] in
                let limit = filter == .all ? 25 : 60
                if hidden.isEmpty { return index.search(q, limit: limit, kind: k) }
                return Array(index.search(q, limit: 2000, kind: k).filter { h in !hidden.contains { SearchFolders.contains($0, h.path) } }.prefix(limit))
            } ?? []
            guard generation.value == g else { return }
            DispatchQueue.main.async {
                guard self.generation.value == g else { return }
                let old = self.selected
                self.items = self.dressed(filter != .all ? self.filtered(filter, q, apps, recent, clips, hits) : q.isEmpty ? self.home(apps, recent) : self.results(q, apps, recent, clips, hits))
                self.selected = keepConfirmation && self.items.contains { $0.id == old } ? old : self.items.first?.id
            }
        }
        guard q.count >= 4, SearchFolders.searchesContent, filter == .all || filter == .documents else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.content.run(q) { paths in
                guard let self, self.generation.value == g else { return }
                let known = Set(self.items.map(\.id))
                let found = paths.filter { p in !known.contains("file:" + p) && !hidden.contains { SearchFolders.contains($0, p) } }
                let documents = found.filter { FileKind(fileName: ($0 as NSString).lastPathComponent) == .document }
                // Dans « Tout », les documents d'abord ; le code ne complète que s'ils sont rares.
                let kept = filter == .all ? documents.prefix(5) + found.filter { !documents.contains($0) }.prefix(max(0, 3 - documents.count)) : documents.prefix(20)
                let new = self.dressed(kept.map { self.fileItem($0, section: "Dans le contenu") })
                let at = self.items.firstIndex { $0.section == "Aller plus loin" } ?? self.items.count
                self.items.insert(contentsOf: new, at: at)
                if self.selected == nil { self.selected = self.items.first?.id }
            }
        }
        contentWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    /// Retrouve un élément par son identifiant : suggestions, alias et raccourcis globaux.
    func item(_ id: String, section: String) -> Item? {
        if id.hasPrefix("app:") {
            let p = String(id.dropFirst(4))
            // La liste des apps peut ne pas être prête juste après le démarrage.
            let a = apps.first { $0.path == p } ?? (FileManager.default.fileExists(atPath: p) ? AppEntry(path: p, name: ((p as NSString).lastPathComponent as NSString).deletingPathExtension, keys: []) : nil)
            return a.map { appItem($0, section: section) }
        }
        if id.hasPrefix("file:") { let p = String(id.dropFirst(5)); return FileManager.default.fileExists(atPath: p) ? fileItem(p, section: section) : nil }
        if let s = library.snippets.first(where: { $0.id == id }) { return snippetItem(s, section: section) }
        if let l = library.links.first(where: { $0.id == id }) { return linkItem(l, section: section) }
        return commands.first { $0.id == id }.map { commandItem($0, section: section) }
    }

    private func home(_ apps: [AppEntry], _ recent: [ClaudeSession]) -> [Item] {
        var out: [Item] = []
        for id in usage.top(30) where out.count < 6 {
            if id.hasPrefix("file:"), HiddenItems.all.contains(where: { SearchFolders.contains($0, String(id.dropFirst(5))) }) { continue }
            if let i = item(id, section: "Suggestions") { out.append(i) }
        }
        if out.isEmpty { out = apps.filter { ["Safari", "Mail", "Calendar", "Notes", "System Settings"].contains((($0.path as NSString).lastPathComponent as NSString).deletingPathExtension) }.map { appItem($0, section: "Suggestions") } }
        out.append(webItem("", section: "Suggestions"))
        out = agents.map(agentItem) + out
        out += recent.prefix(5).map { sessionItem($0) }
        out += commands.filter { ["ai.chat", "ai.agent", "settings"].contains($0.id) || $0.id.hasPrefix("ai.sel.") }.map { commandItem($0, section: $0.id == "settings" ? "Lucarne" : chat.provider.name) }
        return out
    }

    private func results(_ q: String, _ apps: [AppEntry], _ recent: [ClaudeSession], _ clips: [Clip], _ hits: [FileHit]) -> [Item] {
        var main: [Item] = []
        for a in apps {
            let s = Fuzzy.score(query: q, names: a.keys)
            if s > 0 { var i = appItem(a, section: "Résultats"); i.score = s + 150 + usage.bonus(i.id, query: q); main.append(i) }
        }
        for c in commands {
            let s = Fuzzy.score(query: q, names: [c.title, c.keywords])
            if s >= 450 { var i = commandItem(c, section: "Résultats"); i.score = s + 60 + usage.bonus(i.id, query: q); main.append(i) }
        }
        // Un vrai résultat existe : les correspondances approximatives ne feraient que distraire.
        let best = max(hits.first?.score ?? 0, main.map(\.score).max() ?? 0)
        for s in library.snippets { let n = Fuzzy.score(query: q, names: [s.name]); if n >= 450 { var i = snippetItem(s, section: "Résultats"); i.score = n + 80 + usage.bonus(i.id, query: q); main.append(i) } }
        for l in library.links { let n = Fuzzy.score(query: q, names: [l.name]); if n >= 450 { var i = linkItem(l, section: "Résultats"); i.score = n + 80 + usage.bonus(i.id, query: q); main.append(i) } }
        for h in hits where best < 800 || h.score >= 500 || usage.bonus("file:" + h.path, query: q) > 0 { var i = fileItem(h.path, section: "Résultats"); i.score = h.score + usage.bonus(i.id, query: q); main.append(i) }
        main.sort { $0.score > $1.score }
        let alias = aliased(q)
        if let alias { main.removeAll { $0.id == alias.id } }

        let talk = recent.map { ($0, Fuzzy.score(query: q, names: [$0.title, ($0.directory as NSString).lastPathComponent])) }
            .filter { $0.1 >= 500 }.sorted { $0.1 > $1.1 }.prefix(4).map { sessionItem($0.0) }
        let pasted = clips.filter { Fuzzy.score(query: q, names: [String($0.names.prefix(2000))]) >= 500 }.prefix(4).map(clipItem)

        var out: [Item] = []
        if let v = Calculator.answer(q) {
            out.append(Item(id: "calc", title: v, subtitle: q, kind: "Calcul", section: "Calcul", icon: .symbol("equal", NSColor(Theme.accent)),
                            actions: [ItemAction(title: "Copier le résultat", symbol: "doc.on.doc") { copyToClipboard(v) }]))
        }
        let ask = Item(id: "ask", title: hasAI ? "Demander à \(chat.provider.name)" : "Choisir une IA pour répondre", subtitle: q, kind: "⇥", section: "Aller plus loin", icon: .symbol("sparkles", NSColor(Theme.accent)), actions: [
            ItemAction(title: hasAI ? "Poser la question" : "Ouvrir les réglages", symbol: "sparkles", keepsOpen: true) { [weak self] in self?.ask(q) },
        ] + (hasAI ? [
            ItemAction(title: "Poser sur le texte sélectionné", symbol: "text.cursor", keepsOpen: true) { [weak self] in self?.askAboutSelection(q, replace: true) },
        ] : []) + (hasAI && chat.provider.supportsAgent ? [
            ItemAction(title: "Confier à un agent…", symbol: "wand.and.stars", keepsOpen: true) { [weak self] in self?.agent(draft: q) },
        ] : []))
        if let alias { out.append(alias) }
        if looksLikeQuestion(q) { out.append(ask) }
        out += agents.filter { Fuzzy.score(query: q, names: [$0.title, ($0.directory as NSString).lastPathComponent, "agent"]) >= 500 }.map(agentItem)
        out += main.prefix(14) + talk + pasted
        if !looksLikeQuestion(q) { out.append(ask) }
        out.append(webItem(q))
        return out
    }

    /// Un seul type de résultats. Sans texte : tout parcourir, le plus utile ou le plus récent d'abord.
    private func filtered(_ f: SearchFilter, _ q: String, _ apps: [AppEntry], _ recent: [ClaudeSession], _ clips: [Clip], _ hits: [FileHit]) -> [Item] {
        func rank<T>(_ list: [T], _ names: (T) -> [String], min: Int = 1, _ make: (T) -> Item) -> [Item] {
            list.compactMap { x -> Item? in
                let s = q.isEmpty ? 0 : Fuzzy.score(query: q, names: names(x))
                guard q.isEmpty || s >= min else { return nil }
                var i = make(x); i.score = s + usage.bonus(i.id, query: q); return i
            }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        switch f {
        case .all: return []
        case .web: return q.isEmpty ? [] : [webItem(q, section: "Web")]
        case .apps: return rank(apps, \.keys) { appItem($0, section: "Apps") }
        case .commands:
            return rank(library.snippets, { [$0.name] }, min: 300) { snippetItem($0, section: "Textes types") } + rank(library.links, { [$0.name] }, min: 300) { linkItem($0, section: "Liens rapides") }
                + rank(commands, { [$0.title, $0.keywords] }, min: 300) { commandItem($0, section: "Commandes") }
        case .documents, .images, .folders:
            return hits.map { h in
                var i = fileItem(h.path, section: q.isEmpty ? "Modifiés récemment" : f.title)
                i.score = h.score + (q.isEmpty ? 0 : usage.bonus(i.id, query: q)); return i
            }.enumerated().sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }.map(\.element)
        case .conversations:
            return (q.isEmpty ? agents.map(agentItem) : []) + recent.filter { q.isEmpty || Fuzzy.score(query: q, names: [$0.title, ($0.directory as NSString).lastPathComponent]) >= 300 }.map(sessionItem)
        case .clipboard:
            guard clipboard.enabled else { return commands.filter { $0.id == "clip.toggle" }.map { commandItem($0, section: "Presse-papiers") } }
            return clips.filter { q.isEmpty || Fuzzy.score(query: q, names: [String($0.names.prefix(2000))]) >= 300 }.map(clipItem)
        }
    }

    private func looksLikeQuestion(_ q: String) -> Bool {
        let w = q.lowercased().split(separator: " ")
        let starts: Set<Substring> = ["comment", "pourquoi", "explique", "résume", "traduis", "écris", "rédige", "quel", "quelle", "quels", "quelles", "combien", "how", "why", "what"]
        return (q.hasSuffix("?") && w.count >= 2) || w.count >= 6 || (w.count >= 3 && starts.contains(w[0]))
    }

    // MARK: Éléments

    /// Toujours le dernier élément de « Tout ». Sans texte, passe au filtre Web au lieu d'ouvrir le navigateur.
    private func webItem(_ q: String, section: String = "Aller plus loin") -> Item {
        let engine = WebEngine.current
        let action = q.isEmpty
            ? ItemAction(title: "Saisir une recherche", symbol: "globe", keepsOpen: true) { [weak self] in self?.filter = .web }
            : ItemAction(title: "Ouvrir dans le navigateur", symbol: "globe") { if let u = engine.url(q) { NSWorkspace.shared.open(u) } }
        return Item(id: "web", title: "Rechercher sur le Web", subtitle: q, kind: engine.rawValue, section: section, icon: .symbol("globe", .systemGray), actions: [action])
    }

    private func appItem(_ a: AppEntry, section: String) -> Item {
        let url = URL(fileURLWithPath: a.path)
        var actions = [
            ItemAction(title: "Ouvrir", symbol: "arrow.up.forward.app") { NSWorkspace.shared.openApplication(at: url, configuration: .init()) },
            ItemAction(title: "Afficher dans le Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
        ]
        let running = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path }
        if let running { actions.append(ItemAction(title: "Quitter \(a.name)", symbol: "xmark.circle") { running.terminate() }) }
        return Item(id: "app:" + a.path, title: a.name, kind: running == nil ? "" : "Ouverte", section: section, icon: .file(a.path), actions: actions)
    }

    private func fileItem(_ path: String, section: String) -> Item {
        let url = URL(fileURLWithPath: path)
        var d: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &d)
        let folder = d.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)
        var actions = [
            ItemAction(title: "Ouvrir", symbol: "arrow.up.forward.square") { NSWorkspace.shared.open(url) },
            ItemAction(title: "Afficher dans le Finder", symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) },
        ]
        if folder {
            if hasAI, chat.provider.supportsAgent {
                let p = chat.provider
                actions.append(ItemAction(title: "Lancer un agent \(p.name) ici", symbol: "wand.and.stars", keepsOpen: true) { [weak self] in self?.agent(directory: path) })
                actions.append(ItemAction(title: "Ouvrir \(p.name) dans le terminal", symbol: "terminal") { Terminal.run(p, [], directory: path) })
            }
        } else if hasAI {
            actions.append(ItemAction(title: "Interroger \(chat.provider.name) sur ce fichier", symbol: "sparkles", keepsOpen: true) { [weak self] in self?.attach(path) })
        }
        actions.append(ItemAction(title: "Copier le chemin", symbol: "doc.on.doc") { copyToClipboard(path) })
        let parent = url.deletingLastPathComponent().path
        func conceal(_ title: String, _ p: String) -> ItemAction {
            ItemAction(title: title, symbol: "eye.slash", keepsOpen: true, learns: false) { [weak self] in HiddenItems.add(p); self?.refresh() }
        }
        actions.append(conceal(folder ? "Masquer ce dossier des résultats" : "Masquer des résultats", path))
        // Jamais un dossier entier de la recherche par mégarde : pour cela, il y a les réglages.
        if !folder, !SearchFolders.current.contains(parent) { actions.append(conceal("Masquer tout « \((parent as NSString).lastPathComponent) »", parent)) }
        return Item(id: "file:" + path, title: url.lastPathComponent, subtitle: abbreviate(url.deletingLastPathComponent().path),
                    kind: folder ? "Dossier" : "", section: section, icon: .file(path), preview: .file(path), actions: actions)
    }

    private func agentItem(_ c: Chat) -> Item {
        Item(id: "agent:\(ObjectIdentifier(c).hashValue)", title: c.title, subtitle: abbreviate(c.directory), kind: c.state, section: "Agents ouverts",
             icon: .symbol(c.pending.isEmpty ? "wand.and.stars" : "hand.raised.fill", NSColor(c.pending.isEmpty ? Theme.accent : Theme.warning)), actions: [
            ItemAction(title: "Afficher sa fenêtre", symbol: "macwindow") { [weak self] in self?.focusAgent(c) },
            ItemAction(title: "Afficher son dossier dans le Finder", symbol: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: c.directory)) },
        ])
    }

    private func sessionItem(_ s: ClaudeSession) -> Item {
        let question = s.directory == Chat.neutralDirectory
        return Item(id: "session:" + s.id, title: s.title, kind: (question ? "Question" : (s.directory as NSString).lastPathComponent) + " · " + s.modified.formatted(.relative(presentation: .named)), section: "Conversations Claude", icon: .symbol("bubble.left.and.text.bubble.right", NSColor(Theme.accent)), actions: [
            ItemAction(title: "Reprendre ici", symbol: "bubble.left", keepsOpen: true) { [weak self] in
                self?.chat.resume(s); self?.openChat()
            },
            ItemAction(title: "Reprendre dans le terminal", symbol: "terminal") { Terminal.claude(directory: s.directory, resume: s.id) },
        ])
    }

    private func clipItem(_ c: Clip) -> Item {
        let app = Desktop.trusted ? targetApp : nil
        var actions = [ItemAction(title: "Copier à nouveau", symbol: "doc.on.doc") { c.copy() }]
        if let app {
            actions.insert(ItemAction(title: "Coller dans \(app.localizedName ?? "l'app")", symbol: "doc.on.clipboard") { [weak self] in
                self?.paste(into: app, { item in
                    switch c.content { case .text(let s): item.setString(s, forType: .string); case .image(let d, let t, _, _, _): item.setData(d, forType: t) }
                }) { why in c.copy(); self?.screen = .search; self?.show(); self?.notice = why + " C'est copié : colle avec ⌘V." }
            }, at: 0)
        }
        let forget = ItemAction(title: "Retirer de l'historique", symbol: "trash", keepsOpen: true) { [weak self] in self?.clipboard.remove(c.id); self?.refresh() }
        let when = c.date.formatted(.relative(presentation: .named))
        switch c.content {
        case .text(let s):
            return Item(id: c.id, title: String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)).replacingOccurrences(of: "\n", with: " "), kind: when, section: "Presse-papiers",
                        icon: .symbol("doc.on.clipboard", .systemGray), preview: .text(s), actions: actions + [forget])
        case .image(let d, let t, let thumb, let w, let h):
            let note = "\(w) × \(h) · \(bytes(d.count))"
            let save = ItemAction(title: "Enregistrer dans Téléchargements", symbol: "square.and.arrow.down") { [weak self] in
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'à' HH.mm.ss"
                let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Image copiée \(f.string(from: c.date)).\(t == .png ? "png" : "tiff")")
                do {
                    if !FileManager.default.fileExists(atPath: u.path) { try d.write(to: u, options: .withoutOverwriting) }
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                } catch { self?.screen = .search; self?.show(); self?.notice = "Enregistrement impossible : \(error.localizedDescription)" }
            }
            return Item(id: c.id, title: "Image", subtitle: note, kind: when, section: "Presse-papiers", icon: .image(thumb), preview: .image(thumb, note), actions: actions + [save, forget])
        }
    }

    private func commandItem(_ c: Command, section: String) -> Item {
        Item(id: c.id, title: c.title, kind: section == "Résultats" ? "Commande" : "", section: section, icon: .symbol(c.symbol, c.id.hasPrefix("ai.") ? NSColor(Theme.accent) : .systemGray),
             actions: [ItemAction(title: "Exécuter", symbol: "return", keepsOpen: c.keepsOpen, confirm: c.confirm, run: c.run)])
    }

    private var commands: [Command] {
        func onClipboard(_ id: String, _ title: String, _ symbol: String, _ instruction: String) -> Command {
            Command(id: "ai." + id, title: title, symbol: symbol, keywords: "claude ia presse-papiers " + id, keepsOpen: true) { [weak self] in
                guard let self else { return }
                guard let t = NSPasteboard.general.string(forType: .string), !t.isEmpty else {
                    self.chat.reset(); self.openChat()
                    self.chat.messages.append(Message(role: .error, text: "Le presse-papiers ne contient pas de texte."))
                    return
                }
                self.ask(instruction + "\n\n" + t)
            }
        }
        let settings = Command(id: "settings", title: "Réglages de Lucarne", symbol: "gearshape", keywords: "preferences raccourci ia codex claude ollama configuration", keepsOpen: true) { [weak self] in self?.openSettings() }
        var c = !hasAI ? [settings] : [
            Command(id: "ai.chat", title: "Nouvelle conversation", symbol: "sparkles", keywords: "claude codex ia chat question", keepsOpen: true) { [weak self] in
                self?.chat.reset(); self?.openChat()
            },
            Command(id: "ai.agent", title: "Nouvel agent…", symbol: "wand.and.stars", keywords: "claude codex ia agent projet", keepsOpen: true) { [weak self] in self?.agent() },
            onClipboard("resumer", "Résumer le texte copié", "text.alignleft", "Résume ce texte en français, en quelques points :"),
            onClipboard("corriger", "Corriger le texte copié", "checkmark.circle", "Corrige l'orthographe et la grammaire. Réponds uniquement avec le texte corrigé, dans sa langue d'origine :"),
            onClipboard("traduire", "Traduire le texte copié", "character.bubble", "Traduis en français, ou en anglais si le texte est déjà en français. Réponds uniquement avec la traduction :"),
        ]
        if hasAI {
            c.insert(contentsOf: selectionCommands, at: 2)
            if !chat.provider.supportsAgent { c.removeAll { $0.id == "ai.agent" } }
            c.append(settings)
        }
        c.append(Command(id: "new.snippet", title: "Nouveau texte type…", symbol: "text.quote", keywords: "snippet signature modele", keepsOpen: true) { [weak self] in self?.edit(nil as Snippet?) })
        c.append(Command(id: "new.link", title: "Nouveau lien rapide…", symbol: "link", keywords: "quicklink url site", keepsOpen: true) { [weak self] in self?.edit(nil as QuickLink?) })
        c += windowCommands + Command.system
        let on = clipboard.enabled
        c.append(Command(id: "clip.toggle", title: on ? "Désactiver l'historique du presse-papiers" : "Activer l'historique du presse-papiers",
                         symbol: "doc.on.clipboard", keywords: "clipboard copier coller") { [weak self] in self?.clipboard.enabled = !on })
        c.append(Command(id: "usage.clear", title: "Effacer l'apprentissage des habitudes", symbol: "eraser", keywords: "confidentialite reset",
                         confirm: "Oublier toutes tes habitudes de recherche ?") { [weak self] in self?.usage.clear() })
        return c
    }

    // MARK: Claude

    var hasAI: Bool { installed?.contains(chat.provider) ?? true }
    func openSettings() { screen = .settings }

    func use(_ p: AIProvider) { source = nil; chat.use(p) }

    func refreshProviders() {
        for p in AIProvider.allCases {
            DispatchQueue.global(qos: .userInitiated).async {
                let s = p.status(), v = s == .missing ? nil : p.version()
                DispatchQueue.main.async {
                    self.statuses[p] = s; self.versions[p] = v
                    if case .ready = s { AICatalog.shared.load(p) }
                    if s == .missing { self.installed?.remove(p) } else { self.installed?.insert(p) }
                }
            }
        }
    }

    // Pendant l'enregistrement, le raccourci actuel est suspendu pour pouvoir être retapé.
    func record() { recording = true; _ = applyHotKey(nil) }
    func stopRecording() { if recording { recording = false; set(hotKey) } }
    /// Un nouveau raccourci ne remplace l'ancien que s'il fonctionnera : sinon Lucarne ne s'ouvrirait plus.
    func set(_ k: HotKey) {
        recording = false
        if k != hotKey, k.usedBySystem {
            _ = applyHotKey(hotKey)
            hotKeyProblem = "\(k.label) est utilisé par macOS. \(hotKey.label) reste actif."
            return
        }
        guard applyHotKey(k) else {
            _ = applyHotKey(hotKey)
            hotKeyProblem = "\(k.label) est déjà pris par une autre app. \(hotKey.label) reste actif."
            return
        }
        hotKey = k; HotKey.saved = k
        hotKeyProblem = k.usedBySystem ? "macOS a repris \(k.label) : choisis un autre raccourci." : nil
    }

    /// La fenêtre a perdu le clavier pendant l'enregistrement, souvent parce que macOS a pris la combinaison.
    func recordingInterrupted() {
        guard recording else { return }
        stopRecording()
        hotKeyProblem = "macOS a intercepté la combinaison. \(hotKey.label) reste actif."
    }

    func replaceSpotlight() {
        SpotlightShortcut.set(enabled: false)
        set(.commandSpace)
        // Échec : on remet Spotlight comme avant plutôt que de laisser ⌘ Espace sans effet.
        if hotKey != .commandSpace { SpotlightShortcut.set(enabled: true) }
        Spotlight.guardShortcut(hotKey == .commandSpace)
    }

    func giveBackToSpotlight() {
        set(.standard)
        guard hotKey == .standard else { return }
        returnShortcut()
        if spotlightOff { enableSpotlight() }
    }
    private func returnShortcut() { SpotlightShortcut.set(enabled: true); Spotlight.guardShortcut(false) }

    /// Coupe l'index de Spotlight, après lui avoir pris ⌘ Espace : il n'ouvrirait plus qu'une recherche vide.
    func disableSpotlight() {
        guard !spotlightBusy else { return }
        let before = hotKey
        if before != .commandSpace { replaceSpotlight() }
        guard hotKey == .commandSpace else { return }
        spotlightBusy = true; spotlightProblem = nil
        Spotlight.disable { [self] r in
            finishSpotlight(r, "Spotlight n'a pas pu être désactivé.")
            if r != .done, before != .commandSpace { set(before); if hotKey == before { returnShortcut() } }
        }
    }

    func enableSpotlight() {
        guard !spotlightBusy else { return }
        spotlightBusy = true; spotlightProblem = nil
        if hotKey != .commandSpace { returnShortcut() }
        Spotlight.enable { [self] r in finishSpotlight(r, "Spotlight n'a pas pu être réactivé.") }
    }

    private func finishSpotlight(_ r: Spotlight.Outcome, _ problem: String) {
        spotlightBusy = false; spotlightOff = Spotlight.isOff
        if r == .failed { spotlightProblem = problem }
        if screen == .settings { show() }   // la demande de mot de passe a masqué la fenêtre
    }

    /// Tout ce qui peut être recalculé. Habitudes, raccourcis, réglages et conversations n'en font pas partie.
    func clearCache() {
        Icons.clear(); DiffCache.clear(); sessions.clearCache(); AICatalog.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        for id in ["local.lucarne.app", "local.lucarne"] {   // l'ancien nom aussi
            for d in ["Caches", "WebKit", "HTTPStorages"] { try? FileManager.default.removeItem(at: library.appendingPathComponent(d + "/" + id)) }
        }
        rebuildIndex(); reloadSources(); refreshProviders()
    }

    func openChat() { if hasAI { AICatalog.shared.load(chat.provider) }; screen = .chat; source = nil; chat.draft = ""; focusTick += 1 }
    func ask(_ q: String) { guard hasAI else { return openSettings() }; chat.reset(); openChat(); chat.send(q) }
    func attach(_ path: String) { chat.reset(); chat.attachments = [path]; openChat() }

    /// Le brouillon n'est pas envoyé : l'utilisateur choisit d'abord le dossier.
    func agent(directory: String? = nil, draft: String = "") {
        chat.reset(mode: .agent, directory: directory ?? UserDefaults.standard.string(forKey: "agentDirectory"))
        openChat()
        chat.draft = draft
    }

    func send(_ c: Chat) {
        let text = c.draft
        if runNative(text, c) { return }
        guard !c.busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        c.draft = ""
        if c === chat, c.mode == .agent { detach() }
        c.send(text)
    }

    /// Un agent peut travailler longtemps : il passe dans sa fenêtre, et Lucarne repart à neuf.
    func detach() {
        let c = chat, next = Chat()
        if UserDefaults.standard.string(forKey: "provider") == nil { next.use(c.provider, remember: false) }
        watch(next)
        agents.append(c); chat = next
        source = nil; screen = .search; query = ""; filter = .all
        hide()
        openAgent(c)
    }

    func closeAgent(_ c: Chat) { c.stop(); agents.removeAll { $0 === c }; attention(c); refresh() }
    private func watch(_ c: Chat) { c.needsAttention = { [weak self, weak c] in if let c { self?.attention(c) } } }

    /// Dossier : l'agent y travaillera. Fichiers : joints au message.
    func drop(_ paths: [String], on c: Chat) {
        guard !paths.isEmpty, ![.settings, .editor].contains(screen) || c !== chat else { return }
        let folders = paths.filter(isFolder), files = paths.filter { !isFolder($0) }
        if c !== chat {   // agent déjà lancé : son dossier ne change plus
            c.attachments += files
            if !folders.isEmpty { c.draft += (c.draft.isEmpty ? "" : " ") + folders.joined(separator: " ") }
            return
        }
        guard hasAI else { return openSettings() }
        if let f = folders.first {
            guard c.provider.supportsAgent else { screen = .search; notice = "\(c.provider.name) ne sait pas travailler dans un dossier."; return }
            if screen == .chat, !c.busy { setDirectory(f) } else { agent(directory: f, draft: query.trimmingCharacters(in: .whitespaces)) }
        } else if screen != .chat {
            let q = query.trimmingCharacters(in: .whitespaces)
            c.reset(); openChat(); c.draft = q
        }
        chat.attachments += files
        focusTick += 1
    }

    func setDirectory(_ path: String) {
        UserDefaults.standard.set(path, forKey: "agentDirectory")
        chat.reconfigure { chat.mode = .agent; chat.directory = path }
    }

    func back() { stopRecording(); screen = .search; focusTick += 1; reloadSources() }

    // MARK: Actions

    var current: Item? { items.first { $0.id == selected } }

    func move(_ d: Int) {
        if showActions {
            let n = current?.actions.count ?? 0
            if n > 0 { actionIndex = (actionIndex + d + n) % n }
            return
        }
        guard !items.isEmpty else { return }
        let i = items.firstIndex { $0.id == selected } ?? 0
        selected = items[(i + d + items.count) % items.count].id
    }

    func perform(_ index: Int) {
        guard let item = current, item.actions.indices.contains(index) else { return }
        let a = item.actions[index]
        if a.confirm != nil, confirming?.title != a.confirm {
            var c = a; c.title = a.confirm!; confirming = c; showActions = false
            return
        }
        confirming = nil; showActions = false; notice = nil
        if !["calc", "ask", "web"].contains(item.id), !item.id.hasPrefix("clip:"), !item.id.hasPrefix("agent:"), a.learns { usage.record(item.id, query: query) }
        if !a.keepsOpen { hide(); query = ""; filter = .all }
        a.run()
    }
}
