import AppKit
import Carbon.HIToolbox
import LucarneCore
import ServiceManagement
import SwiftUI

struct HotKey: Equatable {
    var code: Int, modifiers: Int, label: String
    static let standard = HotKey(code: kVK_Space, modifiers: optionKey, label: "⌥ Espace")
    static let commandSpace = HotKey(code: kVK_Space, modifiers: cmdKey, label: "⌘ Espace")

    static var saved: HotKey {
        get {
            let d = UserDefaults.standard
            if let l = d.string(forKey: "hotkeyLabel") { return HotKey(code: d.integer(forKey: "hotkeyCode"), modifiers: d.integer(forKey: "hotkeyModifiers"), label: l) }
            // Choix fait dans l'ancien menu.
            switch d.integer(forKey: "shortcut") {
            case 1: return HotKey(code: kVK_Space, modifiers: cmdKey | shiftKey, label: "⇧⌘ Espace")
            case 2: return HotKey(code: kVK_Space, modifiers: controlKey | optionKey, label: "⌃⌥ Espace")
            case 3: return HotKey(code: kVK_Space, modifiers: cmdKey, label: "⌘ Espace")
            default: return standard
            }
        }
        set {
            let d = UserDefaults.standard
            d.set(newValue.code, forKey: "hotkeyCode"); d.set(newValue.modifiers, forKey: "hotkeyModifiers"); d.set(newValue.label, forKey: "hotkeyLabel")
        }
    }

    private static let names: [Int: String] = [kVK_Space: "Espace", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]

    /// `nil` si la combinaison gênerait la frappe : il faut ⌘, ⌥ ou ⌃, ou une touche de fonction.
    init?(_ e: NSEvent) {
        let f = e.modifierFlags, name = Self.names[Int(e.keyCode)]
        let function = name?.hasPrefix("F") == true
        guard function || !f.isDisjoint(with: [.command, .option, .control]) else { return nil }
        guard let key = name ?? e.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        var m = 0, s = ""
        if f.contains(.control) { m |= controlKey; s += "⌃" }
        if f.contains(.option) { m |= optionKey; s += "⌥" }
        if f.contains(.shift) { m |= shiftKey; s += "⇧" }
        if f.contains(.command) { m |= cmdKey; s += "⌘" }
        self.init(code: Int(e.keyCode), modifiers: m, label: s.isEmpty ? key : s + " " + key)
    }
    init(code: Int, modifiers: Int, label: String) { self.code = code; self.modifiers = modifiers; self.label = label }

    /// macOS garde la priorité sur ses propres raccourcis (Spotlight, captures…).
    var usedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let a = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return a.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true && $0[kHISymbolicHotKeyCode] as? Int == code
                && ($0[kHISymbolicHotKeyModifiers] as? Int ?? 0) & (cmdKey | shiftKey | optionKey | controlKey) == modifiers
        }
    }
}

/// Raccourci « Afficher la recherche Spotlight » de macOS (n° 64), le même réglage que dans
/// Réglages Système > Clavier > Raccourcis clavier > Spotlight. Spotlight lui-même n'est pas touché.
enum SpotlightShortcut {
    static func set(enabled: Bool) {
        let domain = "com.apple.symbolichotkeys" as CFString, key = "AppleSymbolicHotKeys" as CFString
        CFPreferencesAppSynchronize(domain)
        // Illisible : ne rien écrire, sous peine d'effacer les autres raccourcis.
        guard var all = CFPreferencesCopyAppValue(key, domain) as? [String: Any] else { return }
        var entry = all["64"] as? [String: Any] ?? ["value": ["type": "standard", "parameters": [65535, kVK_Space, 1_048_576]] as [String: Any]]
        entry["enabled"] = enabled
        all["64"] = entry
        CFPreferencesSetAppValue(key, all as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        // Applique le changement sans fermer la session.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        p.arguments = ["-u"]
        if (try? p.run()) != nil { p.waitUntilExit() }
    }
}

enum WebEngine: String, CaseIterable, Identifiable {
    case duckduckgo = "DuckDuckGo", google = "Google", qwant = "Qwant", brave = "Brave Search", ecosia = "Ecosia"
    var id: String { rawValue }
    static var current: WebEngine {
        get { UserDefaults.standard.string(forKey: "webEngine").flatMap(Self.init) ?? .duckduckgo }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "webEngine") }
    }
    func url(_ q: String) -> URL? {
        let base = switch self {
        case .duckduckgo: "https://duckduckgo.com/"
        case .google: "https://www.google.com/search"
        case .qwant: "https://www.qwant.com/"
        case .brave: "https://search.brave.com/search"
        case .ecosia: "https://www.ecosia.org/search"
        }
        var c = URLComponents(string: base)
        c?.queryItems = [URLQueryItem(name: "q", value: q)]
        return c?.url
    }
}

/// Dossiers parcourus par la recherche : ceux du dossier personnel, corrigés par l'utilisateur.
enum SearchFolders {
    private static var d: UserDefaults { .standard }
    private static var added: [String] { get { d.stringArray(forKey: "foldersAdded") ?? [] } set { d.set(newValue, forKey: "foldersAdded") } }
    private static var removed: [String] { get { d.stringArray(forKey: "foldersRemoved") ?? [] } set { d.set(newValue, forKey: "foldersRemoved") } }

    static var current: [String] {
        let base = FileIndex.defaultRoots().filter { !removed.contains($0) }
        return base + added.filter { a in !base.contains { contains($0, a) } && FileManager.default.fileExists(atPath: a) }
    }
    static func contains(_ root: String, _ path: String) -> Bool { path == root || path.hasPrefix(root == "/" ? root : root + "/") }

    /// Message si l'ajout est inutile ou déraisonnable.
    static func add(_ path: String) -> String? {
        if let r = current.first(where: { contains($0, path) }) { return "Déjà couvert par \(abbreviate(r))." }
        if contains(path, NSHomeDirectory()) { return "Trop large : choisis un dossier plus précis." }
        removed.removeAll { $0 == path }
        if !current.contains(path) { added = added.filter { !contains(path, $0) } + [path] }
        return nil
    }
    static func remove(_ path: String) {
        added.removeAll { $0 == path }
        if FileIndex.defaultRoots().contains(path), !removed.contains(path) { removed.append(path) }
    }
    static var isDefault: Bool { added.isEmpty && removed.isEmpty }
    static func reset() { added = []; removed = [] }

    static var searchesContent: Bool {
        get { !d.bool(forKey: "contentSearchOff") }
        set { d.set(!newValue, forKey: "contentSearchOff") }
    }
}

/// Fichiers et dossiers que l'utilisateur ne veut plus voir dans les résultats. Réversible dans les réglages.
enum HiddenItems {
    static var all: [String] { UserDefaults.standard.stringArray(forKey: "hiddenItems") ?? [] }
    static func add(_ p: String) { UserDefaults.standard.set(all.filter { !SearchFolders.contains(p, $0) } + [p], forKey: "hiddenItems") }
    static func remove(_ p: String) { UserDefaults.standard.set(all.filter { $0 != p }, forKey: "hiddenItems") }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, look, search, shortcuts, ai
    var id: String { rawValue }
    var title: String { switch self { case .general: "Général"; case .look: "Apparence"; case .search: "Recherche"; case .shortcuts: "Raccourcis"; case .ai: "IA" } }
    var symbol: String { switch self { case .general: "gearshape"; case .look: "paintpalette"; case .search: "magnifyingglass"; case .shortcuts: "keyboard"; case .ai: "sparkles" } }
}

struct SettingsView: View {
    @Bindable var model: Model
    @Bindable private var look = Appearance.shared
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var engine = WebEngine.current
    @State private var clipboard = false
    @State private var trusted = Desktop.trusted
    @State private var content = SearchFolders.searchesContent
    @State private var folders = SearchFolders.current
    @State private var folderNote: String?
    @State private var hidden = HiddenItems.all
    @State private var showHidden = false
    @State private var forgetting = false
    @State private var cacheCleared = false
    @State private var instructions = ""
    private var chat: Chat { model.chat }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { model.back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Retour")
                HStack(spacing: 4) {
                    ForEach(SettingsTab.allCases) { t in
                        let on = t == model.settingsTab
                        Button { model.settingsTab = t } label: {
                            Label(t.title, systemImage: t.symbol).font(.app(size: 13, weight: .medium)).foregroundStyle(on ? Theme.accent : Theme.muted)
                                .padding(.horizontal, 11).frame(height: 28)
                                .background(on ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                Spacer()
                ViewThatFits(in: .horizontal) { Hint("Onglets", "⌘1–5"); Color.clear.frame(width: 0, height: 0) }
            }
            .padding(.horizontal, 16).frame(height: 48).background(DragArea())
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch model.settingsTab {
                    case .general: general
                    case .look: appearance
                    case .search: search
                    case .shortcuts: ShortcutsView(model: model)
                    case .ai: ai
                    }
                }
                .padding(20)
            }
            .id(model.settingsTab)
        }
        .onAppear { if !model.spotlightBusy { model.spotlightOff = Spotlight.isOff }; clipboard = model.clipboard.enabled; instructions = chat.preferences.instructions; model.refreshProviders() }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in trusted = Desktop.trusted }
        .onDisappear { model.stopRecording(); saveInstructions() }
    }

    // MARK: Général

    @ViewBuilder private var general: some View {
        card {
                    row("Ouvrir Lucarne", shortcutNote, warning: model.hotKeyProblem != nil) {
                        Button(model.recording ? "Tape ton raccourci…" : model.hotKey.label) { model.recording ? model.stopRecording() : model.record() }
                            .buttonStyle(ActionButton(primary: model.recording))
                    }
                    separator
                    if model.hotKey == .commandSpace {
                        row("Rendre ⌘ Espace à Spotlight", "Lucarne s'ouvrira de nouveau avec ⌥ Espace.") {
                            Button("Rendre") { model.giveBackToSpotlight() }.buttonStyle(ActionButton())
                        }
                    } else {
                        row("Remplacer Spotlight", "Lucarne s'ouvre avec ⌘ Espace, et ce raccourci est désactivé pour Spotlight.") {
                            Button("Utiliser ⌘ Espace") { model.replaceSpotlight() }.buttonStyle(ActionButton())
                        }
                    }
                    separator
                    row("Désactiver Spotlight", spotlightNote, warning: model.spotlightProblem != nil) {
                        toggle("Désactiver Spotlight", Binding(get: { model.spotlightOff }, set: { $0 ? model.disableSpotlight() : model.enableSpotlight() })).disabled(model.spotlightBusy)
                    }
                    separator
                    row("Lancer à l'ouverture de session", loginError, warning: loginError != nil) {
                        Toggle("", isOn: Binding(get: { login }, set: setLogin)).toggleStyle(.switch).labelsHidden().accessibilityLabel("Lancer à l'ouverture de session")
                    }
                    separator
                    row("Historique du presse-papiers", "Gardé en mémoire seulement. Les mots de passe signalés comme tels sont ignorés.") {
                        Toggle("", isOn: Binding(get: { clipboard }, set: { clipboard = $0; model.clipboard.enabled = $0 })).toggleStyle(.switch).labelsHidden().accessibilityLabel("Historique du presse-papiers")
                    }
                    separator
                    row("Accès aux autres apps", trusted ? "Pour ranger les fenêtres et lire le texte sélectionné, seulement quand tu lances une de ces commandes."
                        : "Pour ranger les fenêtres et lire le texte sélectionné. Ouvre Réglages Système > Accessibilité : active Lucarne dans la liste.") {
                        if trusted { Label("Autorisé", systemImage: "checkmark").font(.app(size: 13, weight: .medium)).foregroundStyle(Theme.accent) }
                        else { Button("Autoriser…") { model.hide(); Desktop.requestAccess() }.buttonStyle(ActionButton()) }
                    }
                    separator
                    row("Cache", cacheCleared ? "Cache supprimé. L'index des fichiers se reconstruit."
                        : "Index des fichiers, icônes et listes de modèles : recréés aussitôt. Tes réglages, habitudes et conversations sont gardés.") {
                        Button("Supprimer le cache") { model.clearCache(); cacheCleared = true }.buttonStyle(ActionButton())
                    }
        }
        HStack(spacing: 14) {
            Text("Lucarne \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")").font(.app(size: 12)).foregroundStyle(Theme.muted)
            Spacer()
            Button("Afficher les données enregistrées") { model.hide(); NSWorkspace.shared.open(supportDirectory) }.buttonStyle(.plain).font(.app(size: 12)).foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 14).padding(.top, 4)
    }

    // MARK: Apparence

    @ViewBuilder private var appearance: some View {
        card {
            row("Thème", look.mode == .auto ? "Suit le mode clair ou sombre de macOS." : nil) { segments(Appearance.Mode.allCases, $look.mode, \.title) }
            separator
            row("Couleur", look.accent.title) {
                HStack(spacing: 9) {
                    ForEach(Appearance.Accent.allCases) { a in
                        Button { look.accent = a } label: {
                            Circle().fill(a.color(light: look.isLight)).frame(width: 20, height: 20)
                                .padding(3).overlay(Circle().strokeBorder(look.accent == a ? Theme.text : .clear, lineWidth: 2)).contentShape(Circle())
                        }
                        .buttonStyle(.plain).help(a.title).accessibilityLabel(a.title).accessibilityAddTraits(look.accent == a ? .isSelected : [])
                    }
                }
            }
            separator
            row("Taille du texte", nil) { segments(Appearance.TextSize.allCases, $look.text, \.title) }
            separator
            row("Taille de la fenêtre", nil) { segments(Appearance.WindowSize.allCases, $look.window, \.title) }
            separator
            row("Position", "Déplace Lucarne en la tirant par le haut ou le bas : elle se rouvrira au même endroit.") {
                Button("Recentrer") { UserDefaults.standard.removeObject(forKey: "panelPosition"); look.changed() }.buttonStyle(ActionButton())
            }
            separator
            row("Transparence", "Laisse deviner ce qui se trouve derrière la fenêtre.") { toggle("Transparence", $look.translucent) }
        }
    }

    // MARK: Recherche

    @ViewBuilder private var search: some View {
        card {
            row("Moteur de recherche Web", nil) {
                choice(engine.rawValue) { ForEach(WebEngine.allCases) { e in Button(e.rawValue) { engine = e; WebEngine.current = e } } }
            }
            separator
            row("Chercher dans le contenu des fichiers", model.spotlightOff ? "Indisponible tant que Spotlight est désactivé (Général) : Lucarne utilise son index."
                : "Utilise l'index de macOS, à partir de 4 lettres, dans les dossiers ci-dessous.") {
                toggle("Chercher dans le contenu des fichiers", Binding(get: { content }, set: { content = $0; SearchFolders.searchesContent = $0 })).disabled(model.spotlightOff)
            }
            separator
            row("Habitudes", "Ce que tu ouvres souvent remonte en premier. Enregistré sur ce Mac seulement.") {
                Button(forgetting ? "Confirmer l'effacement" : "Effacer…") { if forgetting { model.usage.clear() }; forgetting.toggle() }.buttonStyle(ActionButton())
            }
        }
        HStack {
            title("Dossiers parcourus")
            Spacer()
            if !SearchFolders.isDefault { Button("Rétablir") { SearchFolders.reset(); foldersChanged(nil) }.buttonStyle(ActionButton()) }
            Button("Ajouter…") {
                model.pickFolder("Dossier à inclure dans la recherche", NSHomeDirectory()) { p in foldersChanged(SearchFolders.add(p)) }
            }.buttonStyle(ActionButton())
        }
        .padding(.top, 10)
        Text(folderNote ?? "Pour retrouver tes photos, ajoute le dossier Images : macOS demandera ton accord.").font(.app(size: 12)).foregroundStyle(folderNote == nil ? Theme.muted : Theme.warning)
        card {
            ForEach(folders, id: \.self) { f in
                if f != folders.first { separator }
                HStack(spacing: 11) {
                    Image(nsImage: Icons.file(f)).resizable().frame(width: 18, height: 18)
                    Text(f.hasSuffix("com~apple~CloudDocs") ? "iCloud Drive" : abbreviate(f)).font(.app(size: 13)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { SearchFolders.remove(f); foldersChanged(nil) } label: { Image(systemName: "minus.circle").foregroundStyle(Theme.muted) }
                        .buttonStyle(.plain).help("Ne plus parcourir").accessibilityLabel("Ne plus parcourir \(abbreviate(f))")
                }
                .padding(.horizontal, 14).frame(height: 36)
            }
        }
        if !hidden.isEmpty {
            HStack {
                title("Éléments masqués · \(hidden.count)")
                Spacer()
                Button(showHidden ? "Replier" : "Afficher") { showHidden.toggle() }.buttonStyle(ActionButton())
            }
            .padding(.top, 10)
            if showHidden {
                card {
                    ForEach(hidden, id: \.self) { f in
                        if f != hidden.first { separator }
                        HStack(spacing: 11) {
                            Text(abbreviate(f)).font(.app(size: 13)).lineLimit(1).truncationMode(.middle).help(f)
                            Spacer()
                            Button("Ne plus masquer") { HiddenItems.remove(f); hidden = HiddenItems.all; model.refresh() }.buttonStyle(.plain).font(.app(size: 12)).foregroundStyle(Theme.accent)
                        }
                        .padding(.horizontal, 14).frame(height: 36)
                    }
                }
            }
        }
    }

    private func foldersChanged(_ problem: String?) {
        folderNote = problem
        guard problem == nil else { return }
        folders = SearchFolders.current
        model.rebuildIndex()
    }

    // MARK: IA

    @ViewBuilder private var ai: some View {
        UsageView(provider: chat.provider, names: chat.catalogs[chat.provider] ?? [])
        title("Fournisseurs").padding(.top, 10)
        card {
            ForEach(AIProvider.allCases) { p in
                if p != AIProvider.allCases.first { separator }
                provider(p)
            }
        }
        title("Réglages de \(chat.provider.name)").padding(.top, 10)
        card {
            modelRow("Questions", "Réponses rapides depuis la recherche.", .question)
            if chat.provider.supportsAgent {
                separator
                modelRow("Agent", "Travaille dans un dossier, avec ton accord.", .agent)
            }
        }
        if chat.provider == .claude {
            let older = chat.catalogs[.claude]?.contains(where: \.older) == true
            HStack(spacing: 14) {
                Text(older ? "Les versions précédentes sont dans le menu du modèle." : "Versions précédentes : Claude Code doit consulter Anthropic, et peut lui envoyer ses statistiques d'usage le temps de cette demande. Elles restent coupées ensuite.")
                    .font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !older { Button(AICatalog.shared.loadingOlder ? "Recherche…" : "Chercher") { AICatalog.shared.loadOlder() }.buttonStyle(ActionButton()).disabled(AICatalog.shared.loadingOlder) }
            }
            .padding(.horizontal, 14)
        }
        title("Toutes les IA").padding(.top, 10)
        card {
            row("Recherche Web dans les questions", "L'agent, lui, demande toujours ton accord.") {
                toggle("Recherche Web dans les questions", Binding(get: { chat.preferences.web }, set: { chat.preferences.web = $0; chat.applyPreferences() }))
            }
            separator
            VStack(alignment: .leading, spacing: 8) {
                Text("Consigne personnelle").font(.app(size: 14))
                TextField("", text: $instructions, axis: .vertical).textFieldStyle(.plain).lineLimit(2...5).font(.app(size: 13))
                    .modifier(Placeholder(text: "Par exemple : tutoie-moi et réponds en trois phrases au plus.", visible: instructions.isEmpty))
                    .padding(9).background(Theme.fill, in: RoundedRectangle(cornerRadius: 7)).onSubmit(saveInstructions)
                Text("Envoyée à l'IA au début de chaque nouvelle conversation.").font(.app(size: 12)).foregroundStyle(Theme.muted)
            }
            .padding(14)
        }
        Text("L'IA est facultative : la recherche, les calculs et les commandes fonctionnent sans. Lucarne passe par l'outil de chaque fournisseur et ne voit jamais tes mots de passe ni tes clés.")
            .font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14)
    }

    private func saveInstructions() {
        let t = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if t != chat.preferences.instructions { chat.preferences.instructions = t; chat.applyPreferences() }
    }

    private func modelRow(_ t: String, _ note: String, _ mode: AIOptions.Mode) -> some View {
        let p = chat.provider, efforts = chat.selectedModel(p, mode).efforts
        return row(t, note) {
            HStack(spacing: 8) {
                choice(chat.selectedModel(p, mode).name) { ModelItems(chat: chat, provider: p, mode: mode) }
                if !efforts.isEmpty { choice("Effort : " + (chat.selectedEffort(p, mode).map(AIModel.effortName) ?? "par défaut").lowercased()) { EffortItems(chat: chat, provider: p, mode: mode) } }
            }
        }
    }

    private var spotlightNote: String {
        if model.spotlightBusy { return model.spotlightOff ? "Réactivation…" : "En attente de macOS…" }
        if let p = model.spotlightProblem { return p }
        return model.spotlightOff ? "Réactivé si tu rends ⌘ Espace ou si tu supprimes Lucarne. L'index mettra un moment à se refaire."
            : "Arrête son index, avec ton mot de passe. Le Finder, Mail et Lucarne ne chercheront plus dans le contenu des fichiers."
    }

    private var shortcutNote: String? {
        model.recording ? "Avec ⌘, ⌥ ou ⌃, ou une touche F1 à F12. Échap pour annuler." : model.hotKeyProblem
    }

    private func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
            if on, SMAppService.mainApp.status == .requiresApproval {
                loginError = "À autoriser dans Réglages Système > Général > Ouverture."
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { loginError = error.localizedDescription }
        login = SMAppService.mainApp.status == .enabled
    }

    private func provider(_ p: AIProvider) -> some View {
        let status = model.statuses[p], active = model.chat.provider == p
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(p.name).font(.app(size: 14, weight: .medium))
                    switch status {
                    case .ready(let s): Text([model.versions[p], s].compactMap { $0 }.joined(separator: " · ")).font(.app(size: 12)).foregroundStyle(Theme.accent)
                    case .signedOut(let s): Text(s).font(.app(size: 12)).foregroundStyle(Theme.warning)
                    case .missing: Text("Non installé").font(.app(size: 12)).foregroundStyle(Theme.muted)
                    case nil: Text("Vérification…").font(.app(size: 12)).foregroundStyle(Theme.muted)
                    }
                }
                Text(p.summary).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch status {
            case .missing: Button("Installer…") { model.hide(); NSWorkspace.shared.open(p.website) }.buttonStyle(ActionButton()).help(p.website.absoluteString)
            case .signedOut where p != .ollama: Button("Se connecter…") { model.hide(); Terminal.run(p, p.loginArguments, directory: NSHomeDirectory()) }.buttonStyle(ActionButton())
            case .signedOut: Button("Vérifier") { model.refreshProviders() }.buttonStyle(ActionButton())
            case .ready where active: Label("Utilisée", systemImage: "checkmark").font(.app(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
            case .ready: Button("Utiliser") { model.use(p) }.buttonStyle(ActionButton())
            case nil: EmptyView()
            }
        }
        .padding(14)
    }

    private func toggle(_ label: String, _ on: Binding<Bool>) -> some View { Toggle("", isOn: on).toggleStyle(.switch).labelsHidden().accessibilityLabel(label) }
    private func segments<T: Identifiable & Equatable>(_ all: [T], _ value: Binding<T>, _ name: KeyPath<T, String>) -> some View {
        HStack(spacing: 2) {
            ForEach(all) { x in
                let on = x == value.wrappedValue
                Button { value.wrappedValue = x } label: {
                    Text(x[keyPath: name]).font(.app(size: 12.5, weight: .medium)).foregroundStyle(on ? Theme.accent : Theme.muted)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(on ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2).background(Theme.fill, in: RoundedRectangle(cornerRadius: 8)).fixedSize()
    }
    private var separator: some View { Theme.line.frame(height: 1).padding(.leading, 14) }
    private func title(_ s: String) -> some View { Text(s).font(Theme.heading).foregroundStyle(Theme.muted) }
    private func card(@ViewBuilder _ c: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: c).background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    }
    private func row(_ t: String, _ note: String?, warning: Bool = false, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t).font(.app(size: 14))
                if let note { Text(note).font(.app(size: 12)).foregroundStyle(warning ? Theme.warning : Theme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
    private func choice(_ label: String, @ViewBuilder _ items: () -> some View) -> some View {
        Menu(content: items) { Text("\(label) \(Image(systemName: "chevron.down"))") }.menuStyle(.button).buttonStyle(ActionButton()).fixedSize()
    }
}
