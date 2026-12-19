import AppKit
import Carbon.HIToolbox
import LucarneCore

/// Accès aux autres apps : fenêtre active et texte sélectionné. Exige l'autorisation Accessibilité.
/// Rien n'est lu en continu : chaque fonction n'est appelée que par une commande lancée par l'utilisateur.
enum Desktop {
    static var trusted: Bool { AXIsProcessTrusted() }
    /// La demande inscrit Lucarne dans la liste de macOS. Son message peut rester caché derrière une fenêtre :
    /// on ouvre donc aussi la page où se trouve l'interrupteur.
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
    }

    private static func get(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = get(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 1)   // une app bloquée ne doit pas bloquer Lucarne
        return a
    }

    // MARK: Fenêtres

    static func window(of pid: pid_t) -> AXUIElement? {
        let a = app(pid)
        return element(a, kAXFocusedWindowAttribute) ?? element(a, kAXMainWindowAttribute)
    }

    static func frame(_ w: AXUIElement) -> CGRect? {
        guard let p = get(w, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = get(w, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &r.origin), AXValueGetValue(s as! AXValue, .cgSize, &r.size) else { return nil }
        return r
    }

    static func isFullScreen(_ w: AXUIElement) -> Bool { get(w, "AXFullScreen") as? Bool ?? false }

    /// `area` : zone à ne pas dépasser si l'app impose une taille minimale plus grande que demandé.
    static func move(_ w: AXUIElement, to target: CGRect, within area: CGRect?) -> Bool {
        func set(_ p: CGPoint) -> Bool {
            var p = p
            return AXValueCreate(.cgPoint, &p).map { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, $0) == .success } ?? false
        }
        func set(_ s: CGSize) -> Bool {
            var s = s
            return AXValueCreate(.cgSize, &s).map { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, $0) == .success } ?? false
        }
        // Taille, position, taille : macOS borne la taille à l'écran où se trouve la fenêtre à cet instant.
        _ = set(target.size)
        guard set(target.origin) else { return false }
        _ = set(target.size)
        if let area, let f = frame(w), f.maxX > area.maxX + 1 || f.maxY > area.maxY + 1 {
            _ = set(CGPoint(x: max(area.minX, min(f.minX, area.maxX - f.width)), y: max(area.minY, min(f.minY, area.maxY - f.height))))
        }
        return true
    }

    /// Zones utiles des écrans, origine en haut à gauche de l'écran principal.
    static var areas: [CGRect] {
        guard let top = NSScreen.screens.first?.frame.maxY else { return [] }
        return NSScreen.screens.map { let v = $0.visibleFrame; return CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height) }
    }

    /// Index de l'écran qui contient la plus grande part de la fenêtre.
    static func screen(for f: CGRect, in areas: [CGRect]) -> Int? {
        func overlap(_ a: CGRect) -> CGFloat { let i = a.intersection(f); return i.isNull ? 0 : i.width * i.height }
        return areas.indices.max { overlap(areas[$0]) < overlap(areas[$1]) }
    }

    // MARK: Texte sélectionné

    enum Selection: Equatable { case text(String), none, protected, unknown }

    static func selection(of pid: pid_t) -> Selection {
        guard let e = element(app(pid), kAXFocusedUIElementAttribute) else { return .unknown }
        if get(e, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole { return .protected }
        guard let s = get(e, kAXSelectedTextAttribute) as? String else { return .unknown }
        if !s.isEmpty { return .text(s) }
        // Réponse fiable dans un champ de texte ; ailleurs (pages Web…) une chaîne vide ne veut rien dire.
        return [kAXTextFieldRole, kAXTextAreaRole].contains(get(e, kAXRoleAttribute) as? String ?? "") ? .none : .unknown
    }

    static func press(_ key: Int) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
    }
}

/// Copie complète du presse-papiers, pour le rendre tel quel après un copier ou coller automatique.
struct PasteboardBackup {
    private let items: [[NSPasteboard.PasteboardType: Data]]
    init(_ pb: NSPasteboard = .general) {
        items = (pb.pasteboardItems ?? []).map { i in Dictionary(uniqueKeysWithValues: i.types.compactMap { t in i.data(forType: t).map { (t, $0) } }) }
    }
    func restore(_ pb: NSPasteboard = .general) {
        pb.clearContents()
        pb.writeObjects(items.map { d in let i = NSPasteboardItem(); for (t, v) in d { i.setData(v, forType: t) }; return i })
    }
}

/// Texte sélectionné au lancement d'une commande, et l'app d'où il vient.
struct SelectionSource {
    let app: NSRunningApplication
    let text: String
    /// Espaces et retours qui entouraient la sélection, perdus dans la réponse de l'IA.
    func dressed(_ answer: String) -> String {
        let blank: (Character) -> Bool = { $0.isWhitespace }
        let head = text.prefix(while: blank), tail = String(text.reversed().prefix(while: blank).reversed())
        return head + answer.trimmingCharacters(in: .whitespacesAndNewlines) + tail
    }
}
