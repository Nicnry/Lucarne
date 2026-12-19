import CLucarne

/// Façade du moteur Rust (core/src/fuzzy.rs).
public enum Fuzzy {
    /// Meilleur score de la requête parmi plusieurs noms. 0 = aucun, 1000 = identique.
    public static func score(query: String, names: [String]) -> Int {
        var query = query, best: Int32 = 0
        query.withUTF8 { q in
            for var name in names {
                name.withUTF8 { n in best = max(best, lucarne_score(q.baseAddress, q.count, n.baseAddress, n.count)) }
            }
        }
        return Int(best)
    }
}
