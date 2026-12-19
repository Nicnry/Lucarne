import AppKit

signal(SIGPIPE, SIG_IGN)   // écrire à un `claude` terminé ne doit pas tuer l'app
// Jusqu'à la 0.6, l'app s'appelait local.lucarne : reprendre ses réglages, une fois.
if Bundle.main.bundleIdentifier == "local.lucarne.app", !UserDefaults.standard.bool(forKey: "migrated") {
    for (k, v) in UserDefaults.standard.persistentDomain(forName: "local.lucarne") ?? [:] { UserDefaults.standard.set(v, forKey: k) }
    UserDefaults.standard.set(true, forKey: "migrated")
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
