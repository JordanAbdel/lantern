import Foundation

/// Sums and unit conversions typed straight into the launcher. Metric is the default target, and $ means AUD.
public enum Calculator {
    public struct Answer: Sendable, Equatable {
        public let text: String, copy: String
        public init(text: String, copy: String) { (self.text, self.copy) = (text, copy) }
    }

    public static func answer(_ input: String) -> Answer? {
        let text = input.lowercased().trimmingCharacters(in: .whitespaces)
        guard text.count <= 200, text.contains(where: \.isNumber) else { return nil }
        if let c = convert(text) { return c }
        // A bare number, a date or a file version isn't a sum.
        guard text.wholeMatch(of: /[0-9\s.,$+\-−–*×x\/÷^%()a-zπ]+/) != nil, text.wholeMatch(of: /\$?[0-9.,\s]+/) == nil,
              text.wholeMatch(of: /[0-9]{4}-[0-9]{2}(-[0-9]{2})?|[0-9]{1,2}\/[0-9]{1,2}\/[0-9]{2,4}/) == nil else { return nil }
        var parser = Parser(text)
        guard let value = parser.parse(), parser.didWork, value.isFinite else { return nil }
        if text.contains("$") {
            let s = (value < 0 ? "−$" : "$") + format(abs(value), places: 2, fixed: true)
            return Answer(text: s + " AUD", copy: plain(value, places: 2, fixed: true))
        }
        return Answer(text: format(value), copy: plain(value))
    }

    /// A number, or a sum such as 3*19.95.
    static func value(_ text: String) -> Double? {
        var p = Parser(text)
        return p.parse()
    }

    static func format(_ v: Double, places: Int = 10, fixed: Bool = false) -> String {
        if v != 0, abs(v) >= 1e15 || abs(v) < 1e-6 { return String(format: "%.8g", v) }
        return v.formatted(.number.grouping(.automatic).precision(fixed ? .fractionLength(places) : .fractionLength(0...max(0, min(places, 14 - Int(log10(max(1, abs(v)))))))).locale(Locale(identifier: "en_AU")))
    }
    static func plain(_ v: Double, places: Int = 10, fixed: Bool = false) -> String { format(v, places: places, fixed: fixed).replacingOccurrences(of: ",", with: "") }

    // MARK: Units

    private struct Unit { let kind: Int, factor: Double, offset: Double, symbol: String, natural: String }
    private static let units: [String: Unit] = {
        var out: [String: Unit] = [:]
        func add(_ kind: Int, _ factor: Double, _ symbol: String, _ natural: String, _ names: String, offset: Double = 0) {
            for n in names.split(separator: " ") { out[String(n)] = Unit(kind: kind, factor: factor, offset: offset, symbol: symbol, natural: natural) }
        }
        // Length in metres
        add(0, 0.001, "mm", "in", "mm millimetre millimetres millimeter millimeters")
        add(0, 0.01, "cm", "in", "cm centimetre centimetres centimeter centimeters")
        add(0, 1, "m", "ft", "m metre metres meter meters")
        add(0, 1000, "km", "mi", "km kms kilometre kilometres kilometer kilometers")
        add(0, 0.0254, "in", "cm", "in inch inches \"")
        add(0, 0.3048, "ft", "m", "ft foot feet '")
        add(0, 0.9144, "yd", "m", "yd yard yards")
        add(0, 1609.344, "mi", "km", "mi mile miles")
        add(0, 1852, "nmi", "km", "nmi")
        // Mass in kilograms
        add(1, 1e-6, "mg", "g", "mg milligram milligrams")
        add(1, 0.001, "g", "oz", "g gram grams")
        add(1, 1, "kg", "lb", "kg kgs kilo kilos kilogram kilograms")
        add(1, 1000, "t", "lb", "t tonne tonnes")
        add(1, 0.028349523125, "oz", "g", "oz ounce ounces")
        add(1, 0.45359237, "lb", "kg", "lb lbs pound pounds")
        add(1, 6.35029318, "st", "kg", "st stone")
        // Temperature in kelvin
        add(2, 1, "°C", "f", "c °c celsius", offset: 273.15)
        add(2, 5.0 / 9, "°F", "c", "f °f fahrenheit", offset: 459.67 * 5 / 9)
        add(2, 1, "K", "c", "k kelvin")
        // Volume in litres. Cups and tablespoons are Australian.
        add(3, 0.001, "mL", "floz", "ml millilitre millilitres milliliter milliliters")
        add(3, 1, "L", "gal", "l litre litres liter liters")
        add(3, 1000, "m³", "l", "m3 m³")
        add(3, 0.25, "cups", "ml", "cup cups")
        add(3, 0.02, "tbsp", "ml", "tbsp tablespoon tablespoons")
        add(3, 0.005, "tsp", "ml", "tsp teaspoon teaspoons")
        add(3, 0.0295735295625, "US fl oz", "ml", "floz")
        add(3, 3.785411784, "US gal", "l", "gal gallon gallons")
        add(3, 0.473176473, "US pt", "ml", "pint pints")
        // Speed in metres a second
        add(4, 1 / 3.6, "km/h", "mph", "km/h kmh kph")
        add(4, 0.44704, "mph", "km/h", "mph")
        add(4, 1, "m/s", "km/h", "m/s")
        add(4, 1852 / 3600.0, "kn", "km/h", "knot knots kn")
        // Area in square metres
        add(5, 1, "m²", "sqft", "m2 m² sqm")
        add(5, 0.09290304, "sq ft", "m2", "ft2 sqft")
        add(5, 10000, "ha", "acres", "ha hectare hectares")
        add(5, 4046.8564224, "acres", "ha", "acre acres")
        add(5, 1e6, "km²", "sqmi", "km2 km²")
        add(5, 2589988.110336, "sq mi", "km2", "sqmi")
        // Time in seconds
        add(6, 0.001, "ms", "s", "ms")
        add(6, 1, "s", "min", "s sec secs second seconds")
        add(6, 60, "min", "h", "min mins minute minutes")
        add(6, 3600, "h", "min", "h hr hrs hour hours")
        add(6, 86400, "days", "h", "day days")
        add(6, 604800, "weeks", "days", "week weeks")
        // Data in bytes
        add(7, 1, "B", "kb", "byte bytes")
        add(7, 1e3, "KB", "mb", "kb")
        add(7, 1e6, "MB", "gb", "mb")
        add(7, 1e9, "GB", "mb", "gb")
        add(7, 1e12, "TB", "gb", "tb")
        add(7, 1024, "KiB", "kb", "kib")
        add(7, 1048576, "MiB", "mb", "mib")
        add(7, 1073741824, "GiB", "gb", "gib")
        // Energy and pressure
        add(8, 1000, "kJ", "kcal", "kj")
        add(8, 4184, "kcal", "kj", "kcal cal calories")
        add(9, 1000, "kPa", "psi", "kpa")
        add(9, 6894.757293168, "psi", "kpa", "psi")
        add(9, 100000, "bar", "psi", "bar")
        return out
    }()

    private static func convert(_ text: String) -> Answer? {
        guard let m = text.wholeMatch(of: /(.*?[0-9)])\s*([a-z°'"\/²³]+[23]?)(?:\s+(?:in|to|as|into)\s+([a-z°'"\/²³]+[23]?))?/),
              let from = units[String(m.2)] else { return nil }
        let target = m.3.map(String.init)
        // Without a target, one-letter units are too easily something else: "12 m" or "3 s".
        if target == nil, m.2.count == 1, !"cf".contains(m.2) { return nil }
        guard let to = units[target ?? from.natural], to.kind == from.kind else { return nil }
        let amount: Double
        if let n = Double(m.1.replacingOccurrences(of: ",", with: "")) { amount = n } else {
            var p = Parser(String(m.1))
            guard let n = p.parse() else { return nil }
            amount = n
        }
        let result = (amount * from.factor + from.offset - to.offset) / to.factor
        guard result.isFinite, abs(result) < 1e15 else { return nil }
        // Six significant figures is plenty for a conversion, and hides rounding noise.
        let places = max(0, min(10, 5 - Int(floor(log10(max(abs(result), 1e-9))))))
        return Answer(text: "\(format(result, places: places)) \(to.symbol)", copy: plain(result, places: places))
    }

    // MARK: Arithmetic

    private struct Parser {
        private var c: [Character], i = 0, depth = 0
        var didWork = false
        init(_ s: String) {
            c = Array(s.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "").replacingOccurrences(of: " of ", with: "*").filter { !$0.isWhitespace })
        }
        private var next: Character? { i < c.count ? c[i] : nil }
        private mutating func take(_ options: String) -> Character? {
            guard let n = next, options.contains(n) else { return nil }
            i += 1
            return n
        }
        mutating func parse() -> Double? {
            guard let v = sum(), i == c.count else { return nil }
            return v
        }
        private mutating func sum() -> Double? {
            guard var v = product()?.value else { return nil }
            while let op = take("+-−–") {
                guard let r = product() else { return nil }
                didWork = true
                // 80 + 10% means ten per cent of 80.
                let amount = r.percent ? v * r.value : r.value
                v = op == "+" ? v + amount : v - amount
            }
            return v
        }
        private mutating func product() -> (value: Double, percent: Bool)? {
            guard var v = power() else { return nil }
            while true {
                if let op = take("*×x/÷") {
                    guard let r = power() else { return nil }
                    didWork = true
                    v = (op == "/" || op == "÷" ? v.value / r.value : v.value * r.value, false)
                } else if next == "(" {
                    guard let r = power() else { return nil }
                    didWork = true
                    v = (v.value * r.value, false)
                } else { return v }
            }
        }
        private mutating func power() -> (value: Double, percent: Bool)? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 100 else { return nil }
            if take("-−–") != nil { return power().map { (-$0.value, $0.percent) } }
            guard var v = atom() else { return nil }
            if take("^") != nil {
                guard let r = power() else { return nil }
                didWork = true
                v = pow(v, r.value)
            }
            if take("%") != nil { didWork = true; return (v / 100, true) }
            return (v, false)
        }
        private mutating func atom() -> Double? {
            if take("(") != nil {
                guard let v = sum(), take(")") != nil else { return nil }
                return v
            }
            if take("π") != nil { return .pi }
            var word = ""
            while let n = next, n.isLetter, n != "x" || !word.isEmpty { word.append(n); i += 1 }
            if !word.isEmpty {
                if word == "pi" { return .pi }
                let functions: [String: (Double) -> Double] = ["sqrt": { $0.squareRoot() }, "abs": abs, "round": { $0.rounded() }, "floor": floor, "ceil": ceil, "ln": log, "log": log10,
                                                               "sin": { sin($0 * .pi / 180) }, "cos": { cos($0 * .pi / 180) }, "tan": { tan($0 * .pi / 180) }]
                guard let f = functions[word], take("(") != nil, let v = sum(), take(")") != nil else { return nil }
                didWork = true
                return f(v)
            }
            var number = ""
            while let n = next, n.isASCII, n.isNumber || n == "." { number.append(n); i += 1 }
            return Double(number)
        }
    }
}
