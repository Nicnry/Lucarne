import AppKit
import LucarneCore

struct AppEntry: Sendable { let path: String; let name: String; let keys: [String] }

enum AppScanner {
    static func scan() -> [AppEntry] {
        let fm = FileManager.default
        var out: [AppEntry] = [], seen = Set<String>()
        func visit(_ dir: String, _ depth: Int) {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !f.hasPrefix(".") {
                let p = dir + "/" + f
                if f.hasSuffix(".app") { add(p) } else if depth > 0 {
                    var d: ObjCBool = false
                    if fm.fileExists(atPath: p, isDirectory: &d), d.boolValue { visit(p, depth - 1) }
                }
            }
        }
        func add(_ p: String) {
            let file = String((p as NSString).lastPathComponent.dropLast(4))
            guard seen.insert(file).inserted else { return }
            var shown = fm.displayName(atPath: p)   // nom traduit : « Réglages Système »
            if shown.hasSuffix(".app") { shown = String(shown.dropLast(4)) }
            out.append(AppEntry(path: p, name: shown, keys: Array(Set([shown, file]))))
        }
        visit("/Applications", 2); visit(NSHomeDirectory() + "/Applications", 1); visit("/System/Applications", 1)
        add("/System/Library/CoreServices/Finder.app")
        return out
    }
}

struct Command {
    let id: String, title: String, symbol: String, keywords: String
    var confirm: String? = nil
    var keepsOpen = false
    let run: () -> Void

    static func shell(_ path: String, _ args: String...) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }
    static func script(_ s: String) { shell("/usr/bin/osascript", "-e", s) }

    static let system: [Command] = {
        func pane(_ id: String, _ title: String, _ symbol: String, _ kw: String) -> Command {
            Command(id: "pane." + id, title: "Réglages : " + title, symbol: symbol, keywords: kw) {
                if let u = URL(string: "x-apple.systempreferences:" + id) { NSWorkspace.shared.open(u) }
            }
        }
        return [
            Command(id: "sys.display", title: "Éteindre l'écran", symbol: "moon", keywords: "verrouiller lock screen") { shell("/usr/bin/pmset", "displaysleepnow") },
            Command(id: "sys.sleep", title: "Mettre en veille", symbol: "powersleep", keywords: "sleep veille") { shell("/usr/bin/pmset", "sleepnow") },
            Command(id: "sys.dark", title: "Basculer mode clair / sombre", symbol: "circle.lefthalf.filled", keywords: "dark light theme sombre") {
                script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
            },
            Command(id: "sys.mute", title: "Couper ou rétablir le son", symbol: "speaker.slash", keywords: "mute volume audio") {
                script("set volume output muted (not (output muted of (get volume settings)))")
            },
            Command(id: "sys.trash", title: "Vider la corbeille", symbol: "trash", keywords: "empty trash poubelle", confirm: "Vider définitivement la corbeille ?") {
                script("tell application \"Finder\" to empty trash")
            },
            Command(id: "sys.restart", title: "Redémarrer", symbol: "arrow.clockwise", keywords: "restart reboot", confirm: "Redémarrer le Mac ?") {
                script("tell application \"System Events\" to restart")
            },
            Command(id: "sys.shutdown", title: "Éteindre le Mac", symbol: "power", keywords: "shutdown arreter", confirm: "Éteindre le Mac ?") {
                script("tell application \"System Events\" to shut down")
            },
            pane("com.apple.wifi-settings-extension", "Wi-Fi", "wifi", "reseau internet"),
            pane("com.apple.BluetoothSettings", "Bluetooth", "wave.3.right", "casque airpods"),
            pane("com.apple.Sound-Settings.extension", "Son", "speaker.wave.2", "audio volume micro"),
            pane("com.apple.Displays-Settings.extension", "Moniteurs", "display", "ecran resolution"),
            pane("com.apple.Battery-Settings.extension", "Batterie", "battery.75", "energie"),
            pane("com.apple.Keyboard-Settings.extension", "Clavier", "keyboard", "raccourcis touches"),
            pane("com.apple.Notifications-Settings.extension", "Notifications", "bell", "alertes"),
            pane("com.apple.settings.PrivacySecurity.extension", "Confidentialité et sécurité", "hand.raised", "privacy permissions"),
        ]
    }()
}

struct Clip: Identifiable {
    enum Content { case text(String), image(Data, NSPasteboard.PasteboardType, thumbnail: NSImage, width: Int, height: Int) }
    let id = "clip:" + UUID().uuidString
    let date = Date()
    let content: Content
    var text: String? { if case .text(let s) = content { s } else { nil } }
    var image: Data? { if case .image(let d, _, _, _, _) = content { d } else { nil } }

    func copy() {
        switch content {
        case .text(let s): copyToClipboard(s)
        case .image(let d, let t, _, _, _): NSPasteboard.general.clearContents(); NSPasteboard.general.setData(d, forType: t)
        }
    }
    /// La miniature est lue sans décoder toute l'image, et les dimensions absurdes sont refusées.
    static func image(_ d: Data, _ type: NSPasteboard.PasteboardType) -> Clip? {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0, w < 30_000, h < 30_000, w * h < 120_000_000,
              let t = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 900] as CFDictionary) else { return nil }
        return Clip(content: .image(d, type, thumbnail: NSImage(cgImage: t, size: NSSize(width: t.width, height: t.height)), width: w, height: h))
    }
}

/// Historique du presse-papiers : désactivé par défaut, en mémoire seulement, jamais écrit sur le disque.
final class ClipboardHistory {
    private(set) var entries: [Clip] = []
    private static let imageBudget = 120_000_000, imageLimit = 25_000_000
    private var timer: Timer?
    /// Remplacé pendant les essais, pour ne pas toucher au vrai presse-papiers.
    var board = NSPasteboard.general
    private var change = 0
    /// Vrai pendant un copier ou coller automatique : il ne doit pas entrer dans l'historique.
    var paused = false { didSet { if !paused { change = board.changeCount } } }
    private let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"]

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "clipboard") }
        set { UserDefaults.standard.set(newValue, forKey: "clipboard"); apply() }
    }

    func apply() {
        timer?.invalidate(); timer = nil
        guard enabled else { entries = []; return }
        change = board.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.poll() }
        timer?.tolerance = 0.2
    }

    private func poll() {
        let pb = board
        guard !paused, pb.changeCount != change else { return }
        change = pb.changeCount
        let types = (pb.types ?? []).map(\.rawValue)
        guard !types.contains(where: skip.contains) else { return }
        if let s = pb.string(forType: .string) {
            guard s.utf8.count < 200_000, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            entries.removeAll { $0.text == s }
            add(Clip(content: .text(s)))
        } else if !types.contains(NSPasteboard.PasteboardType.fileURL.rawValue), let t = [NSPasteboard.PasteboardType.png, .tiff].first(where: { types.contains($0.rawValue) }),
                  let d = pb.data(forType: t), d.count <= Self.imageLimit {
            let now = change
            DispatchQueue.global(qos: .utility).async {
                let clip = Clip.image(d, t)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let clip, self.enabled else { return }
                    self.entries.removeAll { $0.image == d }
                    // Un autre texte a pu être copié pendant ce temps : il reste le plus récent.
                    self.add(clip, at: now == self.change || self.entries.isEmpty ? 0 : 1)
                }
            }
        }
    }

    private func add(_ c: Clip, at i: Int = 0) {
        entries.insert(c, at: min(i, entries.count))
        if entries.count > 100 { entries.removeLast() }
        // Les images les plus anciennes partent d'abord.
        var total = 0
        entries.removeAll { e in guard let n = e.image?.count else { return false }; total += n; return total > Self.imageBudget }
    }
    func remove(_ id: String) { entries.removeAll { $0.id == id } }
}

/// Recherche dans le contenu, déléguée à l'index Spotlight déjà présent sur le Mac.
final class ContentSearch {
    private var process: Process?
    func cancel() { if process?.isRunning == true { process?.terminate() }; process = nil }

    func run(_ query: String, done: @escaping ([String]) -> Void) {
        cancel()
        let safe = query.filter { !"\"\\*'".contains($0) }.trimmingCharacters(in: .whitespaces)
        let roots = SearchFolders.current
        guard !Spotlight.isOff, safe.count >= 4, !roots.isEmpty else { return done([]) }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = roots.flatMap { ["-onlyin", $0] } + ["kMDItemTextContent == \"\(safe)*\"cdw"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return done([]) }
        process = p
        DispatchQueue.global(qos: .userInitiated).async {
            let d = out.fileHandleForReading.readDataToEndOfFile()
            // Copies, dépendances et sorties de compilation : du bruit.
            let noise = ["/node_modules/", "/__pycache__/", "/Pods/", "/DerivedData/", "/venv/", "/target/debug/", "/target/release/", "/."]
            let list = String(decoding: d, as: UTF8.self).split(separator: "\n").map(String.init)
                .filter { p in !noise.contains(where: p.contains) }
            DispatchQueue.main.async { done(Array(list.prefix(200))) }
        }
    }
}

enum Terminal {
    static func claude(directory: String, resume: String? = nil) { run(.claude, resume.map { ["--resume", $0] } ?? [], directory: directory) }

    /// Ouvre l'outil dans Ghostty si présent, sinon dans Terminal.
    static func run(_ provider: AIProvider, _ arguments: [String], directory: String) {
        guard let exe = provider.executable else { return }
        let args = [exe] + arguments
        if FileManager.default.fileExists(atPath: "/Applications/Ghostty.app") {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = ["-na", "Ghostty", "--args", "--working-directory=" + directory, "-e"] + args
            try? p.run()
            return
        }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lucarne-\(UUID()).command")
        let body = "#!/bin/zsh -l\nrm -f -- \"$0\"\ncd \(q(directory)) && exec \(args.map(q).joined(separator: " "))\n"
        try? body.write(to: file, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        NSWorkspace.shared.open(file)
    }
}

extension Clip {
    /// Ce que la recherche compare.
    var names: String { text ?? "image capture photo" }
}
