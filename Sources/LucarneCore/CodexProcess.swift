import Foundation

/// Codex piloté par `codex app-server` (JSON-RPC, protocole encore marqué expérimental par OpenAI ; testé avec la 0.179).
public final class CodexProcess: AIProcess {
    private var line: LineProcess!
    private var rpc: CodexProtocol

    public init(executable: String, options: AIOptions, onEvent: @escaping (AIEvent) -> Void, onExit: @escaping (Int32, String) -> Void) throws {
        rpc = CodexProtocol(options: options)
        line = try LineProcess(executable: executable, arguments: CodexProtocol.arguments(options.mode), directory: options.directory, onLine: { [weak self] d in
            guard let self, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let (events, replies) = self.rpc.receive(o)
            replies.forEach(self.line.send)
            events.forEach(onEvent)
        }, onExit: onExit)
        rpc.start().forEach(line.send)
    }

    public func send(text: String) { rpc.send(text).forEach(line.send) }
    public func interrupt() { rpc.interrupt().forEach(line.send) }
    public func answer(_ r: PermissionRequest, allow: Bool) { rpc.answer(r.id, allow: allow).forEach(line.send) }
    public func stop() { line.stop() }
}

/// Traduction du protocole, sans entrée-sortie : testable seule.
struct CodexProtocol {
    typealias Message = [String: Any]
    let options: AIOptions
    private var thread: String?
    private var turn: String?
    private var queued: [String] = []
    private var requests: [String: Any] = [:]             // identifiant affiché → identifiant JSON-RPC
    private var patches: [String: [Message]] = [:]
    private var model = "codex"
    private var pendingUsage = TurnUsage(model: "codex")
    private var counted: TurnUsage?                       // total déjà compté

    init(options: AIOptions) { self.options = options }

    static func arguments(_ mode: AIOptions.Mode) -> [String] {
        var off = ["apps", "plugins", "hooks", "browser_use", "computer_use", "in_app_browser", "image_generation", "multi_agent", "goals", "memories"]
        if mode == .question { off.append("shell_tool") }
        return ["app-server"] + off.flatMap { ["--disable", $0] }
    }

    func start() -> [Message] {
        [["id": "init", "method": "initialize", "params": ["clientInfo": ["name": "lucarne", "title": "Lucarne", "version": "0.1"]]],
         ["method": "initialized"],
         ["id": "config", "method": "config/read", "params": ["includeLayers": false]]]
    }

    /// Le profil confine Codex au dossier choisi ; sans lui, il pourrait lire tout le disque.
    func threadParameters(servers: [String]) -> Message {
        var files: [String: Any] = [":minimal": "read"]
        if options.mode == .agent {
            var folder = [".": "write"]
            for p in AccessPolicy.secretFiles { folder["**/" + p] = "deny" }
            files[":workspace_roots"] = folder
        }
        var config: Message = [
            "default_permissions": "lucarne",
            "permissions.lucarne": ["filesystem": files, "network": ["enabled": false]] as Message,
            "web_search": options.mode == .question && options.web ? "live" : "disabled",
            "analytics.enabled": false,
        ]
        if options.mode == .question { config["project_doc_max_bytes"] = 0 }
        if !servers.isEmpty { config["mcp_servers"] = Dictionary(uniqueKeysWithValues: servers.map { ($0, ["enabled": false]) }) }
        var p: Message = ["cwd": options.directory, "approvalPolicy": "untrusted", "approvalsReviewer": "user", "config": config]
        if options.mode == .question {
            p["baseInstructions"] = "Tu réponds depuis un lanceur macOS. Sois direct et concis, dans la langue de l'utilisateur. Tu n'as pas accès à ses fichiers : "
                + "ceux qu'il joint sont dans le message. Ne cherche sur le Web que si la réponse l'exige, sans y recopier de données personnelles."
        }
        if let i = options.instructions { p["developerInstructions"] = i }
        if let m = options.model { p["model"] = m }
        if let r = options.resume { p["threadId"] = r; p["excludeTurns"] = true }
        return p
    }

    mutating func send(_ text: String) -> [Message] {
        guard let thread else { queued.append(text); return [] }
        var p: Message = ["threadId": thread, "input": [["type": "text", "text": text, "text_elements": [Any]()] as Message]]
        if let e = options.effort { p["effort"] = e }
        return [["id": "turn", "method": "turn/start", "params": p]]
    }

    func interrupt() -> [Message] {
        guard let thread, let turn else { return [] }
        return [["id": "interrupt", "method": "turn/interrupt", "params": ["threadId": thread, "turnId": turn]]]
    }

    mutating func answer(_ id: String, allow: Bool) -> [Message] {
        guard let raw = requests.removeValue(forKey: id) else { return [] }
        return [["id": raw, "result": ["decision": allow ? "accept" : "decline"]]]
    }

    mutating func receive(_ o: Message) -> ([AIEvent], [Message]) {
        let p = o["params"] as? Message ?? [:]
        if let method = o["method"] as? String {
            if let id = o["id"] { return request(method, id, p) }
            return (notification(method, p), [])
        }
        let id = o["id"] as? String
        if let e = o["error"] as? Message {
            // Sans la configuration, les serveurs MCP ne peuvent pas être coupés : on s'arrête là.
            guard ["init", "config", "thread", "turn"].contains(id ?? "") else { return ([], []) }
            return ([.turnEnded(error: e["message"] as? String ?? "Codex a renvoyé une erreur.")], [])
        }
        let r = o["result"] as? Message ?? [:]
        switch id {
        case "config":
            let servers = ((r["config"] as? Message)?["mcp_servers"] as? Message).map { Array($0.keys) } ?? []
            return ([], [["id": "thread", "method": options.resume == nil ? "thread/start" : "thread/resume", "params": threadParameters(servers: servers)],
                         ["id": "models", "method": "model/list", "params": Message()]])
        case "thread":
            thread = (r["thread"] as? Message)?["id"] as? String
            model = r["model"] as? String ?? model
            let waiting = queued; queued = []
            return ([.ready(session: thread ?? "", model: r["model"] as? String ?? ""), .instructions(r["instructionSources"] as? [String] ?? [])], waiting.flatMap { send($0) })
        case "models":
            return ([.models(AIModel.codex(r["data"] as? [Message] ?? []))], [])
        case "turn":
            turn = (r["turn"] as? Message)?["id"] as? String
            return ([], [])
        default: return ([], [])
        }
    }

    private mutating func request(_ method: String, _ id: Any, _ p: Message) -> ([AIEvent], [Message]) {
        let key = "\(method)#\(id)"
        switch method {
        case "item/commandExecution/requestApproval":
            requests[key] = id
            var tool = "Bash"
            if (p["approvalId"] as? String)?.hasPrefix("sandbox-retry") == true { tool = "Bash sans isolation" }
            if p["networkApprovalContext"] is Message { tool = "Réseau" }
            var input: Message = ["cwd": p["cwd"] as? String ?? ""]
            if let c = p["command"] as? String { input["command"] = c }
            if tool == "Réseau" { input["reseau"] = p["networkApprovalContext"] }
            if p["kind"] as? String ?? "command" != "command" { tool = "Saisie dans une commande"; input = p }
            return ([.permission(PermissionRequest(id: key, tool: tool, summary: p["reason"] as? String, input: input))], [])
        case "item/fileChange/requestApproval":
            requests[key] = id
            let changes = patches[p["itemId"] as? String ?? ""] ?? []
            let files = changes.flatMap { c in [c["path"] as? String, (c["kind"] as? Message)?["move_path"] as? String].compactMap { $0 } }
            let diff = Self.diff(changes)
            return ([.permission(PermissionRequest(id: key, tool: "Patch", summary: p["reason"] as? String, input: ["files": files, "diff": diff]))], [])
        default:
            // Droits supplémentaires, questions, outils externes : non pris en charge, donc refusés.
            return ([], [["id": id, "error": ["code": -32601, "message": "Non pris en charge par Lucarne"]]])
        }
    }

    private func breakdown(_ o: Any?) -> TurnUsage? {
        guard let o = o as? Message, let input = o["inputTokens"] as? Int, let output = o["outputTokens"] as? Int else { return nil }
        let cached = o["cachedInputTokens"] as? Int ?? 0   // compris dans inputTokens
        return TurnUsage(model: model, input: input - cached, output: output, cached: cached)
    }

    private static func diff(_ changes: [Message]) -> String {
        changes.map { "\($0["path"] as? String ?? "?") (\(($0["kind"] as? Message)?["type"] as? String ?? "?"))\n\($0["diff"] as? String ?? "")" }.joined(separator: "\n\n")
    }

    private mutating func notification(_ method: String, _ p: Message) -> [AIEvent] {
        let item = p["item"] as? Message ?? [:], id = item["id"] as? String ?? ""
        switch method {
        case "turn/started": turn = (p["turn"] as? Message)?["id"] as? String; return []
        case "thread/tokenUsage/updated":
            guard let u = p["tokenUsage"] as? Message, let total = breakdown(u["total"]), let last = breakdown(u["last"]) else { return [] }
            defer { counted = total }
            // Hors d'une réponse, c'est le rappel d'une conversation reprise : déjà compté.
            guard turn != nil else { return [] }
            let was = counted ?? TurnUsage(model: model, input: total.input - last.input, output: total.output - last.output, cached: total.cached - last.cached)
            pendingUsage.input += max(0, total.input - was.input); pendingUsage.output += max(0, total.output - was.output); pendingUsage.cached += max(0, total.cached - was.cached)
            return []
        case "item/agentMessage/delta": return [.text(p["delta"] as? String ?? "")]
        case "item/started":
            switch item["type"] as? String {
            case "agentMessage": return [.textStart]
            case "commandExecution": return [.toolUse(id: id, name: "Bash", summary: item["command"] as? String ?? "")]
            case "fileChange":
                patches[id] = item["changes"] as? [Message] ?? []
                return [.toolUse(id: id, name: "Patch", summary: patches[id]!.compactMap { $0["path"] as? String }.joined(separator: ", "),
                                 input: ["files": patches[id]!.compactMap { $0["path"] as? String }, "diff": Self.diff(patches[id]!)])]
            default: return []
            }
        case "item/completed":
            let failed = ["failed", "declined"].contains(item["status"] as? String ?? "")
            switch item["type"] as? String {
            case "commandExecution": return [.toolResult(id: id, failed: failed, bytes: (item["aggregatedOutput"] as? String)?.utf8.count ?? 0)]
            case "fileChange": patches[id] = nil; return [.toolResult(id: id, failed: failed, bytes: 0)]
            case "webSearch": return [.toolUse(id: id, name: "WebSearch", summary: item["query"] as? String ?? ""), .toolResult(id: id, failed: false, bytes: 0)]
            case "imageView":
                let path = item["path"] as? String ?? ""
                let n = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
                return [.toolUse(id: id, name: "Read", summary: path), .toolResult(id: id, failed: false, bytes: n)]
            default: return []
            }
        case "serverRequest/resolved":
            guard let raw = p["requestId"], let key = requests.first(where: { "\($0.value)" == "\(raw)" })?.key else { return [] }
            requests[key] = nil
            return [.permissionCancelled(key)]
        case "turn/completed":
            turn = nil
            let t = p["turn"] as? Message ?? [:]
            var usage: [AIEvent] = []
            if pendingUsage.input + pendingUsage.output > 0 { pendingUsage.model = model; usage = [.usage([pendingUsage])]; pendingUsage = TurnUsage(model: model) }
            guard t["status"] as? String == "failed" else { return usage + [.turnEnded(error: nil)] }
            return usage + [.turnEnded(error: (t["error"] as? Message)?["message"] as? String ?? "Codex s'est arrêté.")]
        default: return []
        }
    }
}
