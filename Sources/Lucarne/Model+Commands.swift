import AppKit
import LucarneCore
import Observation

/// Commandes de Claude Code par dossier, demandées quand l'utilisateur tape « / ».
@Observable final class CommandCatalog {
    static let shared = CommandCatalog()
    private(set) var found: [String: [SlashCommand]] = [:]
    private(set) var loading: Set<String> = []
    @ObservationIgnored private var fresh: [String: (sources: [String], at: Date)] = [:]
    @ObservationIgnored private var waiting: [String: [() -> Void]] = [:]

    /// Relue au plus toutes les 30 s : une compétence ajoutée entre-temps apparaît. L'ancienne liste reste affichée en attendant.
    func load(_ o: AIOptions, _ done: @escaping () -> Void = {}) {
        let dir = o.directory
        if let f = fresh[dir], f.sources == o.sources, -f.at.timeIntervalSinceNow < 30 { return done() }
        waiting[dir, default: []].append(done)
        guard loading.insert(dir).inserted else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let c = AIProvider.claude.commands(o)
            DispatchQueue.main.async {
                self.loading.remove(dir)
                if let c { self.found[dir] = c; self.fresh[dir] = (o.sources, .now) }
                self.waiting.removeValue(forKey: dir)?.forEach { $0() }
            }
        }
    }
}

extension Chat {
    private var fromClaude: [SlashCommand] {
        mode == .agent && provider == .claude ? CommandCatalog.shared.found[workingDirectory] ?? [] : []
    }
    var commands: [SlashCommand] { SlashCommand.native + fromClaude }
    var loadingCommands: Bool { mode == .agent && provider == .claude && CommandCatalog.shared.loading.contains(workingDirectory) }

    func loadCommands() { if mode == .agent, provider == .claude { CommandCatalog.shared.load(commandOptions) } }

    /// Choix proposés pour ce qui est tapé : une commande, puis l'argument de /model et /effort.
    var suggestions: [SlashCommand] {
        guard !commandsHidden, draft.hasPrefix("/"), !draft.contains("\n") else { return [] }
        guard let space = draft.firstIndex(of: " ") else { return SlashCommand.matches(commands, String(draft.dropFirst())) }
        let typed = draft[draft.index(after: space)...].lowercased()
        let options: [SlashCommand] = switch draft[..<space] {
        case "/model": (catalogs[provider] ?? []).map { SlashCommand("model " + ($0.id.isEmpty ? "défaut" : $0.id), $0.name) }
        case "/effort": [SlashCommand("effort défaut", "Par défaut")] + selectedModel(provider, mode).efforts.map { SlashCommand("effort " + $0, AIModel.effortName($0)) }
        default: []
        }
        return options.filter { typed.isEmpty || $0.name.dropFirst(draft[..<space].count).lowercased().contains(typed) || $0.detail.lowercased().contains(typed) }
    }
    var highlighted: SlashCommand? { let s = suggestions; return s.isEmpty ? nil : s[min(commandIndex, s.count - 1)] }

    func inform(_ t: String) { messages.append(Message(role: .info, text: t)) }
}

extension Model {
    /// Entrée sur une suggestion : l'exécute, ou la complète si un argument est indispensable.
    func choose(_ s: SlashCommand, _ c: Chat, run: Bool) {
        c.draft = "/" + s.name + (run && !s.hint.hasPrefix("<") ? "" : " ")
        if run, !s.hint.hasPrefix("<") { c.commandsHidden = true; send(c) }
    }

    /// Vrai si Lucarne a réalisé la commande : rien n'est alors transmis à l'IA.
    func runNative(_ text: String, _ c: Chat) -> Bool {
        guard let (name, arg) = SlashCommand.split(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let command = SlashCommand.native.first(where: { $0.name == name || $0.aliases.contains(name) }) else { return false }
        let p = c.provider, m = c.mode
        c.draft = ""
        switch command.name {
        case "copy":
            let answers = c.messages.filter { if case .assistant = $0.role { !$0.text.isEmpty } else { false } }, n = Int(arg) ?? 1
            guard n >= 1, n <= answers.count else { c.inform(answers.isEmpty ? "Aucune réponse à copier." : "Il n'y a que \(answers.count) réponse\(answers.count > 1 ? "s" : "")."); break }
            copyToClipboard(answers[answers.count - n].text)
            c.inform(n == 1 ? "Dernière réponse copiée." : "Réponse copiée, la n° \(n) en partant de la fin.")
        case "usage":
            UsageCenter.shared.refresh(p, force: true) { c.inform(UsageCenter.shared.report(p)) }
        case "skills":
            guard p == .claude, m == .agent else { c.inform("Les compétences sont celles de Claude Code, en mode Agent."); break }
            CommandCatalog.shared.load(c.commandOptions) {
                func list(_ o: SlashCommand.Origin) -> String { c.commands.filter { $0.origin == o }.map { "- **/\($0.name)** : \($0.detail.prefix(140))" }.joined(separator: "\n") }
                let own = list(.skill)
                c.inform("### Compétences et commandes ajoutées\n" + (own.isEmpty ? "Aucune." : own) + "\n### Intégrées à Claude Code\n" + list(.claude))
            }
        case "model":
            let all = c.catalogs[p] ?? []
            let q = arg.lowercased()
            if q.isEmpty { c.inform("Modèle : **\(c.selectedModel(p, m).name)**. Pour en changer : /model puis son nom."); break }
            guard let x = ["défaut", "default"].contains(q) ? AIModel(id: "", name: "par défaut") : all.first(where: { $0.id.lowercased() == q || $0.name.lowercased() == q }) ?? all.first(where: { $0.name.lowercased().contains(q) }) else {
                c.inform("Modèle inconnu : \(arg). Disponibles : " + all.map(\.name).joined(separator: ", ") + "."); break
            }
            c.set(model: x.id.isEmpty ? nil : x.id, p, m)
            c.inform("Modèle : **\(x.name)**, dès le prochain message.")
        case "effort":
            let all = c.selectedModel(p, m).efforts, q = arg.lowercased()
            if all.isEmpty { c.inform("Ce modèle n'a pas de réglage d'effort."); break }
            if q.isEmpty { c.inform("Effort : **\(c.selectedEffort(p, m).map(AIModel.effortName) ?? "Par défaut")**. Choix : " + all.map(AIModel.effortName).joined(separator: ", ") + "."); break }
            let auto = ["défaut", "default", "auto"].contains(q), e = all.first { $0 == q || AIModel.effortName($0).lowercased() == q }
            guard auto || e != nil else { c.inform("Effort inconnu : \(arg). Choix : " + all.map(AIModel.effortName).joined(separator: ", ") + "."); break }
            c.set(effort: e, p, m)
            c.inform("Effort : **\(e.map(AIModel.effortName) ?? "Par défaut")**, dès le prochain message.")
        case "clear":
            if c.busy { c.inform("L'IA travaille encore : arrête-la d'abord avec ⌘."); break }
            c.reset(mode: m, directory: c.directory)
        case "resume": screen = .search; query = ""; filter = .conversations; show()
        case "config": settingsTab = .ai; openSettings(); show()
        default:
            func list(_ o: SlashCommand.Origin) -> String { c.commands.filter { $0.origin == o }.map { "- **/\($0.name)**\($0.hint.isEmpty ? "" : " " + $0.hint) : \($0.detail.prefix(140))" }.joined(separator: "\n") }
            func answer() {
                let more = list(.claude)
                c.inform("### Lucarne\n" + list(.lucarne) + (more.isEmpty ? "" : "\n### Claude Code\n" + more + "\n\nTes compétences : /skills"))
            }
            if m == .agent, p == .claude { CommandCatalog.shared.load(c.commandOptions, answer) } else { answer() }
        }
        return true
    }
}
