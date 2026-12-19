import Foundation

/// Modèle proposé par une IA, tel que l'outil installé le décrit : rien n'est figé dans Lucarne.
public struct AIModel: Identifiable, Equatable, Codable, Sendable {
    /// Vide : le modèle par défaut de l'outil.
    public let id: String
    public let name: String
    public let efforts: [String]
    /// Version précédente, toujours disponible.
    public let older: Bool
    public init(id: String, name: String, efforts: [String] = [], older: Bool = false) { self.id = id; self.name = name; self.efforts = efforts; self.older = older }

    public static func effortName(_ e: String) -> String {
        ["none": "Aucun", "minimal": "Minimal", "low": "Faible", "medium": "Moyen", "high": "Élevé", "xhigh": "Très élevé", "max": "Maximum"][e] ?? e.capitalized
    }

    /// Utilisé tant que l'outil n'a pas répondu.
    public static let claudeFallback = [AIModel(id: "", name: "Par défaut"), AIModel(id: "opus", name: "Opus"), AIModel(id: "sonnet", name: "Sonnet"), AIModel(id: "haiku", name: "Haiku")]

    static func claude(_ list: [[String: Any]]) -> [AIModel] {
        // « Opus 5.5 · Pour … » : la version est parfois seulement dans la description.
        func name(_ m: [String: Any]) -> String? {
            let parts = (m["description"] as? String ?? "").components(separatedBy: " · ")
            return parts.count > 1 ? parts[0] : m["displayName"] as? String
        }
        let byDefault = list.first { $0["value"] as? String == "default" }?["resolvedModel"] as? String
        return list.compactMap { m in
            guard let id = m["value"] as? String else { return nil }
            let efforts = m["supportedEffortLevels"] as? [String] ?? []
            if id == "default" {
                let real = list.first { $0["value"] as? String != "default" && $0["resolvedModel"] as? String == byDefault }.flatMap(name)
                return AIModel(id: "", name: "Par défaut" + (real.map { " (\($0))" } ?? ""), efforts: efforts)
            }
            return AIModel(id: id, name: name(m) ?? id, efforts: efforts, older: m["overflow"] as? Bool ?? false)
        }
    }

    static func codex(_ list: [[String: Any]]) -> [AIModel] {
        func efforts(_ m: [String: Any]) -> [String] { (m["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String } }
        let shown = list.filter { $0["hidden"] as? Bool != true }
        // Le modèle par défaut peut venir de la configuration de Codex : on ne prétend pas savoir lequel.
        return [AIModel(id: "", name: "Par défaut", efforts: shown.first { $0["isDefault"] as? Bool == true }.map(efforts) ?? [])]
            + shown.compactMap { m in (m["model"] as? String).map { AIModel(id: $0, name: m["displayName"] as? String ?? $0, efforts: efforts(m)) } }
    }

    static func ollama(_ names: [String]) -> [AIModel] {
        [AIModel(id: "", name: "Par défaut" + (names.first.map { " (\($0))" } ?? ""))] + names.map { AIModel(id: $0, name: $0) }
    }
}

extension AIProvider {
    /// Numéro de version de l'outil installé. À appeler hors de la file principale.
    public func version() -> String? {
        guard let exe = executable else { return nil }
        let s = String(decoding: CLI.run(exe, ["--version"]).output, as: UTF8.self)
        return s.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression).map { String(s[$0]) }
    }

    /// Modèles et niveaux d'effort, demandés à l'outil sans envoyer de message. À appeler hors de la file principale.
    /// `complete` (Claude) : laisse l'outil consulter Anthropic pour lister aussi les versions précédentes.
    /// Il ne le fait que si sa télémétrie est permise : elle l'est pour cette seule demande, lancée par l'utilisateur.
    public func catalog(complete: Bool = false) -> [AIModel]? {
        guard let exe = executable else { return nil }
        switch self {
        case .ollama: return OllamaChat.models().map(AIModel.ollama)
        case .claude:
            let o = ask(exe, Self.claudeQuery,
                        [["type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]]], complete: complete) { $0["type"] as? String == "control_response" }
            return (((o?["response"] as? [String: Any])?["response"] as? [String: Any])?["models"] as? [[String: Any]]).map(AIModel.claude)
        case .codex:
            let start = CodexProtocol(options: AIOptions(mode: .question, directory: "/")).start().prefix(2)
            let o = ask(exe, CodexProtocol.arguments(.question), start + [["id": "models", "method": "model/list", "params": [String: Any]()]]) { $0["id"] as? String == "models" }
            return ((o?["result"] as? [String: Any])?["data"] as? [[String: Any]]).map(AIModel.codex)
        }
    }

    /// Une session muette : ni réglages, ni connecteurs, ni outils, ni trace sur le disque.
    static let claudeQuery = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--setting-sources", "", "--strict-mcp-config", "--tools", "", "--no-session-persistence"]

    func ask(_ exe: String, _ args: [String], _ messages: [[String: Any]], complete: Bool = false, directory: String = NSTemporaryDirectory(), until match: @escaping ([String: Any]) -> Bool) -> [String: Any]? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let done = DispatchSemaphore(value: 0)
        var found: [String: Any]?
        guard let p = try? LineProcess(executable: exe, arguments: args, directory: directory, without: complete ? ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY"] : [], onLine: { d in
            if found == nil, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], match(o) { found = o; done.signal() }
        }, onExit: { _, _ in done.signal() }) else { return nil }
        messages.forEach(p.send)
        _ = done.wait(timeout: .now() + 15)
        p.stop()
        return DispatchQueue.main.sync { found }
    }
}
