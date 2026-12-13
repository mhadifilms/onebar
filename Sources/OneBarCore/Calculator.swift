import Foundation

/// The same result can be displayed and copied without reparsing the query.
struct LocalAnswer: Equatable, Sendable {
    let value: String
    let detail: String
    let symbol: String
    var copyText: String { value }
}

enum Calculator {
    static func answer(_ query: String) -> LocalAnswer? {
        guard query.utf8.count <= 320, !query.contains(where: \.isNewline) else { return nil }
        var text = query.clean
        guard let first = text.first else { return nil }
        if !first.isNumber, !".+-−(=√π$€£₹".contains(first),
           !starters.contains(text.prefix(while: \.isLetter).lowercased()) {
            return text.contains(" to ") && !text.contains(where: \.isNumber) ? CalculatorUnits.convert(text) : nil
        }

        text = text.replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "’", with: "'")
            .replacing(#"\s+"#, with: " ")
            .replacing(#"[?=]$"#)
        let command = text.replacing(#"^(?:=|(?:calculate|calc|convert|what(?:'s|s| is| are)|how much (?:is|are)) )"#)
        guard let lead = command.first else { return nil }
        // A naked date, phone number, or numeric file name still belongs to search.
        if command == text, !query.hasSuffix("="), lead.isNumber || "(+".contains(lead) {
            if command.has(#"^(?:\d{1,2}[-./]\d{1,2}[-./](?:\d{2}|\d{4})|\d{4}[-./]\d{1,2}[-./]\d{1,2}|\d{1,2}/\d{4}|(?:19|20)\d{2}[-/](?:0?[1-9]|1[012])|\d{4}-\d{4})$"#) ||
                command.has(#"^(?:\+?\d{1,3}[-. ]?)?(?:\(?\d{2,4}\)?[-. ]?)?\d{3,4}-\d{4}$"#) {
                return nil
            }
        }
        text = command
        if text.contains(",") {
            // Commas are US thousands separators only, never decimal points or argument separators.
            guard !text.has(#"(?:^|[^0-9])(?:[0-9]{4,}|[0-9]+\.[0-9]*),|(?<![0-9]),|,(?![0-9]{3}(?![0-9]))"#) else { return nil }
            text = text.replacingOccurrences(of: ",", with: "")
        }
        if let result = CalculatorUnits.convert(text) { return result }
        // An unsupported hexadecimal expression must not become zero times its digits.
        if text.has(#"(?<![\d.])0x[0-9a-f]"#) { return nil }

        let currencies = text.filter { "$€£₹".contains($0) }
        guard Set(currencies).count <= 1, currencies.isEmpty || !text.has(#"[$€£₹](?!\s*[\d.])|[\d.][$€£₹]"#) else { return nil }
        let currency = String(currencies.prefix(1))
        text = text.lowercased()
        if !currency.isEmpty { text = text.replacingOccurrences(of: currency, with: "") }
        if text.contains("percent") { text = text.replacing(#"(?<=\d) percent\b"#, with: "%") }
        if text.contains("%") || text.contains("percent") || text.hasPrefix("split ") {
            if let result = percentage(text, currency: currency) { return result }
        }
        // Arithmetic on values in one currency is local. Do not guess exchange rates or convert labels.
        if currencies.count > 1, text.has(#"[*x×/÷^]|times|divided|multiplied"#) { return nil }
        let expression = formula(text)
        var parser = Expression(expression)
        guard let value = try? parser.evaluate(),
              parser.operation || query.clean.hasPrefix("=") || query.clean.hasSuffix("=") else { return nil }
        return LocalAnswer(value: formatted(value, currency), detail: "Calculator", symbol: "equal")
    }

    private static func formula(_ text: String) -> String {
        var expression = text.replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "π", with: "pi")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
            .replacingOccurrences(of: "log10(", with: "log(")
            .replacingOccurrences(of: "**", with: "^")
        if expression.contains(" ") {
            if expression.contains(" of ") {
                expression = expression.replacing(#"(?<=[\d%)]) of (?=[\d(.-])"#, with: "*")
            }
            for (word, op) in [(" plus ", "+"), (" minus ", "-"), (" times ", "*"), (" multiplied by ", "*"),
                               (" divided by ", "/"), (" over ", "/"), (" to the power of ", "^")] {
                expression = expression.replacingOccurrences(of: word, with: op)
            }
            if let parts = expression.captures(#"^(add|subtract|multiply|divide) (-?[\d.]+) (and|from|by|to) (-?[\d.]+)$"#) {
                let a = parts[2], b = parts[4]
                switch (parts[1], parts[3]) {
                case ("add","and"), ("add","to"): return a + "+" + b
                case ("subtract","from"): return b + "-" + a
                case ("multiply","by"): return a + "*" + b
                case ("divide","by"): return a + "/" + b
                default: break
                }
            }
            for (prefix, f) in [("square root of ", "sqrt"), ("sqrt ", "sqrt"), ("half of ", "0.5*"),
                                ("double ", "2*"), ("a quarter of ", "0.25*")] where expression.hasPrefix(prefix) {
                return f + "(" + expression.dropFirst(prefix.count) + ")"
            }
            if expression.hasSuffix(" squared") { expression = String(expression.dropLast(8)) + "^2" }
            if expression.hasSuffix(" cubed") { expression = String(expression.dropLast(6)) + "^3" }
        }
        return expression
    }

    private static let starters: Set<String> = [
        "calc", "calculate", "convert", "what", "whats", "how", "pi", "e", "sqrt", "square",
        "abs", "round", "ceil", "floor", "log", "ln", "exp", "sin", "cos", "tan",
        "tip", "split", "percent", "percentage", "increase", "decrease", "half", "double",
        "add", "subtract", "multiply", "divide", "aspect", "ratio", "a"
    ]

    /// For formulas assembled from validated operands. Keep the full precision
    /// until the caller formats its answer, without applying search heuristics.
    static func compute(_ expression: String) -> Double? {
        guard expression.utf8.count <= 320, expression.contains(where: \.isNumber),
              expression.allSatisfy({ "0123456789.e+-*/() ".contains($0) }) else { return nil }
        var parser = Expression(expression)
        return try? parser.evaluate()
    }

    /// No grouping separators in clipboard text. Keep exact integer byte counts
    /// and hide insignificant floating-point noise such as 0.1 + 0.2.
    static func formatted(_ number: Double, _ currency: String = "") -> String {
        if !currency.isEmpty {
            let sign = number < 0 ? "-" : ""
            // Round at the displayed cent, including half cents from a percentage.
            guard abs(number) < 1e15, var n = Decimal(string: String(format: "%.15g", abs(number))) else {
                return sign + currency + formatted(abs(number))
            }
            var rounded = Decimal()
            NSDecimalRound(&rounded, &n, 2, .plain)
            return (rounded == 0 ? "" : sign) + currency + String(format: "%.2f", NSDecimalNumber(decimal: rounded).doubleValue)
        }
        if number.rounded() == number, abs(number) < 1e16 { return String(Int64(number)) }
        return String(format: "%.12g", number)
    }

    private static func percentage(_ text: String, currency: String) -> LocalAnswer? {
        func amount(_ n: Double) -> String { formatted(n, currency) }
        func result(_ n: Double, detail: String, asPercent: Bool = false) -> LocalAnswer? {
            guard n.isFinite else { return nil }
            return LocalAnswer(value: asPercent ? formatted(n) + "%" : amount(n), detail: detail, symbol: "percent")
        }
        if let parts = text.captures(#"^([\d.]+)\s*% *(of|off) *([\d.]+)$"#),
           let rate = Double(parts[1]), let base = Double(parts[3]) {
            let discount = base * rate / 100
            return parts[2] == "off" ? result(base - discount, detail: "Save \(amount(discount))") :
                result(discount, detail: "\(parts[1])% of \(amount(base))")
        }
        if let parts = text.captures(#"^(increase|decrease) ([\d.]+) by ([\d.]+)\s*%$"#),
           let base = Double(parts[2]), let rate = Double(parts[3]) {
            let change = base * rate / 100
            return result(parts[1] == "increase" ? base + change : base - change, detail: "\(parts[1].pretty) by \(amount(change))")
        }
        if let parts = text.captures(#"^([\d.]+) is ([\d.]+)\s*% of what$"#),
           let part = Double(parts[1]), let percent = Double(parts[2]), percent > 0 {
            return result(part * 100 / percent, detail: "\(amount(part)) is \(parts[2])% of the total")
        }
        if let parts = text.captures(#"^(?:the )?percent(?:age)? change (?:from )?([\d.]+) to ([\d.]+)$"#),
           let before = Double(parts[1]), let after = Double(parts[2]), before > 0 {
            return result((after - before) / before * 100, detail: "Change from \(amount(before)) to \(amount(after))", asPercent: true)
        }
        let a = text.captures(#"^(?:what )?(?:percent(?:age)?|%) (?:is )?([\d.]+) (?:of|out of) ([\d.]+)$"#)
            ?? text.captures(#"^([\d.]+) is what (?:percent(?:age)?|%) of ([\d.]+)$"#)
        let b = text.captures(#"^what (?:percent(?:age)?|%) of ([\d.]+) is ([\d.]+)$"#)
        if let parts = a ?? b, let part = Double(parts[a != nil ? 1 : 2]), let total = Double(parts[a != nil ? 2 : 1]), total > 0 {
            return result(part / total * 100, detail: "\(amount(part)) of \(amount(total))", asPercent: true)
        }
        let tip = text.captures(#"^(?:tip )?([\d.]+)\s*%(?: tip)? (?:on|for) ([\d.]+)(?: split (?:between |among )?(\d{1,3})(?: ways?| people)?)?$"#)
        let bill = text.captures(#"^(?:split )?([\d.]+) (?:with|plus|\+) (?:a )?([\d.]+)\s*% tip(?: split (?:between |among )?(\d{1,3})(?: ways?| people)?)?$"#)
        if let parts = tip ?? bill, let rate = Double(parts[tip != nil ? 1 : 2]), let base = Double(parts[tip != nil ? 2 : 1]) {
            let extra = base * rate / 100, total = base + extra
            let count = Int(parts[3]) ?? 1
            guard count > 0, total.isFinite else { return nil }
            if count > 1 {
                return result(total / Double(count), detail: "Each · Tip \(amount(extra)) · Total \(amount(total))")
            }
            return tip != nil ? result(extra, detail: "Tip · Total \(amount(total))") :
                result(total, detail: "Total · Tip \(amount(extra))")
        }
        if let parts = text.captures(#"^split ([\d.]+) (?:between |among )?(\d{1,3})(?: ways?| people)?$"#),
           let total = Double(parts[1]), let count = Int(parts[2]), count > 0 {
            return result(total / Double(count), detail: "Each · \(count) people")
        }
        return nil
    }
}

/// A complete expression or no match. No runtime code evaluation, lookups or side effects.
private struct Expression {
    struct Invalid: Error {}
    let input: [Character]
    var i = 0
    var operation = false

    init(_ string: String) { input = Array(string) }

    mutating func evaluate() throws -> Double {
        let n = try sum(0)
        skip()
        guard i == input.count, n.isFinite else { throw Invalid() }
        return n
    }

    private var next: Character? { i < input.count ? input[i] : nil }
    private mutating func skip() { while next == " " { i += 1 } }
    private mutating func take(_ token: Character) -> Bool {
        skip()
        guard next == token else { return false }
        i += 1
        return true
    }

    private mutating func sum(_ depth: Int) throws -> Double {
        var n = try product(depth).value
        while take("+") || take("-") {
            let add = input[i-1] == "+"
            let term = try product(depth)
            // Desktop calculator convention: 80 + 25% means 80 + 20.
            let amount = term.percent ? n * term.value : term.value
            n += add ? amount : -amount
            guard n.isFinite else { throw Invalid() }
            operation = true
        }
        return n
    }

    private struct Term {
        let value: Double
        var percent = false
    }

    private mutating func product(_ depth: Int) throws -> Term {
        var n = try factor(depth)
        while true {
            skip()
            let op: Character
            if take("*") || take("x") || take("/") || take("%") { op = input[i-1] }
            else if next == "m", input[i...].starts(with: "mod") { i += 3; op = "%" }
            else if next == "(" || next == "p" { op = "*" }
            else { return n }
            let rhs = try factor(depth)
            let value: Double
            switch op {
            case "/": value = n.value / rhs.value
            case "%": value = n.value.truncatingRemainder(dividingBy: rhs.value)
            default: value = n.value * rhs.value
            }
            guard value.isFinite else { throw Invalid() }
            n = Term(value: value)
            operation = true
        }
    }

    private mutating func factor(_ depth: Int) throws -> Term {
        guard depth < 24 else { throw Invalid() }
        if take("+") { return try factor(depth + 1) }
        if take("-") {
            let n = try factor(depth + 1)
            return Term(value: -n.value, percent: n.percent)
        }
        var value = try atom(depth)
        guard value.isFinite else { throw Invalid() }
        if take("!") {
            guard value >= 0, value <= 170, value.rounded() == value else { throw Invalid() }
            value = (1..<(Int(value) + 1)).reduce(1.0) { $0 * Double($1) }
            operation = true
        }
        if take("^") {
            value = pow(value, try factor(depth + 1).value)
            operation = true
        }
        guard value.isFinite else { throw Invalid() }
        if take("%") {
            // Between two operands "%" is remainder. At the end of an
            // operand it is a percentage, including "200 * 15%".
            let token = i - 1
            skip()
            if next?.isNumber == true || next == "." || next == "(" { i = token }
            else { operation = true; return Term(value: value / 100, percent: true) }
        }
        return Term(value: value)
    }

    private mutating func atom(_ depth: Int) throws -> Double {
        if take("(") {
            let value = try sum(depth + 1)
            guard take(")") else { throw Invalid() }
            return value
        }
        if take("√") {
            operation = true
            return sqrt(try factor(depth + 1).value)
        }
        let start = i
        if next?.isLetter == true {
            while next?.isLetter == true { i += 1 }
            let name = String(input[start..<i])
            if name == "pi" { operation = true; return .pi }
            if name == "e" { return M_E }
            guard take("(") else { throw Invalid() }
            let n = try sum(depth + 1)
            let degrees = take("°")
            guard take(")"), !degrees || ["sin","cos","tan"].contains(name) else { throw Invalid() }
            operation = true
            let radians = degrees ? n * .pi / 180 : n
            switch name {
            case "sqrt": return sqrt(n)
            case "abs": return abs(n)
            case "round": return n.rounded()
            case "ceil": return ceil(n)
            case "floor": return floor(n)
            case "log": return log10(n)
            case "ln": return log(n)
            case "exp": return exp(n)
            case "sin", "cos", "tan":
                if name == "tan", abs(cos(radians)) < 1e-15 { throw Invalid() }
                let result = name == "sin" ? sin(radians) : name == "cos" ? cos(radians) : tan(radians)
                return abs(radians) > 1 && abs(result) < 1e-15 ? 0 : result
            default: throw Invalid()
            }
        }
        while next?.isNumber == true { i += 1 }
        if next == "." {
            i += 1
            while next?.isNumber == true { i += 1 }
        }
        guard start < i else { throw Invalid() }
        if next == "e" {
            i += 1
            if next == "+" || next == "-" { i += 1 }
            while next?.isNumber == true { i += 1 }
        }
        guard let result = Double(String(input[start..<i])), result.isFinite else { throw Invalid() }
        return result
    }
}
