import Foundation
import Testing
@testable import LucarneCore

@Test func fileChanges() throws {
    let dir = NSTemporaryDirectory() + "lucarne-diff-\(UUID())"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let text = (1...20).map { "ligne \($0)" }.joined(separator: "\n") + "\n"
    try text.write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
    func edit(_ o: String, _ n: String, _ extra: [String: Any] = [:]) -> FileChange? {
        FileChange(tool: "Edit", input: ["file_path": dir + "/a.txt", "old_string": o, "new_string": n].merging(extra) { $1 }, directory: dir)
    }
    let c = try #require(edit("ligne 10", "LIGNE 10\nen plus"))
    #expect(c.added == 2 && c.removed == 1 && c.note == nil)
    #expect(c.lines.first == .init(.gap, "6 lignes inchangées") && c.lines.last == .init(.gap, "7 lignes inchangées"))
    #expect(c.lines.contains(.init(.removed, "ligne 10", 10)) && c.lines.contains(.init(.added, "en plus", 11)) && c.lines.contains(.init(.same, "ligne 11", 12)))
    #expect(edit("ligne 1", "x", ["replace_all": true])?.added == 11)
    #expect(edit("absent", "x")?.note != nil)
    #expect(edit("ligne 10", "x", ["inconnu": 1]) == nil)   // champ inconnu : texte brut, rien de caché
    let w = FileChange(tool: "Write", input: ["file_path": "neuf.txt", "content": "a\nb"], directory: dir)
    #expect(w?.added == 2 && w?.note == "Nouveau fichier.")
    #expect(FileChange(tool: "Write", input: ["file_path": "a.txt", "content": text + "fin\n"], directory: dir)?.added == 1)
    #expect(FileChange(tool: "Bash", input: ["command": "ls"], directory: dir) == nil)
    let p = FileChange(tool: "Patch", input: ["files": ["x"], "diff": "x (update)\n@@ -1 +1 @@\n-a\n+b"], directory: dir)
    #expect(p?.added == 1 && p?.removed == 1)
    #expect(FileChange.visible("ok\u{202E}fin") == "ok⟨U+202E⟩fin" && FileChange.visible("a\r") == "a" && FileChange.visible("é 👍\t") == "é 👍\t")
    #expect(FileChange.diff("a\r\nb\r\n", "a\r\nc\r\n", context: 3).count == 3)
    // Une modification énorme reste montrée en entier.
    let big = (0..<5000).map(String.init).joined(separator: "\n")
    #expect(FileChange.diff("", big, context: 3).count == 5000)
}

@Test func markdownBlocks() {
    let b = MarkdownBlock.parse("# T\n| a | b |\n|---|--:|\n| `x|y` | 1 |\n| seul |\n\n```swift\nlet a = 1\n```\n> cit\n---\na | b")
    #expect(b == [.heading("T", level: 1), .table(header: ["a", "b"], rows: [["`x|y`", "1"], ["seul", ""]], trailing: [false, true]),
                  .code("let a = 1", language: "swift"), .quote("cit"), .rule, .line("a | b", marker: nil, indent: 0)])
    #expect(MarkdownBlock.parse("```py\nx") == [.code("x", language: "py")])   // réponse en cours d'écriture
}

@Test func highlighting() {
    func kinds(_ s: String, _ l: String) -> [String] { Highlighter.spans(s, language: l).map { "\($0.kind):\(s[$0.range])" } }
    #expect(kinds("let a = \"x // y\" // fin", "swift") == ["keyword:let", "string:\"x // y\"", "comment:// fin"])
    #expect(kinds("echo $# # note", "sh") == ["keyword:echo", "comment:# note"])
    #expect(kinds("SELECT 12", "sql") == ["keyword:SELECT", "number:12"])
    #expect(kinds("let x", "inconnu").isEmpty)
    for s in ["\"", "\"\\", "/*", "'''", "`a\n", "é\u{301}\""] { _ = kinds(s, "js"); _ = kinds(s, "python") }
}
