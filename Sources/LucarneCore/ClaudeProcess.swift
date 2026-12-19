import Foundation

/// Un processus `claude` qui reste ouvert le temps d'une conversation.
public final class ClaudeProcess: AIProcess {
    private let line: LineProcess

    public init(executable: String, options: AIOptions, onEvent: @escaping (AIEvent) -> Void, onExit: @escaping (Int32, String) -> Void) throws {
        var streamed = false
        line = try LineProcess(executable: executable, arguments: Self.arguments(options), directory: options.directory, onLine: { d in
            for e in AIEvent.parse(d) {
                switch e {
                case .text: streamed = true; onEvent(e)
                // Les commandes comme /context répondent d'un bloc, sans passer par le flux.
                case .answer(let t): if !streamed { onEvent(.textStart); onEvent(.text(t)) }
                case .turnEnded: streamed = false; onEvent(e)
                default: onEvent(e)
                }
            }
        }, onExit: onExit)
    }

    static let questionPrompt = "Tu réponds depuis un lanceur macOS. Sois direct et concis, dans la langue de l'utilisateur. "
        + "Lis uniquement les fichiers joints au message. Ne cherche sur le Web que si la réponse l'exige, sans y recopier de données personnelles."

    static func arguments(_ o: AIOptions) -> [String] {
        var a = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                 "--include-partial-messages", "--permission-prompt-tool", "stdio", "--permission-mode", "manual"]
        switch o.mode {
        case .question: a += ["--tools", o.web ? "Read,WebSearch" : "Read", "--setting-sources", "", "--system-prompt", questionPrompt + (o.instructions.map { "\n\n" + $0 } ?? "")]
        case .agent: a += ["--setting-sources", o.sources.joined(separator: ","), "--tools", AccessPolicy.gatedTools.joined(separator: ",")] + (o.instructions.map { ["--append-system-prompt", $0] } ?? [])
        }
        a += ["--strict-mcp-config", "--settings", AccessPolicy.settings(o.mode, hooks: o.trusted)]   // aucun connecteur
        if let m = o.model { a += ["--model", m] }
        if let e = o.effort { a += ["--effort", e] }
        if let r = o.resume { a += ["--resume", r] }
        return a
    }

    public func send(text: String) { line.send(["type": "user", "message": ["role": "user", "content": text]]) }
    public func interrupt() { line.send(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]]) }
    public func answer(_ r: PermissionRequest, allow: Bool) {
        let body: [String: Any] = allow ? ["behavior": "allow", "updatedInput": r.input]
                                        : ["behavior": "deny", "message": "L'utilisateur a refusé cette action."]
        line.send(["type": "control_response", "response": ["subtype": "success", "request_id": r.id, "response": body]])
    }
    public func stop() { line.stop() }
}
