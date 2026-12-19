import LucarneCore
import Observation
import SwiftUI

@Observable final class UsageCenter {
    static let shared = UsageCenter()
    private let url = supportDirectory.appendingPathComponent("ai-usage.json")
    private(set) var log = AIUsageLog()
    private(set) var plans: [AIProvider: AIPlan] = [:]
    private(set) var failed: Set<AIProvider> = []
    private(set) var loading: Set<AIProvider> = []
    @ObservationIgnored private var asked: [AIProvider: Date] = [:]

    private init() {
        if let d = try? Data(contentsOf: url), let l = try? JSONDecoder().decode(AIUsageLog.self, from: d) { log = l }
    }

    func record(_ list: [TurnUsage], _ p: AIProvider, _ m: AIOptions.Mode) {
        guard !list.isEmpty else { return }
        log.add(list, provider: p, mode: m)
        asked[p] = nil   // les limites affichées ne sont plus à jour
        save()
    }
    /// Résumé en texte pour la commande /usage.
    func report(_ p: AIProvider) -> String {
        var out = ["### Limites de ton compte \(p.name)"]
        if p == .ollama { out.append("Modèles locaux : aucune limite.") }
        else if failed.contains(p) { out.append("\(p.name) n'a pas donné ses limites. Vérifie que tu es connecté.") }
        else if let q = plans[p]?.quotas, !q.isEmpty { out += q.map { "- **\($0.label)** : \(Int($0.percent.rounded())) %" + ($0.resets.map { ", remise à zéro " + resetText($0) } ?? "") } }
        else { out.append("Aucune limite indiquée pour ce compte.") }
        out.append("### Dans Lucarne")
        for (n, days) in [("Aujourd'hui", 1), ("7 jours", 7)] {
            let t = log.summary(p, days: days).total
            out.append("- **\(n)** : \(t.answers) réponse\(t.answers > 1 ? "s" : ""), \(compact(t.tokens)) tokens" + (t.cost > 0 ? ", équivalent API \(dollars(t.cost))" : ""))
        }
        return out.joined(separator: "\n")
    }

    func clear() { log = AIUsageLog(); save() }
    private func save() {
        guard let d = try? JSONEncoder().encode(log) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func refresh(_ p: AIProvider, force: Bool = false, _ done: @escaping () -> Void = {}) {
        guard p != .ollama, !loading.contains(p), force || -(asked[p] ?? .distantPast).timeIntervalSinceNow > 60 else { return done() }
        asked[p] = Date(); loading.insert(p)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = p.plan()
            DispatchQueue.main.async {
                self.loading.remove(p)
                if let r { self.plans[p] = r; self.failed.remove(p) } else { self.failed.insert(p) }
                done()
            }
        }
    }
}

private let french = Locale(identifier: "fr_FR")
private func compact(_ n: Int) -> String { n < 10_000 ? n.formatted(.number.locale(french)) : n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(french)) }
private func dollars(_ d: Double) -> String { d > 0 && d < 0.01 ? "< 0,01 $" : d.formatted(.number.precision(.fractionLength(2)).locale(french)) + " $" }

private func resetText(_ d: Date) -> String {
    let hour = d.formatted(.dateTime.hour().minute().locale(french))
    if Calendar.current.isDateInToday(d) { return "à " + hour }
    if Calendar.current.isDateInTomorrow(d) { return "demain à " + hour }
    return d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(french)) + " à " + hour
}

struct UsageView: View {
    let provider: AIProvider
    let names: [AIModel]
    private let center = UsageCenter.shared
    @State private var days = 7
    @State private var hovered: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                heading("Limites de ton compte \(provider.name)" + (center.plans[provider]?.name.map { " · \($0)" } ?? ""))
                Spacer()
                if provider != .ollama {
                    Button { center.refresh(provider, force: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).disabled(center.loading.contains(provider)).help("Actualiser").accessibilityLabel("Actualiser")
                }
            }
            limits.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                heading("Utilisation de \(provider.name) dans Lucarne")
                Spacer()
                ForEach([7, 30], id: \.self) { n in
                    Button("\(n) jours") { days = n; hovered = nil }.buttonStyle(.plain).font(.app(size: 12, weight: .medium))
                        .foregroundStyle(days == n ? Theme.accent : Theme.muted).accessibilityAddTraits(days == n ? .isSelected : [])
                }
            }
            .padding(.top, 10)
            inLucarne.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
        .onAppear { center.refresh(provider) }
        .onChange(of: provider) { center.refresh(provider) }
    }

    private func heading(_ s: String) -> some View { Text(s).font(Theme.heading).foregroundStyle(Theme.muted) }
    private func note(_ s: String) -> some View { Text(s).font(.app(size: 12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }

    @ViewBuilder private var limits: some View {
        if provider == .ollama { note("Modèles locaux : aucune limite.") }
        else if let plan = center.plans[provider] {
            if plan.quotas.isEmpty { note("\(provider.name) n'indique pas de limite pour ce compte, par exemple avec une clé API.") } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(plan.quotas) { quota($0) }
                    note("Toutes tes apps confondues, pas seulement Lucarne.")
                }
            }
        } else if center.failed.contains(provider) { note("\(provider.name) n'a pas donné ses limites. Vérifie que tu es connecté.") }
        else { note("Lecture des limites…") }
    }

    private func quota(_ q: AIPlan.Quota) -> some View {
        let high = q.percent >= 80, color = high ? Theme.warning : Theme.accent
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(q.label).font(.app(size: 13, weight: .medium))
                if high { Label("Presque atteinte", systemImage: "exclamationmark.triangle.fill").font(.app(size: 12)).foregroundStyle(Theme.warning) }
                Spacer()
                if let r = q.resets { Text("Remise à zéro " + resetText(r)).font(.app(size: 12)).foregroundStyle(Theme.muted) }
                Text("\(Int(q.percent.rounded())) %").font(.app(size: 13, weight: .semibold)).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.2))
                    Capsule().fill(color).frame(width: q.percent <= 0 ? 0 : max(6, g.size.width * min(1, q.percent / 100)))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var inLucarne: some View {
        let s = center.log.summary(provider, days: days)
        if s.total.answers == 0 { note("Aucune réponse sur cette période. Le compte a commencé avec Lucarne 0.3.") } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 0) {
                    tile("Réponses", compact(s.total.answers))
                    tile("Tokens", compact(s.total.tokens))
                    if s.total.cost > 0 { tile("Équivalent API", dollars(s.total.cost)) }
                }
                chart(s)
                VStack(spacing: 7) {
                    ForEach(s.models, id: \.name) { m in
                        HStack {
                            Text(name(m.name)).font(.app(size: 13))
                            Spacer()
                            Text("\(compact(m.entry.tokens)) tokens").foregroundStyle(Theme.muted)
                            if s.total.cost > 0 { Text(dollars(m.entry.cost)).foregroundStyle(Theme.muted).frame(minWidth: 70, alignment: .trailing) }
                        }
                        .font(.app(size: 12)).monospacedDigit()
                    }
                }
                note("Tokens envoyés et reçus, sans ceux relus du cache." + (s.total.cost > 0 ? " L'équivalent API est un ordre de grandeur : avec un abonnement, il ne t'est pas facturé." : ""))
            }
        }
    }

    private func name(_ id: String) -> String {
        if let n = names.first(where: { $0.id == id })?.name { return n }
        // claude-sonnet-5-5 → Sonnet 5.5
        let p: [String] = id.components(separatedBy: "-").filter { $0.count < 8 }
        return id.hasPrefix("claude-") && p.count >= 3 ? p[1].capitalized + " " + p.dropFirst(2).joined(separator: ".") : id
    }

    private func tile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.app(size: 12)).foregroundStyle(Theme.muted)
            Text(value).font(.app(size: 22, weight: .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func chart(_ s: AIUsageLog.Summary) -> some View {
        let top = max(1, s.days.map(\.entry.tokens).max() ?? 1)
        func day(_ i: Int) -> String { s.days[i].date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(french)) }
        return VStack(alignment: .leading, spacing: 5) {
            Group {
                if let h = hovered, s.days.indices.contains(h) {
                    Text("\(day(h)) : \(compact(s.days[h].entry.tokens)) tokens, \(s.days[h].entry.answers) réponse\(s.days[h].entry.answers > 1 ? "s" : "")").foregroundStyle(Theme.text)
                } else { Text("Tokens par jour, maximum \(compact(top))").foregroundStyle(Theme.muted) }
            }
            .font(.app(size: 12)).monospacedDigit()
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(s.days.indices, id: \.self) { i in
                    let n = s.days[i].entry.tokens
                    ZStack(alignment: .bottom) {
                        Color.clear
                        if n > 0 {
                            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4).fill(Theme.accent.opacity(hovered == nil || hovered == i ? 1 : 0.45))
                                .frame(maxWidth: 24).frame(height: max(3, 56 * CGFloat(n) / CGFloat(top)))
                        }
                    }
                    .frame(maxWidth: .infinity).contentShape(Rectangle())
                    .onHover { on in if on { hovered = i } else if hovered == i { hovered = nil } }
                    .accessibilityElement().accessibilityLabel("\(day(i)) : \(n) tokens")
                }
            }
            .frame(height: 56).padding(.bottom, 1).overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
            HStack { Text(day(0)); Spacer(); Text("Aujourd'hui") }.font(.app(size: 11)).foregroundStyle(Theme.muted)
        }
    }
}
