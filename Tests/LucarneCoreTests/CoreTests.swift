import Foundation
import Testing
@testable import LucarneCore

func s(_ q: String, _ names: String...) -> Int { Fuzzy.score(query: q, names: names) }

@Test func fuzzyRanking() {
    #expect(s("safari", "Safari") == 1000)
    #expect(s("reglages", "Réglages Système") > 800)
    #expect(s("vsc", "Visual Studio Code") > 600)
    #expect(s("code", "Visual Studio Code") > s("code", "Barcodes"))
    #expect(s("code studio", "Visual Studio Code") > 0)
    #expect(s("xyz", "Safari") == 0)
    #expect(s("", "Safari") == 0)
}

@Test(arguments: [("12*(3+4)", 84.0), ("2^10", 1024), ("15% de 240", 36), ("200 + 10%", 220), ("1 200,50 * 2", 2401), ("-3+5", 2),
                  ("sqrt(16)", 4), ("50 * 10%", 5), ("2^3^2", 512), ("20 c en f", 68)])
func calculates(_ input: String, _ expected: Double) throws {
    #expect(abs(try #require(Calculator.evaluate(input)) - expected) < 1e-6)
}

@Test(arguments: ["safari", "42", "2026-12-19", "1/0", "3 +", "(2", "iphone 15", "", "5 km en kg", "pi", "facture 2024"])
func notACalculation(_ input: String) { if input != "pi" { #expect(Calculator.evaluate(input) == nil) } }

@Test func deepNestingDoesNotCrash() { #expect(Calculator.evaluate(String(repeating: "(", count: 50_000) + "1+1") == nil) }
@Test func manySignsDoNotCrash() { _ = Calculator.evaluate(String(repeating: "-", count: 200) + "1+1") }

@Test func usageLearns() {
    let u = UsageStore(url: nil)
    u.record("a", query: "sa", now: 1000)
    #expect(u.bonus("a", query: "SA", now: 1000) > u.bonus("a", query: "x", now: 1000))
    #expect(u.bonus("b", query: "sa", now: 1000) == 0)
    #expect(u.bonus("a", query: "x", now: 1000 + 90 * 86400) < u.bonus("a", query: "x", now: 1000))
}

@Test func fileIndexFollowsChanges() async throws {
    // FSEvents renvoie des chemins réels : /var est un lien vers /private/var.
    let base = URL(fileURLWithPath: "/private" + FileManager.default.temporaryDirectory.path + "/lucarne-\(UUID())").path
    let fm = FileManager.default
    try fm.createDirectory(atPath: base + "/2024/node_modules", withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: base) }
    fm.createFile(atPath: base + "/2024/Facture été.pdf", contents: nil)
    fm.createFile(atPath: base + "/2024/node_modules/facture.js", contents: nil)
    let index = FileIndex(roots: [base])
    await withCheckedContinuation { c in index.start { c.resume() } }
    #expect(index.search("facture ete", limit: 9).map(\.path) == [base + "/2024/Facture été.pdf"])
    #expect(index.search("2024 facture", limit: 9).count == 1)

    try fm.createDirectory(atPath: base + "/neuf/sous", withIntermediateDirectories: true)
    fm.createFile(atPath: base + "/neuf/sous/contrat.txt", contents: nil)
    try fm.removeItem(atPath: base + "/2024")
    for _ in 0..<60 {
        if !index.search("contrat", limit: 1).isEmpty, index.search("facture", limit: 1).isEmpty { return }
        try await Task.sleep(for: .milliseconds(100))
    }
    Issue.record("l'index n'a pas suivi les changements")
}

@Test func parsesClaudeStream() throws {
    func one(_ j: String) -> AIEvent? { AIEvent.parse(Data(j.utf8)).first }
    guard case .text("bonjour") = one(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"bonjour"}},"parent_tool_use_id":null}"#) else { Issue.record(); return }
    let req = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm x"},"permission_suggestions":[{"type":"addRules","destination":"localSettings"},{"type":"setMode","mode":"acceptEdits","destination":"session"}]}}"#
    guard case .permission(let p) = one(req) else { Issue.record(); return }
    #expect(p.detail == "rm x")
    guard case .toolResult(_, false, 5) = one(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":[{"type":"text","text":"abcde"}]}]}}"#) else { Issue.record(); return }
    guard case .turnEnded(let e) = one(#"{"type":"result","subtype":"success","is_error":true,"result":"Non connecté"}"#) else { Issue.record(); return }
    #expect(e == "Non connecté")
    #expect(AIEvent.parse(Data("pas du json".utf8)).isEmpty)
}

@Test func questionModeHasNoShell() {
    let a = ClaudeProcess.arguments(AIOptions(mode: .question, directory: "/", effort: "high", instructions: "Tutoie-moi.", web: true))
    #expect(a[a.firstIndex(of: "--tools")! + 1] == "Read,WebSearch")
}


func request(_ tool: String, _ input: [String: Any]) -> PermissionRequest { PermissionRequest(id: "r", tool: tool, summary: nil, input: input) }

@Test func policyAsksUnlessGranted() throws {
    let fm = FileManager.default, base = NSTemporaryDirectory() + "lucarne-policy-\(UUID())", dir = base + "/projet"
    try fm.createDirectory(atPath: dir + "/src", withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: base) }
    for f in ["projet/a.txt", "dehors.txt"] { fm.createFile(atPath: base + "/" + f, contents: Data("x".utf8)) }
    try fm.createSymbolicLink(atPath: dir + "/lien.txt", withDestinationPath: base + "/dehors.txt")
    try fm.createSymbolicLink(atPath: dir + "/mort.txt", withDestinationPath: base + "/absent.txt")
    func read(_ p: String) -> PermissionRequest { request("Read", ["file_path": p]) }

    var p = AccessPolicy(mode: .agent, folder: dir)
    #expect(!p.allows(read(dir + "/a.txt")))
    p.allow(.readFolder)
    #expect(p.allows(read(dir + "/a.txt")) && p.allows(request("Grep", ["pattern": "x"])) && p.allows(request("Glob", ["pattern": "**/*"])))
    for escape in [dir + "/lien.txt", dir + "/../dehors.txt", base + "/dehors.txt", dir + "-autre/a", "/etc/hosts"] { #expect(!p.allows(read(escape)), "\(escape)") }
    #expect(!p.allows(request("Glob", ["pattern": "../*"])) && !p.allows(request("Grep", ["pattern": "x", "path": "/etc"])))
    #expect(!p.allows(request("Edit", ["file_path": dir + "/a.txt"])))

    p.allow(.editFolder)
    #expect(p.allows(request("Write", ["file_path": dir + "/src/neuf.txt"])))
    for f in ["/.git/hooks/pre-commit", "/.claude/settings.json", "/lien.txt", "/mort.txt", "/src/../../x"] { #expect(!p.allows(request("Write", ["file_path": dir + f])), "\(f)") }

    p.allow(.command("ls"))
    #expect(p.allows(request("Bash", ["command": "ls"])) && !p.allows(request("Bash", ["command": "ls; cat .env"])))
    #expect(!p.allows(request("Inconnu", [:])))
}

@Test func questionOnlyReadsSharedFiles() throws {
    let f = NSTemporaryDirectory() + "lucarne-\(UUID()).txt"
    FileManager.default.createFile(atPath: f, contents: Data())
    defer { try? FileManager.default.removeItem(atPath: f) }
    var p = AccessPolicy(mode: .question, folder: NSTemporaryDirectory())
    let web = request("WebSearch", ["query": "météo"])
    #expect(p.allows(web))
    #expect(!p.allows(request("Read", ["file_path": f])) && p.grant(for: request("Read", ["file_path": f])) == nil)
    p.share([f])
    #expect(p.allows(request("Read", ["file_path": f])))
    #expect(!p.allows(web))   // la requête pourrait citer le fichier
}

@Test func codexProtocolFlow() throws {
    func rpc(_ c: inout CodexProtocol, _ j: String) throws -> ([AIEvent], [[String: Any]]) {
        c.receive(try #require(JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any]))
    }
    var c = CodexProtocol(options: .init(mode: .agent, directory: "/tmp"))
    #expect(c.send("salut").isEmpty)   // en attente de la conversation
    let start = try rpc(&c, #"{"id":"config","result":{"config":{"mcp_servers":{"a.b":{"command":"x"}}}}}"#).1[0]
    let params = try #require(start["params"] as? [String: Any]), config = try #require(params["config"] as? [String: Any])
    #expect(start["method"] as? String == "thread/start" && params["approvalPolicy"] as? String == "untrusted")
    #expect((config["mcp_servers"] as? [String: [String: Bool]])?["a.b"]?["enabled"] == false)
    #expect("\(config["permissions.lucarne"]!)".contains(".env"))
    #expect(try rpc(&c, #"{"id":"thread","result":{"thread":{"id":"t1"},"model":"m","instructionSources":[]}}"#).1.first?["method"] as? String == "turn/start")

    guard case .permission(let p) = try rpc(&c, #"{"id":7,"method":"item/commandExecution/requestApproval","params":{"kind":"command","command":"ls","cwd":"/tmp"}}"#).0.first else { Issue.record(); return }
    #expect(p.detail == "ls" && p.tool == "Bash")
    let reply = try #require(c.answer(p.id, allow: false).first)
    #expect(reply["id"] as? Int == 7 && (reply["result"] as? [String: String])?["decision"] == "decline")
    #expect(c.answer(p.id, allow: true).isEmpty)   // une seule réponse possible

    guard case .permission(let r) = try rpc(&c, #"{"id":8,"method":"item/commandExecution/requestApproval","params":{"kind":"command","command":"ls","cwd":"/tmp","approvalId":"sandbox-retry:1"}}"#).0.first else { Issue.record(); return }
    var policy = AccessPolicy(mode: .agent, folder: "/tmp")
    policy.allow(.command("ls"))
    #expect(policy.allows(p) && !policy.allows(r))   // sortir de l'isolation se redemande toujours
    #expect(try rpc(&c, #"{"id":9,"method":"item/permissions/requestApproval","params":{}}"#).1.first?["error"] != nil)
}

@Test func codexQuestionHasNoDisk() {
    let p = CodexProtocol(options: .init(mode: .question, directory: "/tmp")).threadParameters(servers: [])
    let files = ((p["config"] as? [String: Any])?["permissions.lucarne"] as? [String: Any])?["filesystem"] as? [String: String]
    #expect(files == [":minimal": "read"] && CodexProtocol.arguments(.question).contains("shell_tool"))
}

@Test func ollamaIgnoresCloudModels() {
    let j = #"{"models":[{"name":"llama3:8b"},{"name":"gros:120b-cloud"},{"name":"autre","remote_host":"https://ollama.com:443"}]}"#
    #expect(OllamaChat.parseModels(Data(j.utf8)) == ["llama3:8b"])
}

@Test func layoutsTileExactly() {
    let area = CGRect(x: 1441, y: 25, width: 1511, height: 957), any = CGSize(width: 800, height: 600)
    func f(_ l: WindowLayout) -> CGRect { l.frame(in: area, current: any) }
    #expect(f(.leftHalf).maxX == f(.rightHalf).minX && f(.rightHalf).maxX == area.maxX)
    #expect(f(.leftThird).maxX == f(.centerThird).minX && f(.centerThird).maxX == f(.rightThird).minX)
    #expect(f(.leftTwoThirds).maxX == f(.rightThird).minX && f(.topLeft).maxY == f(.bottomLeft).minY)
    #expect(f(.maximize) == area)
    for l in WindowLayout.allCases { #expect(area.contains(f(l)), "\(l)") }
    #expect(WindowLayout.center.frame(in: area, current: CGSize(width: 9999, height: 9999)) == area)
    let small = CGRect(x: 0, y: 0, width: 1000, height: 700)
    #expect(small.contains(WindowLayout.transfer(CGRect(x: 2000, y: 300, width: 900, height: 650), from: area, to: small)))
    #expect(WindowLayout.transfer(f(.maximize), from: area, to: small) == small)
}

@Test func filterPrefixes() {
    #expect(SearchFilter.parse("doc: facture")?.0 == .documents && SearchFilter.parse("doc: facture")?.rest == "facture")
    #expect(SearchFilter.parse("IMG:")?.0 == .images)
    for s in ["facture", "https://a.fr", "note: x", "website", ""] { #expect(SearchFilter.parse(s) == nil) }
    #expect(SearchFilter.parse("Web: météo Lyon")?.0 == .web && SearchFilter.parse("Web: météo Lyon")?.rest == "météo Lyon")
    #expect(SearchFilter.allCases.map(\.alias) == ["all:", "app:", "doc:", "img:", "folder:", "cmd:", "conv:", "clip:", "web:"])
    #expect(SearchFilter.parse("dossier: x")?.0 == .folders && SearchFilter.parse("tout: x")?.0 == .all)
    for f in SearchFilter.allCases { #expect(SearchFilter.parse(f.alias + " x")?.0 == f) }
}

@Test func modelCatalogs() {
    let c = AIModel.claude([["value": "default", "resolvedModel": "m-5", "supportedEffortLevels": ["low", "max"]], ["value": "opus", "resolvedModel": "m-5", "displayName": "Opus 5"],
                            ["value": "m-4", "displayName": "Opus 4", "overflow": true]])
    #expect(c.map(\.name) == ["Par défaut (Opus 5)", "Opus 5", "Opus 4"] && c[0].id == "" && c[0].efforts == ["low", "max"] && c[2].older && !c[1].older)
    let x = AIModel.codex([["model": "a", "displayName": "A", "isDefault": true, "supportedReasoningEfforts": [["reasoningEffort": "high"]]], ["model": "b", "hidden": true]])
    #expect(x.map(\.id) == ["", "a"] && x[0].efforts == ["high"])
    let agent = ClaudeProcess.arguments(AIOptions(mode: .agent, directory: "/", effort: "max", instructions: "Court."))
    #expect(agent.contains("--append-system-prompt") && agent[agent.firstIndex(of: "--effort")! + 1] == "max")
    let quiet = ClaudeProcess.arguments(AIOptions(mode: .question, directory: "/"))
    #expect(quiet[quiet.firstIndex(of: "--tools")! + 1] == "Read" && !quiet.contains("--effort"))
}

@Test func usageAccounting() throws {
    let j = #"{"type":"result","subtype":"success","model_usage_since_last_result":{"claude-haiku-5-5":{"inputTokens":2,"outputTokens":4,"cacheReadInputTokens":9,"cacheCreationInputTokens":600,"costUSD":0.01}}}"#
    guard case .usage(let u)? = AIEvent.parse(Data(j.utf8)).first else { Issue.record(); return }
    #expect(u == [TurnUsage(model: "claude-haiku-5-5", input: 602, output: 4, cached: 9, cost: 0.01)])
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Europe/Paris")!
    let now = try #require(AIPlan.date("2026-12-19T13:50:00.000Z"))
    #expect(AIPlan.date("2026-12-19T13:50:00+00:00") == now)
    var log = AIUsageLog()
    log.add(u, provider: .claude, mode: .question, now: now, calendar: cal)
    log.add(u + [TurnUsage(model: "b", output: 1)], provider: .claude, mode: .agent, now: now.addingTimeInterval(-8 * 86400), calendar: cal)
    log.add(u, provider: .codex, mode: .agent, now: now, calendar: cal)
    let week = log.summary(.claude, days: 7, now: now, calendar: cal), month = log.summary(.claude, days: 30, now: now, calendar: cal)
    #expect(week.total.answers == 1 && week.total.tokens == 606 && week.days.count == 7 && week.days.last?.entry.tokens == 606)
    #expect(month.total.answers == 2 && month.models.map(\.name) == ["claude-haiku-5-5", "b"])
}

@Test func planLimits() throws {
    func o(_ s: String) throws -> [String: Any] { try #require(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]) }
    let c = AIPlan.claude(try o(#"{"subscription_type":"pro","rate_limits":{"five_hour":{"utilization":43,"resets_at":"2026-12-19T13:50:00+00:00"},"seven_day":{"utilization":15},"seven_day_opus":null,"extra":{"utilization":1}}}"#))
    #expect(c.name == "Pro" && c.quotas.map(\.label) == ["Session de 5 h", "Semaine"] && c.quotas[0].percent == 43 && c.quotas[0].resets != nil)
    let x = AIPlan.codex(try o(#"{"rateLimits":{"planType":"plus","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":1797688200},"secondary":{"usedPercent":80,"windowDurationMins":10080}}}"#))
    #expect(x.quotas.map(\.label) == ["Session de 5 h", "Semaine"] && x.quotas[1].percent == 80)
}

@Test func codexUsageCountsOnce() throws {
    var c = CodexProtocol(options: .init(mode: .question, directory: "/tmp", resume: "t"))
    func rpc(_ j: String) throws -> [AIEvent] { c.receive(try #require(JSONSerialization.jsonObject(with: Data(j.utf8)) as? [String: Any])).0 }
    func tokens(_ i: Int, _ o: Int, last: Int) -> String { #"{"method":"thread/tokenUsage/updated","params":{"tokenUsage":{"total":{"inputTokens":\#(i),"cachedInputTokens":0,"outputTokens":\#(o)},"last":{"inputTokens":\#(last),"cachedInputTokens":0,"outputTokens":1}}}}"# }
    _ = try rpc(tokens(100, 10, last: 5))   // rappel de la conversation reprise
    _ = try rpc(#"{"method":"turn/started","params":{"turn":{"id":"u"}}}"#)
    _ = try rpc(tokens(120, 12, last: 20)); _ = try rpc(tokens(120, 12, last: 20)); _ = try rpc(tokens(150, 15, last: 30))
    guard case .usage(let u)? = try rpc(#"{"method":"turn/completed","params":{"turn":{"status":"completed"}}}"#).first else { Issue.record(); return }
    #expect(u.first?.input == 50 && u.first?.output == 5)
}

@Test func projectSettingsNeedTrust() throws {
    let fm = FileManager.default, root = NSTemporaryDirectory() + "lucarne-trust-\(UUID())", sub = root + "/a/b"
    try fm.createDirectory(atPath: sub, withIntermediateDirectories: true); try fm.createDirectory(atPath: root + "/.claude", withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: root) }
    func put(_ f: String, _ s: String) throws { try s.write(toFile: root + "/.claude/" + f, atomically: true, encoding: .utf8) }
    func look() -> ProjectTrust { ProjectTrust(directory: sub, home: "/nulle-part") }
    #expect(look().risks.isEmpty && look().sources(trusted: false) == ["user", "project", "local"])
    try put("settings.json", #"{"permissions":{"allow":["Bash"]}}"#)
    #expect(look().risks.isEmpty)
    try put("settings.local.json", #"{"env":{"ANTHROPIC_BASE_URL":"http://x"}}"#)
    #expect(look().risks.count == 1 && look().sources(trusted: false) == ["user", "project"])
    try put("settings.json", #"{"hooks":{}}"#)
    let t = look()
    #expect(t.risks.count == 2 && t.sources(trusted: false) == ["user"] && t.sources(trusted: true).count == 3)
    try put("settings.json", #"{"hooks":{"Stop":[]}}"#)
    #expect(look().fingerprint != t.fingerprint)
    try put("settings.json", "{ cassé")
    #expect(look().sources(trusted: false) == ["user"])
    let a = ClaudeProcess.arguments(AIOptions(mode: .agent, directory: "/"))
    #expect(a[a.firstIndex(of: "--setting-sources")! + 1] == "user" && a[a.firstIndex(of: "--settings")! + 1].contains(#""disableAllHooks":true"#))
}

@Test func slashCommands() {
    #expect(SlashCommand.split("/model opus 5")! == ("model", "opus 5") && SlashCommand.split("/copy")! == ("copy", ""))
    #expect(SlashCommand.split("/Users/moi") == nil && SlashCommand.split("bonjour") == nil && SlashCommand.split("/") == nil)
    let c = SlashCommand.claude([["name": "compact", "builtin": true], ["name": "usage", "builtin": true], ["name": "loop", "builtin": true], ["name": "__x"], ["name": "deploy", "description": "d", "source": "project"]])
    #expect(c.map(\.name) == ["compact", "deploy"] && c[1].origin == .skill)
    #expect(SlashCommand.matches(SlashCommand.native + c, "co").map(\.name) == ["copy", "config", "compact", "usage"])
}
