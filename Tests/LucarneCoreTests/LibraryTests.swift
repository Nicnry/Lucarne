import Foundation
import Testing
@testable import LucarneCore

@Test func snippetsExpandOnce() {
    let s = Snippet(name: "n", text: "Le {date} à {heure} : {presse-papiers} {inconnu} {")
    #expect(s.expanded(now: Date(timeIntervalSince1970: 0), clipboard: "{date}", zone: TimeZone(identifier: "UTC")!) == "Le 1 janvier 1970 à 0:00 : {date} {inconnu} {")
    #expect(Snippet(name: "", text: "[{presse-papiers}]").expanded(clipboard: nil) == "[]")
}

@Test func linksCannotBeRedirected() {
    let l = QuickLink(name: "GitHub", address: "https://github.com/search?q={q}")
    #expect(l.url("a&b=c/é #")?.absoluteString == "https://github.com/search?q=a%26b%3Dc%2F%C3%A9%20%23")
    #expect(QuickLink.clean(" github.com/a ") == "https://github.com/a" && QuickLink.clean("localhost:3000") == "https://localhost:3000")
    #expect(QuickLink.clean("obsidian://open?vault={q}") != nil && QuickLink.clean("mailto:a@b.fr") == "mailto:a@b.fr")
    #expect(QuickLink.clean("") == nil && QuickLink.clean("deux mots") == nil && QuickLink.clean("https://{q}.fr/") == nil && QuickLink.clean("https://") == nil)
}

@Test func aliasesAndConflicts() throws {
    var l = Library()
    let gh = QuickLink(id: "link:1", name: "GitHub", address: "https://github.com/search?q={q}")
    l.links = [gh]
    l.shortcuts = ["link:1": Shortcut(title: "GitHub", alias: "gh", key: .init(code: 5, modifiers: 1, label: "⌃⌥ G")), "app:x": Shortcut(title: "X", alias: "ghx")]
    #expect(l.match("gh lucarne")! == ("link:1", "lucarne") && l.match("GH")! == ("link:1", "") && l.match("ghx")! == ("app:x", ""))
    #expect(l.match("github swift ui")! == ("link:1", "swift ui") && l.match("ghz") == nil && l.match("") == nil)
    #expect(l.conflict(Shortcut(title: "Y", alias: "Gh"), for: "y") != nil && l.conflict(Shortcut(title: "G", alias: "gh"), for: "link:1") == nil)
    #expect(l.conflict(Shortcut(title: "Y", key: .init(code: 5, modifiers: 1, label: "")), for: "y") != nil)
    #expect(l.conflict(Shortcut(title: "Y", alias: "a b"), for: "y") != nil && l.conflict(Shortcut(title: "Y", alias: "doc:"), for: "y") != nil)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lucarne-lib-\(UUID()).json")
    LibraryStore(url: url).update { $0 = l }
    #expect(LibraryStore(url: url).library == l)
    #expect((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? Int == 0o600)
    try Data("cassé".utf8).write(to: url)
    #expect(LibraryStore(url: url).library == Library())
    let dir = url.deletingLastPathComponent(), kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(url.lastPathComponent) }
    #expect(kept.count == 1 && kept[0].contains("illisible"))
    kept.forEach { try? FileManager.default.removeItem(at: dir.appendingPathComponent($0)) }
}
