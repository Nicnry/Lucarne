import Foundation

/// Petit évaluateur : `12*(3+4)`, `15% de 240`, `200 + 10%`, `sqrt(2)`, `10 km en miles`.
public enum Calculator {
    public static func evaluate(_ input: String) -> Double? {
        let s = input.trimmingCharacters(in: .whitespaces).lowercased()
        guard s.count <= 200, s.contains(where: \.isNumber) || s.contains("pi") else { return nil }
        if s.range(of: #"^\d{1,4}[-/]\d{1,2}[-/]\d{1,4}$"#, options: .regularExpression) != nil { return nil }
        guard s.range(of: #"^[\d.,]+$"#, options: .regularExpression) == nil else { return nil }
        if let c = convert(s) { return c.value }
        var p = Parser(normalize(s))
        guard let v = p.expression(), p.atEnd, p.operations > 0, v.isFinite else { return nil }
        return v
    }

    public static func format(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.numberStyle = .decimal
        if v != 0, abs(v) < 1e-6 || abs(v) >= 1e15 { return String(format: "%g", v) }
        f.maximumFractionDigits = 8
        return f.string(from: v as NSNumber) ?? "\(v)"
    }

    /// Résultat affichable, unité comprise.
    public static func answer(_ input: String) -> String? {
        guard let v = evaluate(input) else { return nil }
        if let c = convert(input.trimmingCharacters(in: .whitespaces).lowercased()) { return format(v) + " " + c.unit }
        return format(v)
    }

    static func normalize(_ s: String) -> String {
        var r = s.replacingOccurrences(of: #"(?<=\d)[ \u00A0\u202F](?=\d{3}(\D|$))"#, with: "", options: .regularExpression)
        for (a, b) in [("×", "*"), ("÷", "/"), ("−", "-"), ("**", "^"), (",", "."), ("π", "pi"), ("√", "sqrt")] {
            r = r.replacingOccurrences(of: a, with: b)
        }
        return r
    }

    // MARK: Conversions

    private static let units: [String: Dimension] = {
        var d: [String: Dimension] = [:]
        func add(_ u: Dimension, _ names: String...) { names.forEach { d[$0] = u } }
        add(UnitLength.kilometers, "km", "kilometres", "kilomètres"); add(UnitLength.meters, "m", "metres", "mètres")
        add(UnitLength.centimeters, "cm"); add(UnitLength.millimeters, "mm")
        add(UnitLength.miles, "mi", "mile", "miles"); add(UnitLength.feet, "ft", "pieds", "feet"); add(UnitLength.inches, "in", "pouces", "inches")
        add(UnitMass.kilograms, "kg", "kilos"); add(UnitMass.grams, "g", "grammes"); add(UnitMass.pounds, "lb", "lbs", "livres"); add(UnitMass.ounces, "oz", "onces")
        add(UnitTemperature.celsius, "c", "°c", "celsius"); add(UnitTemperature.fahrenheit, "f", "°f", "fahrenheit"); add(UnitTemperature.kelvin, "k", "kelvin")
        add(UnitVolume.liters, "l", "litres"); add(UnitVolume.milliliters, "ml"); add(UnitVolume.gallons, "gal", "gallons")
        add(UnitSpeed.kilometersPerHour, "km/h", "kmh"); add(UnitSpeed.milesPerHour, "mph"); add(UnitSpeed.metersPerSecond, "m/s")
        add(UnitDuration.hours, "h", "heures"); add(UnitDuration.minutes, "min", "minutes"); add(UnitDuration.seconds, "s", "secondes")
        add(UnitInformationStorage.kilobytes, "ko", "kb"); add(UnitInformationStorage.megabytes, "mo", "mb")
        add(UnitInformationStorage.gigabytes, "go", "gb"); add(UnitInformationStorage.terabytes, "to", "tb")
        return d
    }()

    static func convert(_ s: String) -> (value: Double, unit: String)? {
        guard let m = s.wholeMatch(of: #/(-?[\d .,]+?)\s*([^\d\s.,]+)\s+(?:en|in|to|vers)\s+([^\d\s]+)/#),
              let v = Double(normalize(String(m.1)).replacingOccurrences(of: " ", with: "")),
              let a = units[String(m.2)], let b = units[String(m.3)], type(of: a) == type(of: b) else { return nil }
        let r = b.converter.value(fromBaseUnitValue: a.converter.baseUnitValue(fromValue: v))
        return ((r * 1e8).rounded() / 1e8, b.symbol)
    }

    // MARK: Analyse

    struct Parser {
        let c: [Character]; var i = 0; var operations = 0; var depth = 0
        init(_ s: String) { c = Array(s) }

        mutating func skip() { while i < c.count, c[i].isWhitespace { i += 1 } }
        var atEnd: Bool { c[i...].allSatisfy(\.isWhitespace) }
        mutating func eat(_ ch: Character) -> Bool {
            skip()
            guard i < c.count, c[i] == ch else { return false }
            i += 1; return true
        }
        mutating func word(_ w: String) -> Bool {
            skip()
            let a = Array(w)
            guard i + a.count <= c.count, Array(c[i..<i + a.count]) == a else { return false }
            if i + a.count < c.count, c[i + a.count].isLetter { return false }
            i += a.count; return true
        }

        mutating func expression() -> Double? {
            guard depth < 64 else { return nil }
            guard var v = term()?.value else { return nil }
            while true {
                let sign: Double
                if eat("+") { sign = 1 } else if eat("-") { sign = -1 } else { return v }
                guard let t = term() else { return nil }
                operations += 1
                v += sign * (t.percent ? v * t.value : t.value)   // 200 + 10% = 220
            }
        }

        mutating func term() -> (value: Double, percent: Bool)? {
            guard var v = power() else { return nil }
            var percent = false
            if eat("%") {
                v /= 100; percent = true; operations += 1
                if word("de") || word("of") {
                    guard let r = power() else { return nil }
                    v *= r; percent = false
                }
            }
            while true {
                if eat("*") || word("x") {
                    guard let r = power() else { return nil }
                    v *= eat("%") ? r / 100 : r
                } else if eat("/") {
                    guard let r = power() else { return nil }
                    v /= eat("%") ? r / 100 : r
                } else { return (v, percent) }
                percent = false; operations += 1
            }
        }

        mutating func power() -> Double? {
            if eat("-") { return power().map { -$0 } }
            _ = eat("+")
            guard let b = atom() else { return nil }
            if eat("^") {
                operations += 1
                guard let e = power() else { return nil }
                return pow(b, e)
            }
            return b
        }

        mutating func atom() -> Double? {
            skip()
            if eat("(") {
                depth += 1; defer { depth -= 1 }
                guard let v = expression(), eat(")") else { return nil }
                return v
            }
            for (name, f) in Self.functions where word(name) {
                operations += 1
                guard eat("(") else { return atom().map(f) }
                depth += 1; defer { depth -= 1 }
                guard let v = expression(), eat(")") else { return nil }
                return f(v)
            }
            if word("pi") { operations += 1; return .pi }
            let start = i
            while i < c.count, c[i].isASCII, c[i].isNumber || c[i] == "." { i += 1 }
            return start == i ? nil : Double(String(c[start..<i]))
        }

        static let functions: [(String, (Double) -> Double)] = [
            ("sqrt", { $0.squareRoot() }), ("sin", { sin($0) }), ("cos", { cos($0) }), ("tan", { tan($0) }),
            ("ln", { log($0) }), ("log", { log10($0) }), ("abs", { abs($0) }), ("round", { $0.rounded() }),
        ]
    }
}
