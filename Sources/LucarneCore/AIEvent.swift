import Foundation

public struct PermissionRequest: Identifiable {
    public let id: String
    public let tool: String
    public let summary: String?
    public let input: [String: Any]

    /// Texte intégral de ce qui va être exécuté : jamais tronqué, c'est ce que l'on approuve.
    public var detail: String {
        if tool == "Bash", let c = input["command"] as? String { return c }
        if tool == "Patch", let d = input["diff"] as? String { return d }
        return input.sorted { $0.key < $1.key }.map { k, v in
            if let s = v as? String { return "\(k): \(s)" }
            let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .prettyPrinted])
            return "\(k): " + (d.map { String(decoding: $0, as: UTF8.self) } ?? "\(v)")
        }.joined(separator: "\n")
    }
}

public enum AIEvent {
    case ready(session: String, model: String)
    case models([AIModel])
    case instructions([String])
    case textStart
    /// Réponse complète, en fin de tour.
    case answer(String)
    /// Information sur la conversation, qui ne vient pas de l'IA.
    case info(String)
    case text(String)
    case toolUse(id: String, name: String, summary: String, input: [String: Any] = [:])
    case toolResult(id: String, failed: Bool, bytes: Int)
    case usage([TurnUsage])
    case permission(PermissionRequest)
    case permissionCancelled(String)
    case turnEnded(error: String?)

    /// Traduit une ligne `stream-json` de Claude Code. Les types inconnus sont ignorés.
    public static func parse(_ line: Data) -> [AIEvent] {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = o["type"] as? String else { return [] }
        let isSubagent = o["parent_tool_use_id"] is String
        switch type {
        case "system" where o["subtype"] as? String == "init":
            return [.ready(session: o["session_id"] as? String ?? "", model: o["model"] as? String ?? "")]
        case "system" where o["subtype"] as? String == "compact_boundary":
            let m = o["compact_metadata"] as? [String: Any] ?? [:]
            guard let a = m["pre_tokens"] as? Int, let b = m["post_tokens"] as? Int else { return [.info("Conversation résumée.")] }
            return [.info("Conversation résumée : \(a) → \(b) tokens de contexte.")]
        case "stream_event" where !isSubagent:
            let e = o["event"] as? [String: Any] ?? [:]
            if e["type"] as? String == "content_block_start", (e["content_block"] as? [String: Any])?["type"] as? String == "text" { return [.textStart] }
            if let d = e["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String { return [.text(t)] }
            return []
        case "assistant" where !isSubagent:
            return blocks(o).compactMap { b in
                guard b["type"] as? String == "tool_use" else { return nil }
                let name = b["name"] as? String ?? "?"
                let input = b["input"] as? [String: Any] ?? [:]
                return .toolUse(id: b["id"] as? String ?? "", name: name, summary: summary(input), input: input)
            }
        case "user" where !isSubagent:
            return blocks(o).compactMap { b in
                guard b["type"] as? String == "tool_result" else { return nil }
                return .toolResult(id: b["tool_use_id"] as? String ?? "", failed: b["is_error"] as? Bool ?? false, bytes: size(b["content"]))
            }
        case "control_request":
            guard let id = o["request_id"] as? String, let r = o["request"] as? [String: Any], r["subtype"] as? String == "can_use_tool" else { return [] }
            return [.permission(PermissionRequest(id: id, tool: r["tool_name"] as? String ?? "?", summary: r["description"] as? String,
                                                  input: r["input"] as? [String: Any] ?? [:]))]
        case "control_cancel_request":
            return [.permissionCancelled(o["request_id"] as? String ?? "")]
        case "result":
            let used = TurnUsage.claude(o), usage = used.isEmpty ? [] : [AIEvent.usage(used)]
            guard o["is_error"] as? Bool == true || (o["subtype"] as? String ?? "success") != "success" else {
                let whole = (o["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return usage + (whole.isEmpty ? [] : [.answer(whole)]) + [.turnEnded(error: nil)]
            }
            let msg = (o["result"] as? String) ?? (o["errors"] as? [String])?.joined(separator: "\n") ?? "Claude s'est arrêté (\(o["subtype"] as? String ?? "erreur"))."
            return usage + [.turnEnded(error: msg)]
        default: return []
        }
    }

    private static func blocks(_ o: [String: Any]) -> [[String: Any]] { (o["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? [] }

    /// Taille de ce qui est renvoyé à Claude, texte ou image.
    private static func size(_ content: Any?) -> Int {
        if let s = content as? String { return s.utf8.count }
        guard let list = content as? [[String: Any]] else { return 0 }
        return list.reduce(0) { $0 + (($1["text"] as? String)?.utf8.count ?? (($1["source"] as? [String: Any])?["data"] as? String).map { $0.utf8.count * 3 / 4 } ?? 0) }
    }

    static func summary(_ input: [String: Any]) -> String {
        for k in ["command", "file_path", "pattern", "query", "url", "path", "description", "skill"] {
            if let s = input[k] as? String { return s.replacingOccurrences(of: "\n", with: " ") }
        }
        return ""
    }
}
