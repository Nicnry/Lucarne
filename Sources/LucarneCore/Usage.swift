import Foundation

/// Apprend ce que tu ouvres, et pour quelle saisie. Fichier local, droits 0600.
public final class UsageStore: @unchecked Sendable {
    struct Record: Codable { var weight: Double; var last: Double }
    struct Data_: Codable { var items: [String: Record] = [:]; var queries: [String: [String: Record]] = [:] }

    private let url: URL?
    private let lock = NSLock()
    private var data = Data_()
    private let halfLife = 14.0 * 86400

    public init(url: URL?) {
        self.url = url
        if let url, let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(Data_.self, from: d) { data = v }
    }

    private func decayed(_ r: Record, _ now: Double) -> Double { r.weight * pow(0.5, (now - r.last) / halfLife) }

    public func record(_ id: String, query: String, now: Double = Date().timeIntervalSince1970) {
        lock.lock(); defer { lock.unlock() }
        func bump(_ r: Record?) -> Record { Record(weight: (r.map { decayed($0, now) } ?? 0) + 1, last: now) }
        data.items[id] = bump(data.items[id])
        let q = Self.key(query)
        if !q.isEmpty { data.queries[q, default: [:]][id] = bump(data.queries[q]?[id]) }
        data.items = data.items.filter { decayed($0.value, now) > 0.02 }
        data.queries = data.queries.compactMapValues { m in
            let kept = m.filter { decayed($0.value, now) > 0.05 }
            return kept.isEmpty ? nil : kept
        }
        save()
    }

    public func bonus(_ id: String, query: String, now: Double = Date().timeIntervalSince1970) -> Int {
        lock.lock(); defer { lock.unlock() }
        var b = 0.0
        if let r = data.items[id] { b += min(200, log2(1 + decayed(r, now)) * 60) }
        if let r = data.queries[Self.key(query)]?[id] { b += min(350, 150 + log2(1 + decayed(r, now)) * 80) }
        return Int(b)
    }

    public func top(_ n: Int, now: Double = Date().timeIntervalSince1970) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return data.items.sorted { decayed($0.value, now) > decayed($1.value, now) }.prefix(n).map(\.key)
    }

    public func clear() { lock.lock(); data = Data_(); save(); lock.unlock() }

    static func key(_ q: String) -> String { q.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    private func save() {
        guard let url, let d = try? JSONEncoder().encode(data) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
