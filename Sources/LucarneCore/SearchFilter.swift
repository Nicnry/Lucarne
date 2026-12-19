/// Type de résultats recherchés, choisi par le menu, ⌘1 à ⌘9, ou un préfixe comme « doc: ».
public enum SearchFilter: Int, CaseIterable, Identifiable, Sendable {
    case all, apps, documents, images, folders, commands, conversations, clipboard, web
    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .all: "Tout"; case .apps: "Apps"; case .documents: "Documents"; case .images: "Images"; case .folders: "Dossiers"
        case .commands: "Commandes"; case .conversations: "Conversations"; case .clipboard: "Presse-papiers"; case .web: "Web"
        }
    }

    /// Alias à taper, en anglais, tel qu'affiché dans le menu : « doc: ». Les formes françaises marchent aussi.
    public var alias: String { prefixes[0] + ":" }

    private var prefixes: [String] {
        switch self {
        case .all: ["all", "tout"]; case .apps: ["app", "apps"]; case .documents: ["doc", "docs", "document", "documents"]
        case .images: ["img", "image", "images", "photo", "photos"]; case .folders: ["folder", "folders", "dir", "dossier", "dossiers"]
        case .commands: ["cmd", "command", "commands", "commande", "commandes"]; case .conversations: ["conv", "conversation", "conversations", "ia"]
        case .clipboard: ["clip", "clipboard", "copie", "presse-papiers"]; case .web: ["web"]
        }
    }

    /// Type de fichier à demander à l'index ; `nil` si ce filtre ne cherche pas de fichiers.
    public var fileKind: FileKind? {
        switch self { case .all: .any; case .documents: .document; case .images: .image; case .folders: .folder; default: nil }
    }

    /// « doc: facture » → (.documents, "facture").
    public static func parse(_ s: String) -> (SearchFilter, rest: String)? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let word = s[..<colon].lowercased()
        guard let f = allCases.first(where: { $0.prefixes.contains(word) }) else { return nil }
        return (f, String(s[s.index(after: colon)...].drop { $0 == " " }))
    }
}
