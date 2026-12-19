import Foundation

/// Consommation d'une réponse, pour un modèle.
public struct TurnUsage: Equatable, Sendable {
    public var model: String
    public var input = 0        // nouveaux tokens envoyés, hors relecture du cache
    public var output = 0
    public var cached = 0
    /// Équivalent au tarif de l'API, quand l'outil le calcule. Ce n'est pas une facture.
    public var cost = 0.0
    public init(model: String, input: Int = 0, output: Int = 0, cached: Int = 0, cost: Double = 0) { self.model = model; self.input = input; self.output = output; self.cached = cached; self.cost = cost }

    /// Événement `result` de Claude Code.
    static func claude(_ o: [String: Any]) -> [TurnUsage] {
        // `modelUsage` cumule toute la session ; l'autre champ ne compte que cette réponse.
        guard let m = o["model_usage_since_last_result"] as? [String: [String: Any]] else {
            guard let u = o["usage"] as? [String: Any] else { return [] }
            func n(_ k: String) -> Int { u[k] as? Int ?? 0 }
            let t = TurnUsage(model: "claude", input: n("input_tokens") + n("cache_creation_input_tokens"), output: n("output_tokens"), cached: n("cache_read_input_tokens"))
            return t.input + t.output > 0 ? [t] : []
        }
        return m.map { name, u in
            func n(_ k: String) -> Int { u[k] as? Int ?? 0 }
            return TurnUsage(model: name, input: n("inputTokens") + n("cacheCreationInputTokens"), output: n("outputTokens"), cached: n("cacheReadInputTokens"), cost: u["costUSD"] as? Double ?? 0)
        }.sorted { $0.model < $1.model }
    }
}

/// Utilisation faite dans Lucarne, par jour et par modèle. Aucun contenu n'y figure.
public struct AIUsageLog: Codable, Equatable {
    public struct Entry: Codable, Equatable {
        public var answers = 0, input = 0, output = 0, cached = 0, cost = 0.0
        public var tokens: Int { input + output }
        static func + (a: Entry, b: Entry) -> Entry { Entry(answers: a.answers + b.answers, input: a.input + b.input, output: a.output + b.output, cached: a.cached + b.cached, cost: a.cost + b.cost) }
    }
    /// jour « 2026-12-19 » → « claude|agent|modèle » → consommation
    private var days: [String: [String: Entry]] = [:]
    public init() {}

    static func key(_ d: Date, _ c: Calendar) -> String {
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    public mutating func add(_ list: [TurnUsage], provider: AIProvider, mode: AIOptions.Mode, now: Date = Date(), calendar: Calendar = .current) {
        let day = Self.key(now, calendar)
        // Une réponse peut utiliser plusieurs modèles : elle n'est comptée que sur le plus sollicité.
        let main = list.max { $0.output < $1.output }?.model
        for u in list {
            let k = "\(provider.rawValue)|\(mode.rawValue)|\(u.model)"
            days[day, default: [:]][k] = (days[day]?[k] ?? Entry()) + Entry(answers: u.model == main ? 1 : 0, input: u.input, output: u.output, cached: u.cached, cost: u.cost)
        }
        if let limit = calendar.date(byAdding: .day, value: -400, to: now) { let l = Self.key(limit, calendar); days = days.filter { $0.key >= l } }
    }

    public struct Summary: Equatable {
        public var total = Entry()
        public var days: [(date: Date, entry: Entry)] = []
        public var models: [(name: String, entry: Entry)] = []
        public static func == (a: Summary, b: Summary) -> Bool { a.total == b.total && a.days.map(\.entry) == b.days.map(\.entry) }
    }

    /// Les `count` derniers jours, aujourd'hui compris.
    public func summary(_ provider: AIProvider, days count: Int, now: Date = Date(), calendar: Calendar = .current) -> Summary {
        var s = Summary(), models: [String: Entry] = [:]
        for back in stride(from: count - 1, through: 0, by: -1) {
            guard let d = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) else { continue }
            var e = Entry()
            for (k, v) in days[Self.key(d, calendar)] ?? [:] where k.hasPrefix(provider.rawValue + "|") {
                e = e + v
                let model = k.split(separator: "|", maxSplits: 2).last.map(String.init) ?? "?"
                models[model] = (models[model] ?? Entry()) + v
            }
            s.days.append((d, e)); s.total = s.total + e
        }
        s.models = models.map { ($0.key, $0.value) }.sorted { $0.1.tokens > $1.1.tokens }
        return s
    }
}

/// Limites de l'abonnement, toutes apps confondues.
public struct AIPlan: Equatable, Sendable {
    public struct Quota: Equatable, Sendable, Identifiable {
        public let label: String, percent: Double, resets: Date?
        public var id: String { label }
    }
    public let name: String?
    public let quotas: [Quota]

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    static func claude(_ r: [String: Any]) -> AIPlan {
        let limits = r["rate_limits"] as? [String: Any] ?? [:]
        func label(_ k: String) -> String? {
            if k == "five_hour" { return "Session de 5 h" }
            if k == "seven_day" { return "Semaine" }
            return k.hasPrefix("seven_day_") ? "Semaine · " + k.dropFirst(10).replacingOccurrences(of: "_", with: " ").capitalized : nil
        }
        let quotas = limits.keys.sorted().compactMap { k -> Quota? in
            guard let l = label(k), let w = limits[k] as? [String: Any], let p = w["utilization"] as? Double else { return nil }
            return Quota(label: l, percent: p, resets: (w["resets_at"] as? String).flatMap(date))
        }
        return AIPlan(name: (r["subscription_type"] as? String)?.capitalized, quotas: quotas)
    }

    static func codex(_ r: [String: Any]) -> AIPlan {
        let s = r["rateLimits"] as? [String: Any] ?? [:]
        let quotas = ["primary", "secondary"].compactMap { k -> Quota? in
            guard let w = s[k] as? [String: Any], let p = w["usedPercent"] as? Double else { return nil }
            let min = w["windowDurationMins"] as? Int
            let label = min == 300 ? "Session de 5 h" : min == 10080 ? "Semaine" : min.map { $0 >= 1440 ? "\($0 / 1440) jours" : "\(max(1, $0 / 60)) h" } ?? (k == "primary" ? "Limite courte" : "Limite longue")
            return Quota(label: label, percent: p, resets: (w["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:)))
        }
        return AIPlan(name: (s["planType"] as? String)?.capitalized, quotas: quotas)
    }
}

extension AIProvider {
    /// Limites de l'abonnement, demandées à l'outil sans envoyer de message. À appeler hors de la file principale.
    public func plan() -> AIPlan? {
        guard let exe = executable else { return nil }
        switch self {
        case .ollama: return nil
        case .claude:
            let o = ask(exe, Self.claudeQuery, [["type": "control_request", "request_id": "usage", "request": ["subtype": "get_usage"]]]) { $0["type"] as? String == "control_response" }
            return ((o?["response"] as? [String: Any])?["response"] as? [String: Any]).map(AIPlan.claude)
        case .codex:
            let start = CodexProtocol(options: AIOptions(mode: .question, directory: "/")).start().prefix(2)
            let o = ask(exe, CodexProtocol.arguments(.question), start + [["id": "limits", "method": "account/rateLimits/read"]]) { $0["id"] as? String == "limits" }
            return (o?["result"] as? [String: Any]).map(AIPlan.codex)
        }
    }
}
