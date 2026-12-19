import Foundation

/// Décide, pour une conversation, ce que l'IA peut obtenir sans redemander. Dans le doute : on demande.
public struct AccessPolicy {
    public enum Grant: Hashable {
        case readFolder, editFolder, webSearch
        case command(String), host(String)

        public var label: String {
            switch self {
            case .readFolder: "Lire tout ce dossier"
            case .editFolder: "Modifier ce dossier"
            case .webSearch: "Toutes les recherches Web"
            case .command: "Toujours cette commande exacte"
            case .host(let h): "Toujours \(h)"
            }
        }
    }

    /// Jamais lus en mode Agent, même si un réglage de Claude Code l'autorise.
    public static let secretFiles = [".env", ".env.*", "*.pem", "*.key", "*.p12", "*.pfx", "*.kdbx", "*.keychain-db", "id_rsa*", "id_ed25519*", "id_ecdsa*",
                                     ".netrc", ".npmrc", ".pypirc", ".git-credentials", "credentials.json", ".ssh/**", ".aws/**", ".gnupg/**", ".kube/**"]
    static let gatedTools = ["Read", "Grep", "Glob", "Bash", "Edit", "Write", "WebSearch", "WebFetch"]

    /// Réglages passés à `claude` : toute action est soumise à Lucarne (« ask » l'emporte sur « allow »).
    static func settings(_ mode: AIOptions.Mode, hooks: Bool = false) -> String {
        var permissions: [String: Any] = ["ask": gatedTools]
        if mode == .agent { permissions["deny"] = secretFiles.map { "Read(//**/\($0))" } }
        let d = try! JSONSerialization.data(withJSONObject: ["permissions": permissions, "includeGitInstructions": false, "autoMemoryEnabled": false, "disableAllHooks": !hooks] as [String: Any], options: .sortedKeys)
        return String(decoding: d, as: UTF8.self)
    }

    public let mode: AIOptions.Mode
    private let folder: String?
    private var shared: Set<String> = []
    public private(set) var grants: Set<Grant> = []

    public init(mode: AIOptions.Mode, folder: String) { self.mode = mode; self.folder = Self.real(folder) }

    /// Joindre un fichier vaut accord pour le lire, et pour lui seul.
    public mutating func share(_ files: [String]) { shared.formUnion(files.compactMap(Self.real)) }
    public mutating func allow(_ g: Grant) { grants.insert(g) }

    public func allows(_ r: PermissionRequest) -> Bool {
        if r.tool == "Read", let p = path(r), shared.contains(p) { return true }
        // Une recherche Web peut reprendre le contenu d'un fichier : automatique seulement si rien n'est partagé.
        if r.tool == "WebSearch", mode == .question, shared.isEmpty { return true }
        return grant(for: r).map(grants.contains) ?? false
    }

    /// Autorisation durable proposable pour cette demande, s'il y en a une de raisonnable.
    public func grant(for r: PermissionRequest) -> Grant? {
        switch r.tool {
        case "Bash":
            if let d = r.input["cwd"] as? String, Self.real(d) != folder { return nil }
            return (r.input["command"] as? String).map { .command($0) }
        case "WebSearch": return .webSearch
        case "WebFetch": return (r.input["url"] as? String).flatMap { URL(string: $0)?.host() }.map { .host($0) }
        case "Read": return mode == .agent && path(r).map(inside) == true ? .readFolder : nil
        case "Grep", "Glob":
            guard mode == .agent, path(r).map(inside) == true else { return nil }
            let p = r.tool == "Glob" ? r.input["pattern"] as? String ?? "/" : ""
            return p.hasPrefix("/") || p.hasPrefix("~") || p.contains("..") ? nil : .readFolder
        case "Edit", "Write":
            return path(r).map(editable) == true ? .editFolder : nil
        case "Patch":
            guard let files = r.input["files"] as? [String], !files.isEmpty else { return nil }
            return files.allSatisfy { resolve($0).map(editable) == true } ? .editFolder : nil
        default: return nil
        }
    }

    private func path(_ r: PermissionRequest) -> String? {
        guard let folder else { return nil }
        guard let p = r.input["file_path"] as? String ?? r.input["path"] as? String else { return ["Grep", "Glob"].contains(r.tool) ? folder : nil }
        return resolve(p)
    }

    /// Les fichiers cachés (.git/hooks, .claude…) peuvent déclencher du code : toujours demander.
    private func editable(_ p: String) -> Bool {
        guard mode == .agent, let folder, inside(p) else { return false }
        return !p.dropFirst(folder.count).split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private func resolve(_ p: String) -> String? {
        guard let folder else { return nil }
        let full = p.hasPrefix("/") ? p : folder + "/" + p
        if let r = Self.real(full) { return r }
        // Fichier à créer : seul son dossier existe.
        let u = URL(fileURLWithPath: full)
        guard u.lastPathComponent != "..", let parent = Self.real(u.deletingLastPathComponent().path),
              (try? FileManager.default.attributesOfItem(atPath: full)) == nil else { return nil }
        return parent + "/" + u.lastPathComponent
    }

    private func inside(_ p: String) -> Bool { folder.map { p == $0 || p.hasPrefix($0 + "/") } ?? false }

    /// Chemin réel, liens symboliques résolus.
    private static func real(_ p: String) -> String? {
        guard let c = realpath(p, nil) else { return nil }
        defer { free(c) }
        return String(cString: c)
    }
}

/// Une chose transmise à l'IA.
public struct Disclosure: Identifiable {
    public enum Kind { case automatic, message, instructions, file, search, command, web, history, other }
    public let id = UUID()
    public let kind: Kind
    public let title: String
    public let bytes: Int

    public init(_ kind: Kind, _ title: String, bytes: Int) { self.kind = kind; self.title = title; self.bytes = bytes }

    public static func tool(_ name: String, _ summary: String, bytes: Int) -> Disclosure {
        switch name {
        case "Read", "Edit", "Write", "Patch": .init(.file, summary, bytes: bytes)
        case "Grep", "Glob": .init(.search, "Recherche « \(summary) »", bytes: bytes)
        case "Bash": .init(.command, "Résultat de : \(summary)", bytes: bytes)
        case "WebSearch", "WebFetch": .init(.web, summary, bytes: bytes)
        default: .init(.other, "\(name) \(summary)", bytes: bytes)
        }
    }

    /// Fichiers d'instructions que Claude Code peut charger pour ce dossier.
    public static func instructions(for directory: String, sources: [String] = ["user", "project", "local"]) -> [Disclosure] {
        var files = [NSHomeDirectory() + "/.claude/CLAUDE.md"], dir = URL(fileURLWithPath: directory).standardizedFileURL
        while dir.path != "/" {
            files += ((sources.contains("project") ? ["CLAUDE.md", ".claude/CLAUDE.md"] : []) + (sources.contains("local") ? ["CLAUDE.local.md"] : [])).map { dir.path + "/" + $0 }
            dir.deleteLastPathComponent()
        }
        var seen = Set<String>()
        return files.filter { seen.insert($0).inserted }.compactMap { f in
            guard let n = (try? FileManager.default.attributesOfItem(atPath: f))?[.size] as? Int else { return nil }
            return Disclosure(.instructions, f, bytes: n)
        }
    }
}
