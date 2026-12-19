import AppKit
import LucarneCore

/// Essai de développement : fenêtres et sélection sur une vraie fenêtre de ce processus.
/// macOS laisse un programme utiliser l'API Accessibilité sur lui-même sans autorisation.
enum DesktopCheck {
    private static var windows: [NSWindow] = []

    static func run(_ model: Model) {
        let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 640, height: 420), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let t = NSTextView(frame: NSRect(x: 0, y: 210, width: 640, height: 210)), secret = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        t.string = "Bonjour, voici un éssai. Fin."
        w.contentView?.addSubview(t); w.contentView?.addSubview(secret)
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil); w.makeFirstResponder(t)
        windows = [w]
        let pid = getpid()
        guard let e = Desktop.window(of: pid) ?? nil, let start = Desktop.frame(e) else { return print("ÉCHEC : pas de fenêtre") }
        for l in WindowLayout.allCases {
            let areas = Desktop.areas, i = Desktop.screen(for: Desktop.frame(e)!, in: areas)!
            let want = l.frame(in: areas[i], current: Desktop.frame(e)!.size)
            _ = Desktop.move(e, to: want, within: areas[i])
            let got = Desktop.frame(e)!
            print(got == want ? "ok   " : "ÉCART", l.title, got == want ? "" : "voulu \(want) obtenu \(got)")
        }
        _ = Desktop.move(e, to: start, within: nil)
        print("retour :", Desktop.frame(e)! == start)
        w.minSize = NSSize(width: 1200, height: 300)
        let a = Desktop.areas[Desktop.screen(for: start, in: Desktop.areas)!]
        _ = Desktop.move(e, to: WindowLayout.rightThird.frame(in: a, current: start.size), within: a)
        print("taille minimale, reste à l'écran :", a.insetBy(dx: -1, dy: -1).contains(Desktop.frame(e)!), Desktop.frame(e)!)
        t.setSelectedRange(NSRange(location: 9, length: 15)); print("sélection :", Desktop.selection(of: pid))
        t.setSelectedRange(NSRange(location: 0, length: 0)); print("sans sélection :", Desktop.selection(of: pid))
        secret.stringValue = "motdepasse"; w.makeFirstResponder(secret); secret.selectText(nil); print("mot de passe :", Desktop.selection(of: pid))
        // Presse-papiers privé : celui de l'utilisateur n'est pas touché.
        let pb = NSPasteboard(name: .init("lucarne.essai")); pb.clearContents()
        let item = NSPasteboardItem(); item.setString("avant", forType: .string); item.setData(Data([1, 2, 3]), forType: .init("essai.binaire")); pb.writeObjects([item])
        let b = PasteboardBackup(pb); pb.clearContents(); pb.setString("autre", forType: .string); b.restore(pb)
        print("presse-papiers rendu :", pb.string(forType: .string) == "avant" && pb.data(forType: .init("essai.binaire")) == Data([1, 2, 3]))
        pb.releaseGlobally()
        print("espaces gardés :", SelectionSource(app: .current, text: " éssai\n").dressed("essai\n\n") == " essai\n")
        w.orderOut(nil)
    }
}
