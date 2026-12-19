import AppKit
import LucarneCore

/// Index de Spotlight coupé ou rétabli, et veilleurs qui rendent tout à macOS si Lucarne est supprimée.
enum Spotlight {
    enum Outcome { case done, cancelled, failed }
    private static let fm = FileManager.default
    private static let queue = DispatchQueue(label: "lucarne.spotlight", qos: .userInitiated)
    private static var marker: String { supportDirectory.appendingPathComponent("spotlight-off").path }
    private static let agentPlist = NSHomeDirectory() + "/Library/LaunchAgents/\(SpotlightGuard.agentLabel).plist"
    /// Absent quand le programme est lancé hors d'une app, ou pour un essai : ne rien installer.
    private static let app: String? = {
        let u = Bundle.main.bundleURL
        return u.pathExtension == "app" && !CommandLine.arguments.contains("--snapshot") ? u.path : nil
    }()

    static var isOff: Bool { fm.fileExists(atPath: SpotlightGuard.daemonPath) && fm.fileExists(atPath: marker) }

    static func disable(_ done: @escaping (Outcome) -> Void) {
        guard let app else { return done(.failed) }
        queue.async {
            fm.createFile(atPath: marker, contents: nil)
            let r = administrator(SpotlightGuard.disableCommand(app: app, marker: marker), "Lucarne veut désactiver Spotlight.")
            if r != .done { try? fm.removeItem(atPath: marker) }
            DispatchQueue.main.async { done(r) }
        }
    }

    /// Sans mot de passe : le veilleur voit le marqueur disparaître. Il n'est demandé que si rien ne se passe.
    static func enable(_ done: @escaping (Outcome) -> Void) {
        queue.async {
            try? fm.removeItem(atPath: marker)
            let limit = Date() + 15
            while fm.fileExists(atPath: SpotlightGuard.daemonPath), Date() < limit { usleep(300_000) }
            var r = Outcome.done
            if fm.fileExists(atPath: SpotlightGuard.daemonPath) {
                r = administrator(SpotlightGuard.enableCommand, "Lucarne veut réactiver Spotlight.")
                // Toujours coupé : le réglage doit continuer à le dire.
                if r != .done { fm.createFile(atPath: marker, contents: nil) }
            }
            DispatchQueue.main.async { done(r) }
        }
    }

    private static func administrator(_ command: String, _ prompt: String) -> Outcome {
        let p = Process(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", SpotlightGuard.appleScript(command, prompt: prompt)]
        p.standardOutput = FileHandle.nullDevice; p.standardError = err
        guard (try? p.run()) != nil else { return .failed }
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return p.terminationStatus == 0 ? .done : message.contains("-128") ? .cancelled : .failed
    }

    /// Tant que Lucarne occupe ⌘ Espace, un veilleur le rendra à Spotlight si l'app est supprimée.
    static func guardShortcut(_ on: Bool) {
        guard let app else { return }
        queue.async {
            let wanted = SpotlightGuard.agent(app: app, marker: marker, plist: agentPlist), target = "gui/\(getuid())"
            let loaded = launchctl("print", target + "/" + SpotlightGuard.agentLabel)
            if on, loaded, fm.contents(atPath: agentPlist) == wanted { return }
            if loaded { _ = launchctl("bootout", target + "/" + SpotlightGuard.agentLabel) }
            guard on else { try? fm.removeItem(atPath: agentPlist); return }
            try? fm.createDirectory(atPath: (agentPlist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            guard (try? wanted.write(to: URL(fileURLWithPath: agentPlist), options: .atomic)) != nil else { return }
            // launchd met parfois un instant à oublier l'ancien.
            for _ in 0..<5 { if launchctl("bootstrap", target, agentPlist) { return }; usleep(500_000) }
        }
    }

    private static func launchctl(_ args: String...) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
