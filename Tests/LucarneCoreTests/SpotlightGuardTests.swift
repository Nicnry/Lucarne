import Foundation
import Testing
@testable import LucarneCore

/// Les vrais scripts des veilleurs, avec les commandes système remplacées par un journal.
final class SpotlightGuardTests {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lucarne garde d'essai \(UUID())")
    var app: String { dir.path + "/Lucarne d'essai.app" }
    var marker: String { dir.path + "/off" }
    var plist: String { dir.path + "/job.plist" }
    var log: String { (try? String(contentsOfFile: dir.path + "/log", encoding: .utf8)) ?? "" }

    init() throws {
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        for f in [marker, plist] { FileManager.default.createFile(atPath: f, contents: nil) }
        try "#!/bin/sh\necho \"$@\" >> \"$LOG\"\nexit ${FAIL:-0}\n".write(toFile: dir.path + "/fake", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path + "/fake")
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func run(_ script: String, delay: String = "0", fail: Bool = false) throws {
        var s = script
        for c in ["/usr/bin/mdutil", "/usr/bin/defaults", "/bin/launchctl", "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"] {
            s = s.replacingOccurrences(of: c, with: "\"$FAKE\" " + (c as NSString).lastPathComponent)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", s, "essai", app, marker, plist, delay]
        p.environment = ["FAKE": dir.path + "/fake", "LOG": dir.path + "/log", "PATH": "/usr/bin:/bin", "FAIL": fail ? "1" : "0"]
        try p.run(); p.waitUntilExit()
    }
    func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }

    @Test func nothingWhileInstalled() throws {
        try run(SpotlightGuard.daemonScript); try run(SpotlightGuard.agentScript)
        #expect(log.isEmpty && exists(marker) && exists(plist))
    }
    @Test func indexReturnsWhenAppIsRemoved() throws {
        try FileManager.default.removeItem(atPath: app)
        try run(SpotlightGuard.daemonScript)
        #expect(log.contains("mdutil -i on / /System/Volumes/Data") && log.contains("launchctl bootout system/") && !exists(plist))
    }
    @Test func indexReturnsWhenAsked() throws {
        try FileManager.default.removeItem(atPath: marker)
        try run(SpotlightGuard.daemonScript, delay: "60")   // sans attendre
        #expect(log.contains("mdutil -i on") && !exists(plist))
    }
    /// En cas d'échec, le veilleur reste pour réessayer.
    @Test func daemonStaysOnFailure() throws {
        try FileManager.default.removeItem(atPath: marker)
        try run(SpotlightGuard.daemonScript, fail: true)
        #expect(exists(plist) && !log.contains("bootout"))
    }
    @Test func shortcutReturnsWhenAppIsRemoved() throws {
        try FileManager.default.removeItem(atPath: app)
        try run(SpotlightGuard.agentScript)
        #expect(log.contains("AppleSymbolicHotKeys -dict-add 64") && log.contains("activateSettings -u") && !exists(marker) && !exists(plist))
    }
    @Test func updateIsNotARemoval() throws {
        try FileManager.default.removeItem(atPath: app)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [app] in try? FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true) }
        try run(SpotlightGuard.daemonScript, delay: "2")
        #expect(log.isEmpty && exists(plist))
    }
    /// AppleScript puis sh doivent rendre la commande intacte, apostrophes et guillemets compris.
    @Test func quoting() throws {
        let xml = String(decoding: SpotlightGuard.daemon(app: app, marker: marker), as: UTF8.self)
        let s = SpotlightGuard.appleScript("/usr/bin/printf '%s' " + SpotlightGuard.quote(xml) + " > " + SpotlightGuard.quote(plist), prompt: "x")
            .replacingOccurrences(of: " with prompt \"x\" with administrator privileges", with: "")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", s]
        try p.run(); p.waitUntilExit()
        #expect(FileManager.default.contents(atPath: plist) == Data(xml.utf8))
        let d = try #require(try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil) as? [String: Any])
        #expect((d["ProgramArguments"] as? [String])?[4] == app)
    }
}
