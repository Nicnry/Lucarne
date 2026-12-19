import AppKit

struct ItemAction: Identifiable {
    let id = UUID()
    var title: String
    var symbol: String
    var keepsOpen = false
    /// Faux pour les réglages de l'élément : ce n'est pas une habitude d'ouverture.
    var learns = true
    /// Si présent, l'action n'est exécutée qu'après confirmation.
    var confirm: String? = nil
    var run: () -> Void
}

struct Item: Identifiable {
    enum Icon { case file(String), symbol(String, NSColor), image(NSImage) }
    enum Preview { case file(String), text(String), image(NSImage, String) }
    var id: String
    var title: String
    var subtitle = ""
    var kind: String
    var section: String
    var icon: Icon
    var score = 0
    var preview: Preview? = nil
    /// Raccourci global et alias, s'il y en a.
    var keys: String? = nil
    var alias = ""
    var actions: [ItemAction]
}

enum Icons {
    private static let cache = NSCache<NSString, NSImage>()
    static func clear() { cache.removeAllObjects() }
    static func file(_ path: String) -> NSImage {
        if let i = cache.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        cache.countLimit = 500
        cache.setObject(i, forKey: path as NSString)
        return i
    }
}

func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

func copyToClipboard(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}
