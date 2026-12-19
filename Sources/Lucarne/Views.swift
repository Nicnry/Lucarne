import LucarneCore
import SwiftUI

struct Backdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.state = .active; v.blendingMode = .behindWindow
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct RootView: View {
    @Bindable var model: Model
    private let look = Appearance.shared
    var body: some View {
        Group {
            switch model.screen {
            case .search: SearchView(model: model)
            case .chat: ChatView(model: model, chat: model.chat).id(ObjectIdentifier(model.chat))
            case .settings: SettingsView(model: model)
            case .editor: if let e = model.editor { EditorView(model: model, editor: e) }
            }
        }
        .frame(width: look.window.size.width, height: look.window.size.height)
        .foregroundStyle(Theme.text, Theme.muted)
        .background(Surface(translucent: look.translucent))
        .background(Backdrop())
        .overlay { if model.dropping { DropHint(text: model.screen == .chat || !model.hasAI ? "Dépose un dossier pour l'agent, ou des fichiers à joindre" : "Dépose un dossier pour y lancer un agent, ou un fichier à interroger") } }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border))
        .tint(Theme.accent)
        .environment(\.colorScheme, look.isLight ? .light : .dark)
    }
}

/// Le champ de l'écran précédent rend le focus en disparaissant : on le reprend au tour de boucle suivant.
struct KeepFocus: ViewModifier {
    var focused: FocusState<Bool>.Binding
    let tick: Int
    private func grab() {
        focused.wrappedValue = false
        DispatchQueue.main.async { focused.wrappedValue = true }
    }
    func body(content: Content) -> some View { content.onAppear(perform: grab).onChange(of: tick) { grab() } }
}

/// Texte d'invite lisible : macOS impose sinon un gris trop sombre sur ce fond.
struct Placeholder: ViewModifier {
    let text: String, visible: Bool
    func body(content: Content) -> some View {
        content.accessibilityLabel(text).background(alignment: .leading) {
            if visible { Text(text).foregroundStyle(Theme.muted).lineLimit(1).accessibilityHidden(true) }
        }
    }
}

struct Hint: View {
    let label: String, keys: String
    init(_ label: String, _ keys: String) { self.label = label; self.keys = keys }
    var body: some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(Theme.muted)
            Text(keys).font(.app(size: 11.5, weight: .medium)).foregroundStyle(Theme.text).padding(.horizontal, 5).padding(.vertical, 2)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
        }
        .font(.app(size: 12)).fixedSize()
    }
}

struct IconView: View {
    let icon: Item.Icon
    var body: some View {
        switch icon {
        case .file(let p): Image(nsImage: Icons.file(p)).resizable().frame(width: 28, height: 28)
        case .image(let i): Image(nsImage: i).resizable().scaledToFill().frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
        case .symbol(let s, let c):
            Image(systemName: s).font(.app(size: 13, weight: .medium)).foregroundStyle(Color(nsColor: c))
                .frame(width: 24, height: 24).background(Color(nsColor: c).opacity(0.14), in: RoundedRectangle(cornerRadius: 6)).frame(width: 28, height: 28)
        }
    }
}

struct DropHint: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "square.and.arrow.down").font(.app(size: 15, weight: .medium)).foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.background.opacity(0.88))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])).padding(12))
            .allowsHitTesting(false)
    }
}

struct SearchView: View {
    @Bindable var model: Model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                TextField("", text: $model.query)
                    .textFieldStyle(.plain).focused($focused)
                    .modifier(Placeholder(text: model.hasAI ? "Rechercher ou demander à \(model.chat.provider.name)…" : "Rechercher…", visible: model.query.isEmpty)).font(.app(size: 21))
                filter
            }
            .padding(.leading, 20).padding(.trailing, 14).frame(height: 62).background(DragArea())
            Theme.line.frame(height: 1)
            HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                            if i == 0 || model.items[i - 1].section != item.section {
                                Text(item.section).font(Theme.heading).foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 12).padding(.top, i == 0 ? 4 : 12).padding(.bottom, 3)
                            }
                            row(item).id(item.id)
                        }
                    }
                    .padding(8)
                }
                .overlay {
                    if model.items.isEmpty, model.filter != .all {
                        VStack(spacing: 6) {
                            Text(model.filter == .web ? "Tape ta recherche, puis ↩ pour l'ouvrir dans \(WebEngine.current.rawValue)" : model.query.isEmpty ? "Rien à afficher dans \(model.filter.title)" : "Aucun résultat dans \(model.filter.title)").font(.app(size: 14, weight: .medium))
                            Text("⌘1 pour chercher partout").font(.app(size: 12)).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .onChange(of: model.selected) { _, id in if let id { proxy.scrollTo(id) } }
            }
                if model.preview { Theme.line.frame(width: 1); PreviewPane(item: model.current).frame(width: Appearance.shared.window.size.width * 0.5) }
            }
            Theme.line.frame(height: 1)
            footer
        }
        .overlay(alignment: .bottomTrailing) { if model.showActions, let item = model.current { actions(item) } }
        .modifier(KeepFocus(focused: $focused, tick: model.focusTick))
    }

    /// Un seul bouton au lieu de huit pastilles ; ⌘1 à ⌘9 et les alias (« doc: ») marchent toujours.
    private var filter: some View {
        let on = model.filter != .all
        return Menu {
            ForEach(SearchFilter.allCases) { f in
                Toggle(isOn: Binding(get: { f == model.filter }, set: { _ in model.filter = f; model.focusTick += 1 })) { Text("\(f.title)  (\(f.alias))   ⌘\(f.rawValue + 1)") }
            }
        } label: {
            Text("\(model.filter.title) \(Image(systemName: "chevron.down"))").font(.app(size: 12.5, weight: .medium)).foregroundStyle(on ? Theme.accent : Theme.muted)
                .padding(.horizontal, 11).frame(height: 28)
                .background(on ? Theme.accent.opacity(0.14) : Theme.fill, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize().help("Filtrer : ⌘1 à ⌘9, ou un alias comme « \(on ? model.filter.alias : "doc:") »").accessibilityLabel("Filtre : \(model.filter.title)")
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 11) {
            IconView(icon: item.icon)
            Text(item.title).font(.app(size: 14)).lineLimit(1).layoutPriority(1)
            Text(item.subtitle).font(.app(size: 12)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if !item.alias.isEmpty { Text(item.alias).font(Theme.mono(12)).foregroundStyle(Theme.accent).fixedSize() }
            if let k = item.keys { KeyCap(k) }
            Text(item.kind).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize()
        }
        .padding(.horizontal, 11).frame(height: 42)
        .background(item.id == model.selected ? Theme.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { model.selected = item.id; model.perform(0) }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if let c = model.confirming {
                Label(c.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).font(.app(size: 13, weight: .medium))
                Spacer()
                Hint("Annuler", "esc"); Hint("Confirmer", "↩")
            } else if let n = model.notice {
                Label(n, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).font(.app(size: 13, weight: .medium)).lineLimit(1)
                Spacer()
            } else {
                Image(nsImage: AppDelegate.mark).renderingMode(.template).foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text(model.fileCount == 0 ? "Indexation…" : "\(model.fileCount.formatted()) fichiers").font(.app(size: 12)).foregroundStyle(Theme.muted)
                Spacer()
                if let a = model.current?.actions.first { Hint(a.title, "↩") }
                if model.preview || model.current?.preview != nil { Hint("Aperçu", "⌘Y") }
                Hint(model.hasAI ? model.chat.provider.name : "IA", "⇥"); Hint("Actions", "⌘K")
            }
        }
        .padding(.horizontal, 16).frame(height: 40).background(DragArea())
    }

    private func actions(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(item.actions.enumerated()), id: \.element.id) { i, a in
                HStack(spacing: 9) {
                    Image(systemName: a.symbol).frame(width: 18).foregroundStyle(Theme.muted)
                    Text(a.title); Spacer()
                    if i < 2 { Text(i == 0 ? "↩" : "⌘↩").foregroundStyle(Theme.muted) }
                }
                .font(.app(size: 13)).padding(.horizontal, 9).frame(height: 32)
                .background(i == model.actionIndex ? Theme.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle()).onTapGesture { model.perform(i) }
            }
        }
        .padding(6).frame(width: 320)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised).shadow(color: .black.opacity(Appearance.shared.isLight ? 0.22 : 0.5), radius: 16, y: 6))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .padding(.trailing, 10).padding(.bottom, 48)
    }
}

/// Choix du modèle, partagé entre l'en-tête de la conversation et les réglages.
struct ModelItems: View {
    let chat: Chat, provider: AIProvider, mode: AIOptions.Mode
    private func pick(_ list: [AIModel]) -> some View {
        Picker("Modèle", selection: Binding(get: { chat.preferences.model(provider, mode) ?? "" }, set: { chat.set(model: $0.isEmpty ? nil : $0, provider, mode) })) {
            ForEach(list) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.inline)
    }
    var body: some View {
        let all = chat.catalogs[provider] ?? [AIModel(id: "", name: "Par défaut")], older = all.filter(\.older)
        pick(all.filter { !$0.older })
        if !older.isEmpty { Menu("Versions précédentes") { pick(older).labelsHidden() } }
    }
}

struct EffortItems: View {
    let chat: Chat, provider: AIProvider, mode: AIOptions.Mode
    var body: some View {
        let list = chat.selectedModel(provider, mode).efforts
        if !list.isEmpty {
            Picker("Effort de réflexion", selection: Binding(get: { chat.selectedEffort(provider, mode) ?? "" }, set: { chat.set(effort: $0.isEmpty ? nil : $0, provider, mode) })) {
                Text("Par défaut").tag("")
                ForEach(list, id: \.self) { Text(AIModel.effortName($0)).tag($0) }
            }
            .pickerStyle(.inline)
        }
    }
}

/// Réglages à risque d'un projet : ignorés, sauf accord explicite.
struct TrustNotice: View {
    let chat: Chat
    @State private var trusted = false
    var body: some View {
        let t = ProjectTrust(directory: chat.directory)
        Group {
            if !t.risks.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Label(trusted ? "Tu fais confiance aux réglages de ce projet" : "Réglages de ce projet ignorés", systemImage: "exclamationmark.shield.fill").font(.app(size: 13, weight: .semibold)).foregroundStyle(Theme.warning)
                    Text("Il contient : " + t.risks.joined(separator: ", ") + ". " + (trusted ? "Ces réglages s'appliquent sans te redemander, tant qu'ils ne changent pas."
                        : "Ils pourraient agir sans ton accord. Si le projet n'est pas de toi, laisse-les ignorés : l'agent travaillera sans eux" + (t.sources(trusted: false).contains("project") ? "." : ", ni le CLAUDE.md et les compétences du projet.")))
                        .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    Button(trusted ? "Ne plus faire confiance" : "Faire confiance à ce projet") { trusted.toggle(); TrustedProjects.set(chat.directory, t, trusted); chat.applyPreferences() }.buttonStyle(ActionButton())
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.warning.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .onAppear { trusted = TrustedProjects.contains(chat.directory, t) }
    }
}

/// Commandes proposées pendant la frappe de « / ».
struct SuggestionList: View {
    let model: Model, chat: Chat
    var body: some View {
        let list = chat.suggestions, on = min(chat.commandIndex, list.count - 1)
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, c in
                            HStack(spacing: 12) {
                                Text("/" + c.name).font(Theme.mono(12.5, .medium)).foregroundStyle(i == on ? Theme.accent : Theme.text).lineLimit(1).frame(minWidth: 130, alignment: .leading)
                                Text(c.detail).font(.app(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                                Spacer(minLength: 8)
                                if c.origin == .skill { Text("Compétence").font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize() }
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(i == on ? Theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle()).onTapGesture { model.choose(c, chat, run: true) }.id(i)
                            .accessibilityElement(children: .combine).accessibilityAddTraits(i == on ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(8)
                }
                .frame(height: min(CGFloat(list.count) * 31 + 16, 203))
                .onChange(of: chat.commandIndex) { _, i in proxy.scrollTo(i) }
            }
            HStack(spacing: 16) {
                if chat.loadingCommands { Text("Lecture des commandes de Claude Code…").font(.app(size: 12)).foregroundStyle(Theme.muted) }
                Spacer()
                Hint("Compléter", "⇥"); Hint("Choisir", "↩"); Hint("Fermer", "esc")
            }
            .padding(.horizontal, 18).padding(.bottom, 8)
        }
        .background(Theme.raised.opacity(0.6))
    }
}

struct ChatView: View {
    @Bindable var model: Model
    @Bindable var chat: Chat
    /// Dans la fenêtre d'un agent : ni retour, ni changement de mode ou de dossier.
    var detached = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            if chat.showLedger { LedgerView(chat: chat) } else { transcript }
            if let r = chat.pending.first { PermissionView(request: r, waiting: chat.pending.count - 1, chat: chat).id(r.id) }
            if !chat.suggestions.isEmpty { Theme.line.frame(height: 1); SuggestionList(model: model, chat: chat) }
            composer
                .onChange(of: chat.draft.hasPrefix("/")) { _, on in if on { chat.loadCommands() } }
        }
        .modifier(KeepFocus(focused: $focused, tick: detached ? 0 : model.focusTick))
    }

    private var transcript: some View {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if chat.isEmpty { intro }
                    ForEach(chat.messages) { MessageView(message: $0) }
                    if chat.busy, chat.pending.isEmpty { ProgressView().controlSize(.small) }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(chat.started ? .bottom : .top)
            // Une longue liste (/help, /skills) se lit depuis son début.
            .onChange(of: chat.messages.last?.id) { _, id in
                if let id, case .info? = chat.messages.last?.role { DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) } }
            }
            }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if !detached {
                Button { model.back() } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain).accessibilityLabel("Retour")
                if chat.provider.supportsAgent { ModeSwitch(chat: chat) } else { Text(chat.provider.name).font(.app(size: 13, weight: .medium)) }
            }
            if chat.mode == .agent, detached || !chat.isEmpty {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: chat.directory)) } label: {
                    Label(abbreviate(chat.directory), systemImage: "folder").font(Theme.mono(11.5)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.plain).help("Ouvrir dans le Finder")
                if !detached { Button { model.chooseDirectory() } label: { Hint("Changer", "⌘O") }.buttonStyle(.plain) }
            }
            Spacer()
            if !chat.ledger.isEmpty {
                Button { chat.showLedger.toggle() } label: {
                    Hint(chat.showLedger ? "Conversation" : "Transmis : \(bytes(chat.sentBytes))", "⌘I")
                }.buttonStyle(.plain)
            }
            Menu {
                ModelItems(chat: chat, provider: chat.provider, mode: chat.mode)
                EffortItems(chat: chat, provider: chat.provider, mode: chat.mode)
                if !detached { Section("Nouvelle conversation avec") {
                    ForEach(AIProvider.allCases.filter { $0 != chat.provider && model.installed?.contains($0) == true }) { p in Button(p.name) { model.use(p) } }
                    Button("Réglages…") { model.openSettings() }
                } }
            } label: {
                Text("\(label) \(Image(systemName: "chevron.down"))").lineLimit(1)
            }
            .menuStyle(.button).buttonStyle(.plain).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize().help(chat.actualModel)
        }
        .padding(.horizontal, 16).frame(height: 48).background(DragArea())
    }

    private var label: String {
        let m = chat.selectedModel(chat.provider, chat.mode)
        return ([m.id.isEmpty ? chat.provider.name : m.name] + [chat.selectedEffort(chat.provider, chat.mode).map(AIModel.effortName)].compactMap { $0 }).joined(separator: " · ")
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(chat.mode == .question ? "Pose ta question" : "Confie une tâche à l'agent").font(.app(size: 17, weight: .semibold))
            Text(chat.mode == .question
                 ? (chat.provider == .ollama ? "Ton message et les fichiers joints sont traités par un modèle installé sur ton Mac."
                    : "\(chat.provider.name) reçoit ton message et les fichiers joints\(chat.preferences.web ? ", et peut chercher sur le Web" : ""). Il n'a pas accès au reste de ton Mac.")
                 : chat.provider.agentNotice())
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Text("Ajouté automatiquement : \(chat.provider.automaticContext.prefix(1).lowercased() + chat.provider.automaticContext.dropFirst()).")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            if chat.mode == .agent { folder }
            if chat.mode == .agent, chat.provider == .claude { TrustNotice(chat: chat).id(chat.directory) }
            if chat.mode == .agent, chat.provider == .claude {
                ForEach(Disclosure.instructions(for: chat.directory, sources: chat.commandOptions.sources)) { d in
                    Label("\(abbreviate(d.title)) · \(bytes(d.bytes))", systemImage: "doc.text").foregroundStyle(Theme.muted)
                }
            }
        }
        .font(.app(size: 13))
    }

    private var folder: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 11) {
                Image(nsImage: Icons.file(chat.directory)).resizable().frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.directory == NSHomeDirectory() ? "Tout ton dossier personnel" : (chat.directory as NSString).lastPathComponent).font(.app(size: 14, weight: .medium)).foregroundStyle(Theme.text)
                    Text(abbreviate(chat.directory)).font(Theme.mono(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Voir dans le Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: chat.directory)) }.buttonStyle(ActionButton())
                Button("Ouvrir un dossier…  ⌘O") { model.chooseDirectory() }.buttonStyle(ActionButton(primary: true))
            }
            Text("Ou dépose un dossier ici. Au premier message, l'agent passe dans sa propre fenêtre et Lucarne reste disponible.")
                .font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .padding(.vertical, 8)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(chat.attachments, id: \.self) { p in
                HStack(spacing: 6) {
                    Image(nsImage: Icons.file(p)).resizable().frame(width: 16, height: 16)
                    Text("\((p as NSString).lastPathComponent) · \(bytes(fileSize(p)))")
                    Button { chat.attachments.removeAll { $0 == p } } label: { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Retirer")
                }
                .font(.app(size: 12)).padding(.horizontal, 8).padding(.vertical, 4).background(Theme.fill, in: Capsule())
            }
            HStack(spacing: 14) {
                TextField("", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...5).focused($focused)
                    .modifier(Placeholder(text: chat.isEmpty ? "Ton message, ou / pour les commandes…" : "Continuer, ou / pour les commandes…", visible: chat.draft.isEmpty)).font(.app(size: 15))
                if chat.busy { Hint("Arrêter", "⌘.") } else {
                    if !detached, model.canReplace {
                        Button { model.replaceSelection() } label: { Hint("Remplacer la sélection", "⌘↩") }.buttonStyle(.plain)
                    }
                    if chat.lastAnswer != nil { Hint("Copier", "⌘C") }
                    Hint("Envoyer", "↩")
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 11).padding(.vertical, 11)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
        .padding(12)
    }
}

func bytes(_ n: Int) -> String { n.formatted(.byteCount(style: .file).locale(Locale(identifier: "fr_FR"))) }
func fileSize(_ p: String) -> Int { (try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? Int ?? 0 }

/// Journal de ce qui est parti vers l'IA.
struct LedgerView: View {
    let chat: Chat
    private func symbol(_ k: Disclosure.Kind) -> String {
        switch k {
        case .automatic: "person.text.rectangle"
        case .message: "text.bubble"
        case .instructions: "doc.text"
        case .file: "doc"
        case .search: "magnifyingglass"
        case .command: "terminal"
        case .web: "globe"
        case .history: "clock.arrow.circlepath"
        case .other: "shippingbox"
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                Text(chat.provider == .ollama ? "Transmis au modèle local dans cette conversation" : "Transmis à \(chat.provider.name) dans cette conversation").font(.app(size: 15, weight: .semibold))
                ForEach(chat.ledger) { d in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: symbol(d.kind)).frame(width: 18).foregroundStyle(Theme.muted)
                        Text(d.title.hasPrefix("/") ? abbreviate(d.title) : d.title).lineLimit(d.kind == .automatic ? 3 : 2).help(d.title).textSelection(.enabled)
                        Spacer(minLength: 12)
                        Text(d.bytes == 0 ? "—" : bytes(d.bytes)).foregroundStyle(Theme.muted).monospacedDigit().fixedSize()
                    }
                }
                Text("S'y ajoutent les instructions standard de l'outil, et ses propres réponses, renvoyées à chaque échange.")
                    .foregroundStyle(Theme.muted).padding(.top, 4)
            }
            .font(.app(size: 13)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct PermissionView: View {
    let request: PermissionRequest, waiting: Int, chat: Chat
    private let change: FileChange?
    init(request: PermissionRequest, waiting: Int, chat: Chat) {
        self.request = request; self.waiting = waiting; self.chat = chat
        change = DiffCache.change(request, chat.directory)
    }
    private var title: String {
        guard let change else { return "\(chat.provider.name) veut utiliser \(request.tool)" }
        let files = request.input["files"] as? [String]
        return "\(chat.provider.name) veut modifier " + (files.map { $0.count > 1 ? "\($0.count) fichiers" : (($0.first ?? "") as NSString).lastPathComponent } ?? (change.path as NSString).lastPathComponent)
    }
    private var consequence: String {
        switch request.tool {
        case "Read":
            let n = (request.input["file_path"] as? String).map(fileSize) ?? 0
            return "Le contenu de ce fichier\(n > 0 ? " (\(bytes(n)))" : "") sera transmis à \(chat.provider.name)."
        case "Grep", "Glob": return "Les noms ou extraits de fichiers trouvés seront transmis à \(chat.provider.name)."
        case "Bash" where chat.provider == .codex: return "La commande s'exécutera isolée dans ce dossier, et son résultat sera transmis à Codex."
        case "Bash": return "La commande s'exécutera sur ton Mac et son résultat sera transmis à \(chat.provider.name). Elle peut lire n'importe quel fichier, secrets compris."
        case "Bash sans isolation": return "La commande a été bloquée. Relancée sans protection, elle pourra lire n'importe quel fichier, secrets compris, et son résultat sera transmis à \(chat.provider.name)."
        case "Réseau": return "Cette commande contactera un serveur extérieur."
        case "Patch": return "Ces fichiers seront modifiés sur ton Mac."
        case "Edit", "Write": return "Ce fichier sera modifié sur ton Mac."
        case "WebSearch", "WebFetch": return "Cette requête quittera ton Mac vers le Web."
        default: return "Le résultat sera transmis à \(chat.provider.name)."
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(title, systemImage: "hand.raised.fill").font(.app(size: 13, weight: .semibold)).foregroundStyle(Theme.warning)
                if let change { ChangeCount(change: change) }
                if waiting > 0 { Text("+\(waiting) en attente").font(.app(size: 12)).foregroundStyle(Theme.muted) }
            }
            if let s = request.summary, s != (change?.path as NSString?)?.lastPathComponent { Text(s).font(.app(size: 12)).foregroundStyle(Theme.muted) }
            if let change {
                Text(abbreviate(change.path)).font(Theme.mono(11.5)).foregroundStyle(Theme.muted).lineLimit(2).truncationMode(.middle).help(change.path).textSelection(.enabled)
                if let n = change.note { Text(n).font(.app(size: 12, weight: .medium)).foregroundStyle(Theme.warning) }
                DiffView(lines: change.lines, height: 250)
            } else { ScrollView {
                Text(request.detail).font(.app(size: 12, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
            .frame(maxHeight: 120).fixedSize(horizontal: false, vertical: true)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 7)) }
            Text(consequence).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Refuser  ⌘⌫") { chat.answer(allow: false) }.buttonStyle(ActionButton())
                Spacer()
                if let g = chat.policy.grant(for: request) {
                    Button(g.label) { chat.answer(allow: true, remember: g) }.buttonStyle(ActionButton()).help("Pour cette conversation seulement")
                }
                Button("Autoriser  ⌘↩") { chat.answer(allow: true) }.buttonStyle(ActionButton(primary: true))
            }
        }
        .padding(14).background(Theme.warning.opacity(0.07))
        .overlay(alignment: .top) { Theme.warning.opacity(0.35).frame(height: 1) }
    }
}

struct MessageView: View {
    let message: Message
    @State private var expanded = false
    var body: some View {
        switch message.role {
        case .user:
            Text(message.text).font(.app(size: 14)).textSelection(.enabled).lineLimit(14)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant: MarkdownView(text: message.text)
        case .tool(let name, let done, let failed):
            VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: failed ? "xmark.circle" : done ? "checkmark.circle" : "circle.dotted").foregroundStyle(failed ? Theme.warning : Theme.accent)
                Text(name).fontWeight(.medium)
                Text(message.text).font(.app(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle).help(message.text)
                if let c = message.change {
                    ChangeCount(change: c)
                    Button(expanded ? "Replier" : "Voir") { expanded.toggle() }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                }
            }
            .font(.app(size: 12)).foregroundStyle(Theme.muted)
            if expanded, let c = message.change { DiffView(lines: c.lines, height: 320) }
            }
        case .info:
            MarkdownView(text: message.text).font(.app(size: 13)).padding(13)
                .background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        case .error:
            Label(message.text, systemImage: "info.circle").font(.app(size: 13)).foregroundStyle(Theme.warning).textSelection(.enabled)
        }
    }
}
