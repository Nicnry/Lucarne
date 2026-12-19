import CryptoKit
import Foundation

/// Examine les réglages Claude Code fournis par un projet.
///
/// Lancé par un programme, Claude Code les applique sans demander si l'on fait confiance au dossier. Or ils peuvent
/// exécuter un programme (hooks, apiKeyHelper) ou envoyer la conversation et les identifiants ailleurs (env).
/// Un projet téléchargé ne doit pas pouvoir le faire sans accord.
public struct ProjectTrust: Equatable, Sendable {
    /// Réglages à risque, en clair. Vide : rien à signaler.
    public let risks: [String]
    /// Change dès que l'un de ces fichiers change : l'accord est alors à redonner.
    public let fingerprint: String
    private let project: Bool, local: Bool

    /// Seuls réglages sans conséquence : les accords passent de toute façon par Lucarne.
    private static let harmless: Set<String> = ["$schema", "permissions", "includeCoAuthoredBy", "attribution", "language", "outputStyle"]
    private static let names = ["hooks": "programmes lancés automatiquement (hooks)", "env": "variables d'environnement, qui peuvent rediriger la conversation",
                                "apiKeyHelper": "programme d'authentification", "statusLine": "programme d'affichage", "enabledPlugins": "extensions",
                                "extraKnownMarketplaces": "extensions", "sandbox": "isolation des commandes"]

    public init(directory: String, home: String = NSHomeDirectory()) {
        var risks: [String] = [], hash = SHA256(), project = true, local = true
        func check(_ path: String) -> Bool {
            guard let d = FileManager.default.contents(atPath: path) else {
                // Présent mais illisible : on ne peut pas s'en porter garant.
                return (try? FileManager.default.attributesOfItem(atPath: path)) == nil
            }
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { risks.append("fichier illisible"); hash.update(data: d); return false }
            let bad = o.keys.filter { !Self.harmless.contains($0) }.sorted()
            if bad.isEmpty { return true }
            hash.update(data: Data(path.utf8)); hash.update(data: d)
            risks += bad.map { Self.names[$0] ?? "« \($0) »" }
            return false
        }
        // Claude Code remonte parfois à la racine du dépôt : tous les dossiers parents sont examinés.
        var dir = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
        let own = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        while true {
            let base = dir.path == "/" ? "" : dir.path
            if dir.path != own, !check(base + "/.claude/settings.json") { project = false }   // ~/.claude/settings.json : tes propres réglages
            if !check(base + "/.claude/settings.local.json") { local = false }
            // Copie de travail ou sous-module : d'autres réglages peuvent venir du dépôt principal.
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: base + "/.git", isDirectory: &isDir), !isDir.boolValue { local = false }
            if dir.path == "/" { break }
            dir.deleteLastPathComponent()
        }
        var seen = Set<String>()
        self.risks = risks.filter { seen.insert($0).inserted }
        self.project = project; self.local = local && project
        fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Valeur de `--setting-sources`. Sans la source « project », ni CLAUDE.md ni compétences du projet.
    public func sources(trusted: Bool) -> [String] { trusted || local ? ["user", "project", "local"] : project ? ["user", "project"] : ["user"] }
}
