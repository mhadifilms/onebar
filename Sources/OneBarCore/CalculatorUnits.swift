import Foundation

enum CalculatorUnits {
    private enum Kind: String {
        case length, area, volume, mass, duration, speed, temperature, storage, rate, angle, energy, power, pressure

        var icon: String {
            switch self {
            case .length, .area, .angle: return "ruler"
            case .volume: return "drop"
            case .mass: return "scalemass"
            case .duration: return "clock"
            case .speed, .pressure: return "speedometer"
            case .temperature: return "thermometer.medium"
            case .storage: return "internaldrive"
            case .rate: return "arrow.up.arrow.down"
            case .energy, .power: return "bolt"
            }
        }
    }

    /// Every scale maps through one common base for its dimension.
    private struct Scale {
        let kind: Kind
        let label: String
        let factor: Double
        let offset: Double
        let us: Bool

        func base(_ n: Double) -> Double { (n - offset) * factor }
        func fromBase(_ n: Double) -> Double { n / factor + offset }
    }

    private static let table: [String: Scale] = {
        var result: [String: Scale] = [:]
        func add(_ kind: Kind, _ label: String, _ factor: Double, _ names: String = "", offset: Double = 0, us: Bool = false) {
            let scale = Scale(kind: kind, label: label, factor: factor, offset: offset, us: us)
            result[label.lowercased()] = scale
            for alias in names.split(separator: "|") { result[String(alias)] = scale }
        }
        add(.length,"m",1,"meter|meters|metre|metres")
        add(.length,"cm",0.01,"centimeter|centimeters|centimetre|centimetres")
        add(.length,"mm",0.001,"millimeter|millimeters|millimetre|millimetres")
        add(.length,"µm",1e-6,"um|μm|micrometer|micrometers|micron|microns")
        add(.length,"nm",1e-9,"nanometer|nanometers")
        add(.length,"km",1e3,"kilometer|kilometers|kilometre|kilometres|kms")
        add(.length,"in",0.0254,"inch|inches|\"")
        add(.length,"ft",0.3048,"foot|feet|'")
        add(.length,"yd",0.9144,"yard|yards|yds")
        add(.length,"mi",1609.344,"mile|miles")
        add(.length,"nmi",1852,"nautical mile|nautical miles")
        add(.area,"m²",1,"m2|sqm|sq m|square meters|square metres|square meter|square metre")
        add(.area,"cm²",0.0001,"cm2|sq cm|square centimeters")
        add(.area,"km²",1e6,"km2|sq km|square kilometers|square kilometres")
        add(.area,"ft²",0.09290304,"ft2|sqft|sq ft|sq feet|square feet|square foot")
        add(.area,"in²",0.00064516,"in2|sq in|square inches")
        add(.area,"mi²",1609.344 * 1609.344,"mi2|sq mi|square miles")
        add(.area,"acre",4046.8564224,"acres")
        add(.area,"ha",1e4,"hectare|hectares")

        add(.mass,"kg",1,"kilogram|kilograms|kilo|kilos|kgs")
        add(.mass,"g",0.001,"gram|grams|gm|gms")
        add(.mass,"mg",1e-6,"milligram|milligrams")
        add(.mass,"lb",0.45359237,"lbs|pound|pounds")
        add(.mass,"oz",0.45359237/16,"ounce|ounces")
        add(.mass,"st",0.45359237*14,"stone|stones")
        add(.mass,"t",1000,"tonne|tonnes|metric ton|metric tons")
        add(.volume,"L",1,"liter|liters|litre|litres|ltr")
        add(.volume,"mL",0.001,"milliliter|milliliters|millilitre|millilitres|cc|cm³|cm3")
        add(.volume,"m³",1000,"m3|cubic meter|cubic meters")
        let gallon = 3.785411784
        add(.volume,"gal",gallon,"gallon|gallons|us gal|us gallon|us gallons",us:true)
        add(.volume,"imp gal",4.54609,"imperial gallon|imperial gallons|uk gallon|uk gallons")
        add(.volume,"qt",gallon/4,"quart|quarts|qts",us:true)
        add(.volume,"pt",gallon/8,"pint|pints|pts",us:true)
        add(.volume,"cup",gallon/16,"cups|us cup|us cups",us:true)
        add(.volume,"fl oz",gallon/128,"floz|fl ounce|fl ounces|fluid ounce|fluid ounces",us:true)
        add(.volume,"tbsp",gallon/256,"tbs|tablespoon|tablespoons|tbsps",us:true)
        add(.volume,"tsp",gallon/768,"teaspoon|teaspoons|tsps",us:true)

        add(.duration,"ms",0.001,"millisecond|milliseconds|msec")
        add(.duration,"µs",1e-6,"microsecond|microseconds|us|μs")
        add(.duration,"ns",1e-9,"nanosecond|nanoseconds")
        add(.duration,"s",1,"second|seconds|sec|secs")
        add(.duration,"min",60,"minute|minutes|mins")
        add(.duration,"h",3600,"hour|hours|hr|hrs")
        add(.duration,"d",86400,"day|days")
        add(.duration,"wk",604800,"week|weeks|wks")
        add(.speed,"m/s",1,"mps|meter per second|meters per second|metres per second")
        add(.speed,"km/h",1/3.6,"kmh|kph|kmph|km per hour|kilometer per hour|kilometers per hour|kilometres per hour")
        add(.speed,"mph",0.44704,"mi/h|mile per hour|miles per hour")
        add(.speed,"ft/s",0.3048,"feet per second")
        add(.speed,"kn",1852/3600,"knot|knots|kt|kts")
        add(.temperature,"°C",1,"c|celsius|centigrade")
        add(.temperature,"°F",5/9,"f|fahrenheit",offset:32)
        add(.temperature,"K",1,"°k|kelvin",offset:273.15)
        add(.angle,"°",1,"deg|degree|degrees")
        add(.angle,"rad",180 / .pi,"radian|radians")
        add(.energy,"J",1,"joule|joules")
        add(.energy,"kJ",1000,"kilojoule|kilojoules")
        add(.energy,"kcal",4184,"kilocalorie|kilocalories")
        add(.energy,"Wh",3600,"watt hour|watt hours")
        add(.energy,"kWh",3.6e6,"kilowatt hour|kilowatt hours")
        add(.power,"W",1,"watt|watts")
        add(.power,"kW",1000,"kilowatt|kilowatts")
        add(.pressure,"Pa",1,"pascal|pascals")
        add(.pressure,"kPa",1000,"kilopascal|kilopascals")
        add(.pressure,"bar",1e5,"bars")
        add(.pressure,"atm",101325,"atmosphere|atmospheres")
        add(.pressure,"psi",6894.757293168,"pounds per square inch")

        // Uppercase prefixes followed by lowercase b are bits ("Mb").
        // Lowercase storage shorthand ("mb") and "MB" both mean bytes.
        for (symbol, name, scale) in [("", "", 1.0), ("k","kilo",1e3), ("M","mega",1e6), ("G","giga",1e9),
                                      ("T","tera",1e12), ("P","peta",1e15), ("Ki","kibi",0x1p10),
                                      ("Mi","mebi",0x1p20), ("Gi","gibi",0x1p30), ("Ti","tebi",0x1p40)] {
            for bits in [true,false] {
                let word = name + (bits ? "bit" : "byte")
                let unit = symbol + (bits ? "b" : "B")
                let shorthand = symbol.lowercased() + (bits ? "bit" : "b")
                let factor = bits ? scale/8 : scale
                add(.storage,unit,factor,"\(word)|\(word)s|\(shorthand)|\(shorthand)s")
                add(.rate,unit + "/s",factor,"\(word) per second|\(word)s per second|\(shorthand)/s")
                if bits { result[symbol.lowercased()+"bps"] = result[shorthand+"/s"] }
            }
        }
        return result
    }()

    private static func unit(_ raw: String, hint: Kind? = nil) -> Scale? {
        var key = raw.lowercased()
        if key == "m", hint == .duration { key = "min" }
        if ["oz","ounces","ounce"].contains(key), hint == .volume { key = "fl oz" }
        if key.hasPrefix("degrees ") || key.hasPrefix("degree ") || key.hasPrefix("° ") {
            key = String(key.drop(while: { $0 != " " }).dropFirst())
        }
        if raw.contains("b") || raw.contains("B"),
           let parts = raw.captures(#"^([kmgtp]i?)?([bB])(/s|ps)?$"#) {
            let bits = parts[2] == "b" && (parts[3] == "ps" || parts[1].isEmpty || parts[1].first?.isUppercase == true)
            key = parts[1].lowercased() + (bits ? "bit" : "b") + (parts[3].isEmpty ? "" : "/s")
        }
        if let exact = table[key] { return exact }
        // Allow one typo in a long unit, only if it cannot change the unit.
        guard (6...18).contains(key.count), key.allSatisfy(\.isLetter) else { return nil }
        var match: Scale?
        for (alias, scale) in table where alias.count >= 6 && abs(alias.count - key.count) <= 1 {
            guard hint == nil || scale.kind == hint, key.edits(to: alias, limit: 1) == 1 else { continue }
            if let other = match, other.label != scale.label { return nil }
            match = scale
        }
        return match
    }

    /// Parses "2h 30m", "5 ft 11 in", and ordinary single quantities.
    /// Mixed units must be in descending order and share a dimension.
    private static func quantity(_ raw: String, hint: Kind?, depth: Int = 0) -> (base: Double, scale: Scale)? {
        guard depth < 4, let p = raw.captures(#"^([+-]?(?:\d+(?:\.\d+)?|\.\d+))\s*(\D.*)$"#),
              let n = Double(p[1]), n.isFinite, depth == 0 || n >= 0 else { return nil }
        if let scale = unit(p[2], hint:hint) { return (scale.base(n), scale) }
        guard let i = p[2].firstIndex(where: \.isNumber) else { return nil }
        let head = String(p[2][..<i]).clean.replacing(#"(?: and| \+)$"#)
        guard let first = unit(head, hint:hint),
              [.length,.mass,.duration,.volume].contains(first.kind),
              let rest = quantity(String(p[2][i...]), hint:first.kind, depth:depth+1),
              rest.scale.kind == first.kind, rest.scale.factor < first.factor else { return nil }
        return (first.base(n) + (n.sign == .minus ? -rest.base : rest.base), first)
    }

    static func convert(_ input: String) -> LocalAnswer? {
        guard input.contains(" ") || input.contains("→") || input.contains("->") else { return nil }
        if input.contains(":") || input.localizedCaseInsensitiveContains("ratio") {
            return aspectRatio(input)
        }
        if input.localizedCaseInsensitiveContains(" at ") || input.contains(" @ "),
           let estimate = transfer(input) { return estimate }
        var source: String, target: String
        if let parts = input.captures(#"^how many (.+?)(?: are(?: there)?)? in (.+)$"#) {
            source = parts[2].replacing(#"^(?:an?|one) "#, with: "1 ")
            target = parts[1]
        } else if let parts = input.captures(#"^(.+)(?: (?:to|in|into|as) |→|->)(.+)$"#) {
            source = parts[1]
            target = parts[2]
            if let radix = bases[target.lowercased()] {
                return convertInteger(source.lowercased(), to: radix)
            }
            // A bare pair such as "kg to lbs" means one unit. Only accept exact
            // aliases here, as this path competes with ordinary words and app names.
            if !source.contains(where: \.isNumber) {
                guard source.count >= 2, let a = table[source.lowercased()], a.kind != .temperature,
                      let b = table[target.lowercased()], a.kind == b.kind else { return nil }
                source = "1 " + source
            }
        } else { return nil }

        source = source.replacingOccurrences(of: "′", with: "'").replacingOccurrences(of: "″", with: "\"")
        if let height = source.captures(#"^(\d{1,2})'\s*(\d{1,2}(?:\.\d+)?)"?$"#) {
            source = height[1] + " ft " + height[2] + " in"
        } else if let fraction = source.captures(#"^(?:(\d+) )?(\d+)/(\d+)\s*([a-z].*)$"#),
                  let n = Double(fraction[2]), let d = Double(fraction[3]), d > 0 {
            source = String((Double(fraction[1]) ?? 0) + n / d) + " " + fraction[4]
        }
        let height = ["feet and inches","feet inches","ft in","ft and in"].contains(target.lowercased())
        guard var destination = unit(height ? "in" : target) else { return nil }
        guard let (base, origin) = quantity(source, hint:destination.kind), base.isFinite else { return nil }
        if destination.kind != origin.kind, let contextual = unit(target, hint:origin.kind) { destination = contextual }
        guard origin.kind == destination.kind,
              origin.kind != .temperature || base >= -273.150000001 else { return nil }

        var value = destination.fromBase(base)
        guard value.isFinite else { return nil }
        if origin.kind == .temperature, abs(value) < 1e-10 { value = 0 }
        let detail = (origin.us || destination.us ? "US volume" : origin.kind.rawValue.pretty) + " · " + source
        let display: String
        if height {
            guard value >= 0, value < 1e6 else { return nil }
            let inches = Int((value * 100).rounded())
            display = "\(inches / 1200)′ \(Calculator.formatted(Double(inches % 1200) / 100))″"
        } else {
            let label = ((destination.label == "cup" || destination.label == "acre") && abs(value) != 1) ?
                destination.label + "s" : destination.label
            display = Calculator.formatted(value) + " " + label
        }
        return LocalAnswer(value: display, detail: detail, symbol: origin.kind.icon)
    }

    private static let bases = ["decimal":10, "hex":16, "hexadecimal":16, "binary":2, "octal":8]

    private static func convertInteger(_ source: String, to radix: Int) -> LocalAnswer? {
        guard let p = source.captures(#"^(0x|0b|0o)?([0-9a-f]+)(?: (decimal|hex|hexadecimal|binary|octal))?$"#),
              p[1].isEmpty || p[3].isEmpty else { return nil }
        let from = ["0x":16, "0o":8, "0b":2][p[1]] ?? bases[p[3]] ?? 10
        guard let n = UInt64(p[2], radix: from) else { return nil }
        let prefix = [16:"0x", 8:"0o", 2:"0b"][radix] ?? ""
        return LocalAnswer(value: prefix + String(n, radix:radix, uppercase:true),
                           detail: "Base \(from) to base \(radix)", symbol: "number")
    }

    /// Keep seconds consistent for render and transfer estimates. A tiny
    /// rounding error at a minute boundary should never display as 60 sec.
    static func elapsed(_ seconds: Double) -> String {
        let rounded = seconds.rounded()
        let time = rounded > 0 && abs(seconds - rounded) <= 4 * seconds.ulp ? rounded : seconds
        let hours = floor(time / 3600)
        let minutes = floor(time.truncatingRemainder(dividingBy: 3600) / 60)
        let rest = time.truncatingRemainder(dividingBy: 60)
        var parts = [String]()
        if hours > 0 { parts.append(Calculator.formatted(hours) + " hr") }
        if minutes > 0 { parts.append(Calculator.formatted(minutes) + " min") }
        if rest > 0 || parts.isEmpty { parts.append(Calculator.formatted(rest) + " sec") }
        return parts.joined(separator: " ")
    }

    /// Convert either size or duration at a fixed rate. Accept only literal
    /// units so a request to upload a file never becomes a calculation.
    private static func transfer(_ input: String) -> LocalAnswer? {
        let amount = #"([0-9]{1,9}(?:\.[0-9]{1,6})?) ?"#
        let storage = #"(?:[kmgtp]i?)?b|(?:kilo|mega|giga|tera)?(?:bits?|bytes?)"#
        let time = #"s|secs?|seconds?|min|mins|minutes?|h|hrs?|hours?"#
        let units = "(" + storage + "|" + time + ")"
        let rate = #"((?:[kmgtp]i?)?b(?:ps|/s)|(?:kilo|mega|giga|tera)?(?:bits?|bytes?) per second)"#
        let question = #"^(?:(how long (?:(?:will|would|does) it take )?(?:to (?:upload|download|transfer|copy) |for )?|how big is |how much (?:storage|space) for ))?"#
        guard let m = input.captures(question + amount + units + #" (?:at|@) "# + amount + rate + #"(?: (?:in|to) "# + units + ")?$"),
              let n = Double(m[2]), n > 0, let a = unit(m[3]),
              let speed = Double(m[4]), speed > 0, let b = unit(m[5]), b.kind == .rate else { return nil }
        let duration = a.kind == .storage
        guard duration || a.kind == .duration,
              m[1].isEmpty || m[1].lowercased().hasPrefix("how long") == duration else { return nil }
        let base = duration ? a.base(n) / b.base(speed) : a.base(n) * b.base(speed)
        guard base.isFinite, base > 0 else { return nil }
        let value: String
        if duration && m[6].isEmpty {
            value = elapsed(base)
        } else {
            let output = m[6].isEmpty ? (base >= 1e12 ? "TB" : base >= 1e9 ? "GB" : "MB") : m[6]
            guard let scale = unit(output), scale.kind == (duration ? .duration : .storage) else { return nil }
            value = Calculator.formatted(scale.fromBase(base)) + " " + scale.label
        }
        return LocalAnswer(value: value, detail: "At \(m[4]) \(b.label) · Constant rate, no overhead",
                           symbol: duration ? "timer" : "internaldrive")
    }

    /// A resolution without an explicit aspect-ratio question stays ordinary
    /// multiplication. A time like "12:30" by itself stays a search.
    private static func aspectRatio(_ input: String) -> LocalAnswer? {
        let dimensions = #"(\d{1,7})\s*[x×:]\s*(\d{1,7})"#
        let match = input.captures(#"^(?:the )?(?:aspect )?ratio (?:of |for )?"# + dimensions + "$")
            ?? input.captures("^" + dimensions + #" (?:aspect )?ratio$"#)
        if let p = match, let width = Int(p[1]), let height = Int(p[2]), width > 0, height > 0 {
            var a = width, b = height
            while b != 0 { (a,b) = (b,a % b) }
            return LocalAnswer(value: "\(width/a):\(height/a)", detail: "Aspect ratio · \(width) × \(height)", symbol: "aspectratio")
        }
        guard let p = input.captures(#"^(\d{1,5}(?:\.\d+)?)\s*:\s*(\d{1,5}(?:\.\d+)?) (?:at|@) (\d{1,7})(?:\s*px)? (wide|high|tall|width|height)$"#),
              let w = Double(p[1]), let h = Double(p[2]), let side = Int(p[3]),
              w > 0, h > 0, side > 0 else { return nil }
        let horizontal = p[4].lowercased().hasPrefix("w")
        let other = (Double(side) * (horizontal ? h/w : w/h)).rounded()
        guard other >= 1, other < 1e8 else { return nil }
        let width = horizontal ? side : Int(other), height = horizontal ? Int(other) : side
        return LocalAnswer(value: "\(width) × \(height) px", detail: "\(p[1]):\(p[2]) · Nearest pixel", symbol: "aspectratio")
    }
}
