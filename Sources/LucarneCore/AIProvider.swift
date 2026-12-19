import Foundation

/// Une conversation ouverte avec une IA. Les événements arrivent sur la file principale.
public protocol AIProcess: AnyObject {
    func send(text: String)
    func interrupt()
    func answer(_ request: PermissionRequest, allow: Bool)
    func stop()
}

public enum AIProvider: String, CaseIterable, Identifiable {
    case claude, codex, ollama
    public var id: String { rawValue }

    public enum Status: Equatable { case missing, signedOut(String), ready(String) }

    public var name: String {
        switch self { case .claude: "Claude"; case .codex: "Codex"; case .ollama: "Ollama" }
    }

    public var summary: String {
        switch self {
        case .claude: "Claude Code, d'Anthropic. Questions, recherche Web et agent. Compte Claude ou clé API."
        case .codex: "Codex CLI, d'OpenAI. Questions, recherche Web et agent. Compte ChatGPT ou clé API."
        case .ollama: "Modèles locaux, sans compte : rien ne quitte ton Mac. Questions uniquement."
        }
    }

    public var website: URL {
        switch self {
        case .claude: URL(string: "https://code.claude.com/docs/en/setup")!
        case .codex: URL(string: "https://developers.openai.com/codex/cli")!
        case .ollama: URL(string: "https://ollama.com/download")!
        }
    }

    public var supportsAgent: Bool { self != .ollama }

    /// Commande à lancer dans un terminal pour se connecter.
    public var loginArguments: [String] { self == .codex ? ["login"] : [] }

    public var executable: String? {
        // Pour le développement : LUCARNE_CODEX=/chemin/vers/codex, ou vide pour simuler son absence.
        if let p = ProcessInfo.processInfo.environment["LUCARNE_" + rawValue.uppercased()] { return p.isEmpty ? nil : p }
        let home = NSHomeDirectory()
        let fixed = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.claude/local", "\(home)/.volta/bin", "\(home)/.bun/bin",
                     "/Applications/Ollama.app/Contents/Resources"]
        let inPath = (CLI.shellPath ?? "").split(separator: ":").map(String.init)
        return (fixed + inPath).map { $0 + "/" + rawValue }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Interroge l'outil installé : à appeler hors de la file principale.
    public func status() -> Status {
        guard let exe = executable else { return .missing }
        switch self {
        case .claude:
            let out = CLI.run(exe, ["auth", "status"])
            let o = try? JSONSerialization.jsonObject(with: out.output) as? [String: Any]
            return o?["loggedIn"] as? Bool == true ? .ready("Connecté") : .signedOut("Installé, non connecté")
        case .codex:
            return CLI.run(exe, ["login", "status"]).code == 0 ? .ready("Connecté") : .signedOut("Installé, non connecté")
        case .ollama:
            guard let models = OllamaChat.models() else { return .signedOut("Installé, mais pas lancé") }
            return models.isEmpty ? .signedOut("Aucun modèle local téléchargé") : .ready(models.count == 1 ? "1 modèle local" : "\(models.count) modèles locaux")
        }
    }

    /// Ce que l'outil ajoute de lui-même, constaté en capturant ses requêtes.
    public var automaticContext: String {
        switch self {
        case .claude: "E-mail et identifiant de ton compte Claude, identifiant de cet appareil, dossier de travail, version de macOS, date"
        case .codex: "Ton compte OpenAI, identifiant de cette installation de Codex, dossier de travail, fuseau horaire, date"
        case .ollama: "Rien : le modèle tourne sur ton Mac"
        }
    }

    public func agentNotice() -> String {
        switch self {
        case .claude: "Chaque lecture, modification, commande ou accès au Web te sera demandé. Les fichiers de secrets (.env, clés, identifiants) sont exclus des lectures, mais une commande que tu autorises peut les lire."
        case .codex: "Chaque commande et modification te sera demandée, et s'exécute isolée dans ce dossier, sans réseau. Les fichiers de secrets (.env, clés, identifiants) y sont bloqués. Seules les images du dossier peuvent être lues sans demander."
        case .ollama: ""
        }
    }

    public func open(_ o: AIOptions, history: [(isUser: Bool, text: String)], onEvent: @escaping (AIEvent) -> Void, onExit: @escaping (Int32, String) -> Void) throws -> AIProcess {
        if self == .ollama { return OllamaChat(model: o.model, instructions: o.instructions, history: history, onEvent: onEvent) }
        guard let exe = executable else { throw CocoaError(.fileNoSuchFile) }
        return self == .codex ? try CodexProcess(executable: exe, options: o, onEvent: onEvent, onExit: onExit)
                              : try ClaudeProcess(executable: exe, options: o, onEvent: onEvent, onExit: onExit)
    }
}

public struct AIOptions {
    /// Question : aucun accès à la machine, sauf les fichiers joints. Agent : fichiers et commandes, soumis à `AccessPolicy`.
    public enum Mode: String { case question, agent }
    public var mode: Mode
    public var directory: String
    public var model: String?
    public var effort: String?
    /// Consigne personnelle de l'utilisateur, ajoutée aux instructions.
    public var instructions: String?
    /// Réglages que Claude Code peut charger, voir `ProjectTrust`.
    public var sources = ["user"]
    /// L'utilisateur fait confiance aux réglages de ce projet, hooks compris.
    public var trusted = false
    public var resume: String?
    /// Recherche Web en mode Question. Chez Codex elle est hébergée, et ne peut pas être soumise à accord.
    public var web: Bool

    public init(mode: Mode, directory: String, model: String? = nil, effort: String? = nil, instructions: String? = nil, resume: String? = nil, web: Bool = false) {
        self.mode = mode; self.directory = directory; self.model = model; self.effort = effort; self.instructions = instructions; self.resume = resume; self.web = web
    }
}

public enum CLI {
    /// PATH du shell : une app lancée par le Finder n'a pas cargo, git, homebrew…
    public static let shellPath: String? = {
        let r = run(ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", ["-lic", "printf '\\n__LUCARNE__%s\\n' \"$PATH\""], clean: false)
        return String(decoding: r.output, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("__LUCARNE__") }.map { String($0.dropFirst(11)) }
    }()

    public static func environment() -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION"] { e[k] = nil }
        if let p = shellPath { e["PATH"] = p }
        // Ni télémétrie, ni rapports d'erreur, ni mémoire automatique, ni identité et historique Git.
        for k in ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING",
                  "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS"] { e[k] = "1" }
        return e
    }

    /// Lance un outil et attend sa réponse, 8 secondes au plus.
    static func run(_ exe: String, _ args: [String], clean: Bool = true) -> (code: Int32, output: Data) {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        if clean { p.environment = environment() }
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, Data()) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, d)
    }
}

/// Processus qui échange un objet JSON par ligne, dans les deux sens.
final class LineProcess {
    private let process = Process()
    private let input = Pipe()
    private let writer = DispatchQueue(label: "lucarne.ai.in")

    init(executable: String, arguments: [String], directory: String, without: [String] = [], onLine: @escaping (Data) -> Void, onExit: @escaping (Int32, String) -> Void) throws {
        let out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.environment = CLI.environment().filter { !without.contains($0.key) }
        process.standardInput = input; process.standardOutput = out; process.standardError = err
        try process.run()

        let p = process
        let group = DispatchGroup()
        var errors = Data()
        group.enter()
        Thread.detachNewThread {
            errors = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        Thread.detachNewThread {
            var buffer = Data()
            let h = out.fileHandleForReading
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[buffer.startIndex..<nl])
                    buffer.removeSubrange(buffer.startIndex...nl)
                    DispatchQueue.main.async { onLine(line) }
                }
            }
            p.waitUntilExit()
            group.wait()
            let text = String(decoding: errors.suffix(2000), as: UTF8.self)
            DispatchQueue.main.async { onExit(p.terminationStatus, text) }
        }
    }

    func send(_ o: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(10)
        let h = input.fileHandleForWriting
        writer.async { try? h.write(contentsOf: d) }
    }

    func stop() { if process.isRunning { process.terminate() } }
}
