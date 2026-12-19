import AppKit
import LucarneCore
import Observation

struct Message: Identifiable {
    enum Role { case user, assistant, tool(String, done: Bool, failed: Bool), error, info }
    let id = UUID()
    var role: Role
    var text: String
    var toolID: String? = nil
    /// Modification de fichier, calculée avant qu'elle ne soit faite.
    var change: FileChange? = nil
}

/// Réglages d'IA, distincts pour chaque fournisseur et pour les questions ou l'agent.
@Observable final class AIPreferences {
    static let shared = AIPreferences()
    private var values: [String: String] = [:]
    private let store = UserDefaults.standard

    private func read(_ key: String, _ old: String? = nil) -> String? {
        let s = values[key] ?? store.string(forKey: key) ?? old.flatMap { store.string(forKey: $0) }
        return s?.isEmpty == false ? s : nil
    }
    // Une chaîne vide veut dire « par défaut » : elle masque le réglage des versions précédentes.
    private func write(_ key: String, _ v: String?) { values[key] = v ?? ""; store.set(v ?? "", forKey: key) }

    func model(_ p: AIProvider, _ m: AIOptions.Mode) -> String? { read("ai.\(p.rawValue).\(m.rawValue).model", p == .claude ? "model" : "model." + p.rawValue) }
    func effort(_ p: AIProvider, _ m: AIOptions.Mode) -> String? { read("ai.\(p.rawValue).\(m.rawValue).effort") }
    func set(model: String?, _ p: AIProvider, _ m: AIOptions.Mode) { write("ai.\(p.rawValue).\(m.rawValue).model", model) }
    func set(effort: String?, _ p: AIProvider, _ m: AIOptions.Mode) { write("ai.\(p.rawValue).\(m.rawValue).effort", effort) }

    var web: Bool { get { read("ai.web") != "non" } set { write("ai.web", newValue ? nil : "non") } }
    var instructions: String { get { read("ai.instructions") ?? "" } set { write("ai.instructions", newValue) } }
}

/// Modèles de chaque IA, partagés par toutes les conversations.
@Observable final class AICatalog {
    static let shared = AICatalog()
    /// Dernières listes reçues, gardées pour afficher les noms dès l'ouverture.
    private(set) var models: [AIProvider: [AIModel]] = {
        var out: [AIProvider: [AIModel]] = [.claude: AIModel.claudeFallback]
        for p in AIProvider.allCases {
            if let d = UserDefaults.standard.data(forKey: "catalog." + p.rawValue), let c = try? JSONDecoder().decode([AIModel].self, from: d) { out[p] = c }
        }
        return out
    }()
    private(set) var loadingOlder = false
    @ObservationIgnored private var loaded: Set<AIProvider> = []

    /// Demande une fois la liste des modèles à l'outil.
    func load(_ p: AIProvider) {
        guard loaded.insert(p).inserted else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let c = p.catalog()
            DispatchQueue.main.async { if let c { self.store(c, p) } else { self.loaded.remove(p) } }
        }
    }

    func store(_ c: [AIModel], _ p: AIProvider) {
        loaded.insert(p)
        // La liste courte de Claude ne cite pas les versions précédentes : on garde celles déjà demandées.
        let older = (models[p] ?? []).filter { o in o.older && !c.contains { $0.id == o.id } }
        let all = p == .claude ? c + older : c
        models[p] = all
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: "catalog." + p.rawValue)
    }

    /// Les listes seront redemandées aux outils.
    func clear() {
        loaded = []; models = [.claude: AIModel.claudeFallback]
        for p in AIProvider.allCases { UserDefaults.standard.removeObject(forKey: "catalog." + p.rawValue) }
    }

    func loadOlder() {
        guard !loadingOlder else { return }
        loadingOlder = true
        DispatchQueue.global(qos: .userInitiated).async {
            let c = AIProvider.claude.catalog(complete: true)
            DispatchQueue.main.async { self.loadingOlder = false; if let c { self.store(c, .claude) } }
        }
    }
}

/// Projets dont l'utilisateur a accepté les réglages, tels qu'ils étaient à ce moment-là.
enum TrustedProjects {
    private static var all: [String: String] { get { UserDefaults.standard.dictionary(forKey: "trustedProjects") as? [String: String] ?? [:] } set { UserDefaults.standard.set(newValue, forKey: "trustedProjects") } }
    static func contains(_ dir: String, _ t: ProjectTrust) -> Bool { !t.risks.isEmpty && all[dir] == t.fingerprint }
    static func set(_ dir: String, _ t: ProjectTrust, _ on: Bool) { all[dir] = on ? t.fingerprint : nil }
}

@Observable final class Chat {
    var messages: [Message] = []
    var pending: [PermissionRequest] = []
    var busy = false
    var mode: AIOptions.Mode = .question
    var directory: String
    var attachments: [String] = []
    private(set) var provider = UserDefaults.standard.string(forKey: "provider").flatMap(AIProvider.init) ?? .claude
    var preferences: AIPreferences { .shared }
    var catalogs: [AIProvider: [AIModel]] { AICatalog.shared.models }
    var draft = "" { didSet { if draft != oldValue { commandIndex = 0; commandsHidden = false } } }
    var commandIndex = 0
    var commandsHidden = false
    /// Un réglage a changé pendant une réponse : l'outil est relancé après elle.
    @ObservationIgnored private var stale = false
    private(set) var actualModel = ""
    private(set) var session: String?

    @ObservationIgnored private var process: AIProcess?
    @ObservationIgnored private var history: [(isUser: Bool, text: String)] = []
    @ObservationIgnored private var webAllowed = true
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var interrupted = false
    @ObservationIgnored private var idle: DispatchWorkItem?
    private(set) var policy: AccessPolicy
    /// Tout ce qui est parti vers l'IA dans cette conversation.
    private(set) var ledger: [Disclosure] = []
    var showLedger = false
    var sentBytes: Int { ledger.reduce(0) { $0 + $1.bytes } }
    @ObservationIgnored var needsAttention: () -> Void = {}

    static let neutralDirectory: String = {
        let d = supportDirectory.appendingPathComponent("Questions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.path
    }()

    init() {
        directory = Self.neutralDirectory
        policy = AccessPolicy(mode: .question, folder: Self.neutralDirectory)
        Self.open.add(self)
    }

    func selectedModel(_ p: AIProvider, _ m: AIOptions.Mode) -> AIModel {
        let id = preferences.model(p, m) ?? ""
        return catalogs[p]?.first { $0.id == id } ?? AIModel(id: id, name: id.isEmpty ? "Par défaut" : id)
    }
    /// Effort choisi, s'il existe pour le modèle choisi.
    func selectedEffort(_ p: AIProvider, _ m: AIOptions.Mode) -> String? {
        preferences.effort(p, m).flatMap { selectedModel(p, m).efforts.contains($0) ? $0 : nil }
    }

    func set(model: String?, _ p: AIProvider, _ m: AIOptions.Mode) { preferences.set(model: model, p, m); applyPreferences() }
    func set(effort: String?, _ p: AIProvider, _ m: AIOptions.Mode) { preferences.set(effort: effort, p, m); applyPreferences() }
    /// Les conversations ouvertes continuent : leur prochain message part avec les nouveaux réglages.
    func applyPreferences() { for c in Self.open.allObjects { if c.busy { c.stale = true } else { c.closeProcess() } } }
    @ObservationIgnored private static let open = NSHashTable<Chat>.weakObjects()

    /// Première demande, pour nommer la fenêtre d'un agent.
    var title: String { messages.first { if case .user = $0.role { true } else { false } }?.text.split(separator: "\n").first.map { String($0.prefix(80)) } ?? "Agent" }
    var state: String { !pending.isEmpty ? "attend ton accord" : busy ? "travaille…" : "terminé" }

    /// Changer d'IA ouvre une nouvelle conversation : rien de la précédente n'est transmis au nouveau fournisseur.
    func use(_ p: AIProvider, remember: Bool = true) {
        if remember { UserDefaults.standard.set(p.rawValue, forKey: "provider") }
        guard p != provider else { return }
        provider = p
        reset(mode: p.supportsAgent ? mode : .question, directory: directory)
    }

    var isEmpty: Bool { messages.isEmpty }
    /// Vrai dès qu'un message est parti ; consulter /skills ou /usage ne compte pas.
    var started: Bool { session != nil || messages.contains { if case .user = $0.role { true } else { false } } }
    var workingDirectory: String { mode == .question ? Self.neutralDirectory : directory }

    func reset(mode: AIOptions.Mode = .question, directory: String? = nil) {
        stop()
        messages = []; pending = []; attachments = []; session = nil; actualModel = ""; ledger = []; showLedger = false
        history = []; webAllowed = true
        self.mode = provider.supportsAgent ? mode : .question
        self.directory = directory ?? NSHomeDirectory()
        policy = AccessPolicy(mode: mode, folder: workingDirectory)
    }

    /// Change un réglage en gardant la conversation : le prochain envoi relance l'outil et reprend la session.
    func reconfigure(_ change: () -> Void) {
        let before = workingDirectory
        stop()
        let oldMode = mode
        change()
        if mode != oldMode || workingDirectory != before { policy = AccessPolicy(mode: mode, folder: workingDirectory) }
        // Une session Claude Code est liée à son dossier.
        if workingDirectory != before, session != nil {
            session = nil
            messages.append(Message(role: .error, text: "Nouveau contexte : \(provider.name) ne voit plus les messages précédents."))
        }
    }

    func resume(_ s: ClaudeSession) {
        use(.claude, remember: false)
        reset(mode: s.directory == Self.neutralDirectory ? .question : .agent, directory: s.directory)
        session = s.id
        messages = ClaudeSessions.transcript(s.file).map { Message(role: $0.isUser ? .user : .assistant, text: $0.text) }
        ledger = [Disclosure(.history, "Conversation reprise, au moins les derniers échanges affichés", bytes: messages.reduce(0) { $0 + $1.text.utf8.count })]
    }

    func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        var full = text
        var sent = full, files: [Disclosure] = []
        if !attachments.isEmpty {
            full += "\n\nFichiers joints :\n" + attachments.map { "- " + $0 }.joined(separator: "\n")
            if provider == .claude { sent = full } else {
                // Codex et Ollama n'ont pas accès au disque en mode Question : le texte est inclus dans le message.
                do {
                    for p in attachments {
                        let t = try Attachment.text(p)
                        sent += "\n\n--- Fichier joint : \((p as NSString).lastPathComponent) ---\n" + t
                        files.append(Disclosure(.file, p, bytes: t.utf8.count))
                    }
                } catch { return fail(error.localizedDescription) }
            }
            policy.share(attachments)
            attachments = []
            // Une recherche Web pourrait citer un fichier : elle est coupée pour la suite.
            if provider == .codex, webAllowed { webAllowed = false; closeProcess() }
        }
        messages.append(Message(role: .user, text: full))
        busy = true; needsAttention()
        if process == nil, !launch() { busy = false; return }
        if !ledger.contains(where: { $0.kind == .automatic }) {
            ledger.append(Disclosure(.automatic, provider.automaticContext, bytes: 0))
            let own = preferences.instructions
            if !own.isEmpty { ledger.append(Disclosure(.instructions, "Ta consigne personnelle", bytes: own.utf8.count)) }
            if mode == .agent, provider == .claude { ledger += Disclosure.instructions(for: workingDirectory, sources: agentOptions().sources) }
        }
        ledger.append(Disclosure(.message, String(full.prefix(200)).replacingOccurrences(of: "\n", with: " "), bytes: full.utf8.count))
        ledger += files
        idle?.cancel()
        process?.send(text: sent)
        history.append((true, sent))
    }

    /// Si la liste n'est pas encore arrivée, on fait confiance au réglage, choisi dans cette même liste.
    private var wantedEffort: String? {
        selectedModel(provider, mode).efforts.isEmpty && catalogs[provider]?.contains { !$0.efforts.isEmpty } != true ? preferences.effort(provider, mode) : selectedEffort(provider, mode)
    }

    /// Options de l'agent dans ce dossier, réglages du projet examinés à chaque lancement.
    private func agentOptions() -> (sources: [String], trusted: Bool) {
        let t = ProjectTrust(directory: workingDirectory), ok = TrustedProjects.contains(workingDirectory, t)
        return (t.sources(trusted: ok), ok)
    }
    var commandOptions: AIOptions {
        var o = AIOptions(mode: .agent, directory: workingDirectory); o.sources = agentOptions().sources; return o
    }

    private func launch() -> Bool {
        guard provider.executable != nil else { fail("\(provider.name) n'est pas installé. Ouvre les réglages (⌘,) pour choisir une IA."); return false }
        generation += 1
        let g = generation
        var options = AIOptions(mode: mode, directory: workingDirectory, model: preferences.model(provider, mode), effort: wantedEffort,
                          instructions: preferences.instructions.isEmpty ? nil : preferences.instructions, resume: session, web: webAllowed && preferences.web)
        if mode == .agent, provider == .claude { (options.sources, options.trusted) = agentOptions() }
        do {
            process = try provider.open(
                options, history: history,
                onEvent: { [weak self] e in if let self, self.generation == g { self.handle(e) } },
                onExit: { [weak self] code, err in
                    guard let self, self.generation == g else { return }
                    self.process = nil; self.pending = []
                    if self.busy { self.busy = false; self.fail(err.isEmpty ? "\(self.provider.name) s'est arrêté (code \(code))." : err) }
                })
            return true
        } catch { fail("Impossible de lancer \(provider.name) dans \(workingDirectory) : \(error.localizedDescription)"); return false }
    }

    private func fail(_ s: String) { messages.append(Message(role: .error, text: s)) }

    private func handle(_ e: AIEvent) {
        switch e {
        case .ready(let s, let m): session = s.isEmpty ? nil : s; actualModel = m
        case .models(let list): AICatalog.shared.store(list, provider)
        case .instructions(let paths): for p in paths where !ledger.contains(where: { $0.title == p }) { ledger.append(Disclosure(.instructions, p, bytes: fileSize(p))) }
        case .usage(let u): UsageCenter.shared.record(u, provider, mode)
        case .answer(let t): messages.append(Message(role: .assistant, text: t))
        case .info(let t): messages.append(Message(role: .info, text: t))
        case .textStart: messages.append(Message(role: .assistant, text: ""))
        case .text(let t):
            if let l = messages.last, case .assistant = l.role { messages[messages.count - 1].text += t }
            else { messages.append(Message(role: .assistant, text: t)) }
        case .toolUse(let id, let name, let summary, let input):
            messages.append(Message(role: .tool(name, done: false, failed: false), text: summary, toolID: id, change: FileChange(tool: name, input: input, directory: workingDirectory)))
        case .toolResult(let id, let failed, let bytes):
            if let i = messages.lastIndex(where: { $0.toolID == id }), case .tool(let n, _, _) = messages[i].role {
                ledger.append(.tool(n, messages[i].text, bytes: bytes))
                messages[i].role = .tool(n, done: true, failed: failed)
            }
        case .permission(let r):
            if policy.allows(r) { process?.answer(r, allow: true) }
            else { pending.append(r); needsAttention() }
        case .permissionCancelled(let id): pending.removeAll { $0.id == id }
        case .turnEnded(let error):
            busy = false; pending = []
            if interrupted { fail("Interrompu.") } else if let error { fail(error) }
            interrupted = false
            if case .assistant? = messages.last?.role, let t = messages.last?.text { history.append((false, t)) }
            if stale { stale = false; closeProcess() } else { closeWhenIdle() }
            needsAttention()
        }
    }

    func answer(allow: Bool, remember: AccessPolicy.Grant? = nil) {
        guard !pending.isEmpty else { return }
        process?.answer(pending.removeFirst(), allow: allow)
        if allow, let remember {
            policy.allow(remember)
            // Les demandes déjà en attente peuvent être couvertes par cet accord.
            for r in pending where policy.allows(r) { process?.answer(r, allow: true) }
            pending.removeAll(where: policy.allows)
        }
        needsAttention()
    }

    /// Après 5 minutes sans échange, l'outil est fermé. Le prochain message reprend la conversation.
    private func closeProcess() { generation += 1; process?.stop(); process = nil }

    private func closeWhenIdle() {
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            self.closeProcess()
        }
        idle?.cancel(); idle = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: w)
    }

    func interrupt() {
        guard busy else { return }
        interrupted = true
        for r in pending { process?.answer(r, allow: false) }
        pending = []
        process?.interrupt()
        needsAttention()
    }

    func stop() {
        generation += 1; interrupted = false; stale = false; idle?.cancel()
        process?.stop(); process = nil
        busy = false; pending = []
        needsAttention()
    }

    var lastAnswer: String? { messages.last { if case .assistant = $0.role { !$0.text.isEmpty } else { false } }?.text }
}

let supportDirectory: URL = {
    // Pour les essais de développement : LUCARNE_DATA=/dossier, sans toucher aux vraies données.
    if let d = ProcessInfo.processInfo.environment["LUCARNE_DATA"] { return URL(fileURLWithPath: d, isDirectory: true) }
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Lucarne", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return u
}()
