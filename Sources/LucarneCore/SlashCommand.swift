import Foundation

/// Commande tapée avec « / » dans une conversation.
public struct SlashCommand: Identifiable, Equatable, Sendable {
    /// lucarne : réalisée par l'app. claude : intégrée à Claude Code. skill : compétence ou commande ajoutée.
    public enum Origin: Sendable { case lucarne, claude, skill }
    public let name: String, detail: String, hint: String, aliases: [String], origin: Origin
    public var id: String { name }
    public init(_ name: String, _ detail: String, hint: String = "", aliases: [String] = [], origin: Origin = .lucarne) {
        self.name = name; self.detail = detail; self.hint = hint; self.aliases = aliases; self.origin = origin
    }

    /// Claude Code ne fournit pas celles-ci hors de son terminal : Lucarne les réalise, pour toutes les IA.
    public static let native = [
        SlashCommand("copy", "Copier la dernière réponse", hint: "[n]"),
        SlashCommand("usage", "Limites du compte et utilisation dans Lucarne", aliases: ["cost", "stats"]),
        SlashCommand("skills", "Compétences disponibles dans ce dossier"),
        SlashCommand("model", "Changer de modèle", hint: "<modèle>"),
        SlashCommand("effort", "Changer l'effort de réflexion", hint: "<niveau>"),
        SlashCommand("clear", "Vider la conversation et repartir à neuf", aliases: ["reset", "new"]),
        SlashCommand("resume", "Reprendre une conversation passée"),
        SlashCommand("config", "Ouvrir les réglages", aliases: ["settings"]),
        SlashCommand("help", "Toutes les commandes"),
    ]

    /// Sans effet ici : propres au terminal, internes, ou dépendantes d'outils que Lucarne ne donne pas à l'agent.
    private static let hidden: Set<String> = ["agents", "auto-mode-setup", "autocompact", "color", "output-style", "fast", "focus", "heapdump", "mcp", "workflow-launch-exec",
        "reload-plugins", "reload-skills", "rename", "usage-credits", "extra-usage", "list-agents", "loop", "schedule", "batch", "goal", "plugin-authoring"]
    private static let french = ["compact": "Résumer la conversation pour libérer du contexte", "context": "Place occupée dans le contexte",
        "code-review": "Chercher les bugs dans les changements en cours", "security-review": "Revue de sécurité des changements en cours",
        "simplify": "Simplifier le code modifié sans changer son comportement", "init": "Créer un CLAUDE.md qui décrit le projet",
        "recap": "Résumer la session en une ligne", "verify": "Vérifier qu'un changement fonctionne", "debug": "Enquêter sur un problème de session",
        "run": "Lancer l'app du projet", "doctor": "Vérifier l'installation de Claude Code", "insights": "Rapport sur tes sessions Claude Code"]

    static func claude(_ list: [[String: Any]]) -> [SlashCommand] {
        let taken = Set(native.flatMap { [$0.name] + $0.aliases })
        return list.compactMap { c in
            guard let name = c["name"] as? String, !name.hasPrefix("_"), !hidden.contains(name), !taken.contains(name) else { return nil }
            let builtin = c["builtin"] as? Bool == true
            let text = (builtin ? french[name] : nil) ?? c["menuDescription"] as? String ?? c["description"] as? String ?? ""
            return SlashCommand(name, text.replacingOccurrences(of: "\n", with: " "), hint: c["argumentHint"] as? String ?? "", aliases: c["aliases"] as? [String] ?? [],
                                origin: builtin ? .claude : .skill)
        }
    }

    /// « /model opus » → ("model", "opus"). `nil` pour un chemin ou un texte ordinaire.
    public static func split(_ s: String) -> (name: String, argument: String)? {
        guard s.hasPrefix("/") else { return nil }
        let parts = s.dropFirst().split(maxSplits: 1, omittingEmptySubsequences: false) { $0.isWhitespace }
        guard let n = parts.first, !n.isEmpty, !n.contains("/") else { return nil }
        return (n.lowercased(), parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "")
    }

    public static func matches(_ list: [SlashCommand], _ typed: String) -> [SlashCommand] {
        let q = typed.lowercased()
        func rank(_ c: SlashCommand) -> Int? {
            if c.name == q { return 0 }
            if c.name.hasPrefix(q) { return 1 }
            if c.aliases.contains(where: { $0.hasPrefix(q) }) { return 2 }
            return q.count > 1 && c.name.contains(q) ? 3 : nil
        }
        return list.enumerated().compactMap { i, c in rank(c).map { ($0, i, c) } }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}

extension AIProvider {
    /// Commandes et compétences de Claude Code dans un dossier, sans envoyer de message. À appeler hors de la file principale.
    public func commands(_ o: AIOptions) -> [SlashCommand]? {
        guard self == .claude, let exe = executable else { return nil }
        var quiet = o; quiet.trusted = false   // lister ne doit rien lancer, même pour un projet de confiance
        let r = ask(exe, ClaudeProcess.arguments(quiet) + ["--no-session-persistence"], [["type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]]],
                    directory: o.directory) { $0["type"] as? String == "control_response" }
        return (((r?["response"] as? [String: Any])?["response"] as? [String: Any])?["commands"] as? [[String: Any]]).map(SlashCommand.claude)
    }
}
