import Foundation

/// What "Convert to Math" found in the handwriting.
struct MathAnalysis {
    var display: String        // tidy version of what was written, e.g. "2x² + 3 = 11"
    var answer: String?        // "5", "x = 2", "x = −1 or x = 3"
    var answerLine: String?    // what to write next to the ink, e.g. "= 5"
    var note: String?          // explanation when there is no answer
    var replacement: String    // full typed version for "Replace handwriting"
}

/// A small calculator: + − × ÷ ^, brackets, implicit multiplication (2x, 3(4)), √, sin/cos/tan
/// (degrees), log, ln, abs, π, e. Evaluates expressions and solves equations in one unknown.
enum MathEngine {

    // MARK: Public

    static func analyze(_ raw: String) -> MathAnalysis {
        let normalized = normalize(raw)
        let display = pretty(normalized)
        guard !normalized.isEmpty else {
            return MathAnalysis(display: "", answer: nil, answerLine: nil, note: "Nothing recognised.", replacement: raw)
        }
        let parts = normalized.split(separator: "=", omittingEmptySubsequences: false).map(String.init)

        do {
            switch parts.count {
            case 1:
                let node = try MathParser.parse(parts[0])
                let unknowns = variables(in: node)
                guard unknowns.isEmpty else {
                    return MathAnalysis(display: display, answer: nil, answerLine: nil,
                                        note: "Add “= …” to solve for \(unknowns.sorted().joined(separator: ", ")).",
                                        replacement: display)
                }
                let answer = formatAnswer(try evaluate(node, [:]))
                return MathAnalysis(display: display, answer: answer, answerLine: "= \(answer)", note: nil,
                                    replacement: "\(display) = \(answer)")

            case 2 where parts[1].isEmpty:
                // "2 + 3 =" → fill in the answer.
                let node = try MathParser.parse(parts[0])
                guard variables(in: node).isEmpty else { break }
                let answer = formatAnswer(try evaluate(node, [:]))
                return MathAnalysis(display: display, answer: answer, answerLine: answer, note: nil,
                                    replacement: "\(pretty(parts[0])) = \(answer)")

            case 2:
                let lhs = try MathParser.parse(parts[0])
                let rhs = try MathParser.parse(parts[1])
                let unknowns = variables(in: lhs).union(variables(in: rhs))
                if unknowns.isEmpty {
                    let a = try evaluate(lhs, [:])
                    let b = try evaluate(rhs, [:])
                    let equal = abs(a - b) <= 1e-9 * max(1, abs(a), abs(b))
                    let verdict = equal ? "✓ True" : "✗ Not equal (left = \(format(a)), right = \(format(b)))"
                    return MathAnalysis(display: display, answer: verdict, answerLine: equal ? "✓" : "✗", note: nil,
                                        replacement: display)
                }
                guard unknowns.count == 1, let unknown = unknowns.first else {
                    return MathAnalysis(display: display, answer: nil, answerLine: nil,
                                        note: "I can solve for one unknown at a time.", replacement: display)
                }
                let roots = solve(lhs, rhs, for: unknown)
                guard !roots.isEmpty else {
                    return MathAnalysis(display: display, answer: nil, answerLine: nil,
                                        note: "No real solution found between −1000 and 1000.", replacement: display)
                }
                let answer = roots.map { "\(unknown) = \(formatAnswer($0))" }.joined(separator: "  or  ")
                return MathAnalysis(display: display, answer: answer, answerLine: answer, note: nil,
                                    replacement: "\(display)\n\(answer)")

            default:
                break
            }
        } catch {
            return MathAnalysis(display: display, answer: nil, answerLine: nil,
                                note: "Couldn't read that as maths – fix the text above.", replacement: display)
        }
        return MathAnalysis(display: display, answer: nil, answerLine: nil,
                            note: "Couldn't work that one out.", replacement: display)
    }

    // MARK: Clean-up of recognised text

    static func normalize(_ raw: String) -> String {
        var s = raw
        let replacements: [(String, String)] = [
            ("×", "*"), ("✕", "*"), ("·", "*"), ("•", "*"), ("÷", "/"),
            ("−", "-"), ("–", "-"), ("—", "-"), ("π", "pi"), ("√", "sqrt"),
            ("²", "^2"), ("³", "^3"), ("＝", "="), ("\n", " ")
        ]
        for (from, to) in replacements {
            s = s.replacingOccurrences(of: from, with: to)
        }
        s = fixDigitLookalikes(s)
        s = s.replacingOccurrences(of: " ", with: "").lowercased()
        if !s.contains("=") || s.hasSuffix("=") {
            s = multiplicationX(s)
        }
        return s
    }

    /// Handwriting recognisers often read 0 as "O" and 1 as "l"/"I" next to numbers.
    private static func fixDigitLookalikes(_ s: String) -> String {
        var chars = Array(s)
        for i in chars.indices {
            let previousIsDigit = i > 0 && chars[i - 1].isNumber
            let nextIsDigit = i + 1 < chars.count && chars[i + 1].isNumber
            guard previousIsDigit || nextIsDigit else { continue }
            switch chars[i] {
            case "O", "o": chars[i] = "0"
            case "l", "I", "|": chars[i] = "1"
            default: break
            }
        }
        return String(chars)
    }

    /// "3x4" written as times (no equation around) → 3*4.
    private static func multiplicationX(_ s: String) -> String {
        var chars = Array(s)
        for i in chars.indices where chars[i] == "x" && i > 0 && i + 1 < chars.count {
            let before = chars[i - 1]
            let after = chars[i + 1]
            if (before.isNumber || before == ")") && (after.isNumber || after == "(") {
                chars[i] = "*"
            }
        }
        return String(chars)
    }

    // MARK: Pretty printing

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹", "-": "⁻"
    ]

    static func pretty(_ s: String) -> String {
        let chars = Array(s)
        var out = ""
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "*": out += " × "
            case "/": out += " ÷ "
            case "+": out += " + "
            case "=": out += " = "
            case "-":
                if i == 0 || "(*/+-^=".contains(chars[i - 1]) {
                    out += "−"
                } else {
                    out += " − "
                }
            case "^":
                var j = i + 1
                var raised = ""
                while j < chars.count, let mapped = superscripts[chars[j]] {
                    raised.append(mapped)
                    j += 1
                }
                if raised.isEmpty {
                    out += "^"
                } else {
                    out += raised
                    i = j
                    continue
                }
            default:
                out.append(c)
            }
            i += 1
        }
        out = out.replacingOccurrences(of: "sqrt", with: "√").replacingOccurrences(of: "pi", with: "π")
        while out.contains("  ") {
            out = out.replacingOccurrences(of: "  ", with: " ")
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func format(_ value: Double) -> String {
        if value.isNaN { return "undefined" }
        if value.isInfinite { return value > 0 ? "∞" : "−∞" }
        if abs(value - value.rounded()) < 1e-9, abs(value) < 1e15 {
            return String(Int64(value.rounded()))
        }
        return String(format: "%.6g", value)
    }

    /// Like `format`, but shows simple fractions too: 0.333333 → "1/3 ≈ 0.333333".
    static func formatAnswer(_ value: Double) -> String {
        let plain = format(value)
        guard value.isFinite, abs(value - value.rounded()) >= 1e-9 else { return plain }
        for denominator in 2...64 {
            let numerator = value * Double(denominator)
            if abs(numerator - numerator.rounded()) < 1e-7 {
                return "\(Int64(numerator.rounded()))/\(denominator) ≈ \(plain)"
            }
        }
        return plain
    }

    // MARK: Evaluation

    /// Trig functions use degrees when true, radians otherwise (a written ° always means degrees).
    static var degrees = false

    private static func angle(_ value: Double) -> Double {
        degrees ? value * .pi / 180 : value
    }

    private static func fromAngle(_ value: Double) -> Double {
        degrees ? value * 180 / .pi : value
    }

    static func variables(in node: MathNode) -> Set<String> {
        switch node {
        case .number: return []
        case .variable(let name): return [name]
        case .negate(let inner): return variables(in: inner)
        case .binary(_, let a, let b): return variables(in: a).union(variables(in: b))
        case .call(_, let argument): return variables(in: argument)
        case .factorial(let inner): return variables(in: inner)
        case .integral(let lower, let upper, let body, let variable):
            return variables(in: lower).union(variables(in: upper)).union(variables(in: body).subtracting([variable]))
        case .series(_, let variable, let from, let to, let body):
            return variables(in: from).union(variables(in: to)).union(variables(in: body).subtracting([variable]))
        }
    }

    static func evaluate(_ node: MathNode, _ values: [String: Double]) throws -> Double {
        switch node {
        case .number(let value):
            return value
        case .variable(let name):
            guard let value = values[name] else { throw MathError.unbound }
            return value
        case .negate(let inner):
            return -(try evaluate(inner, values))
        case .factorial(let inner):
            let n = try evaluate(inner, values)
            guard n >= 0, n <= 170, abs(n - n.rounded()) < 1e-9 else { return tgamma(n + 1) }
            return (0..<Int(n.rounded())).reduce(1.0) { $0 * Double($1 + 1) }
        case .integral(let lowerNode, let upperNode, let body, let variable):
            // Composite Simpson's rule – plenty accurate for school & uni maths.
            let a = try evaluate(lowerNode, values)
            let b = try evaluate(upperNode, values)
            guard a.isFinite, b.isFinite else { throw MathError.syntax }
            let steps = 2000
            let h = (b - a) / Double(steps)
            var scope = values
            var total = 0.0
            for i in 0...steps {
                scope[variable] = a + Double(i) * h
                let weight: Double = (i == 0 || i == steps) ? 1 : (i % 2 == 1 ? 4 : 2)
                total += weight * (try evaluate(body, scope))
            }
            return total * h / 3
        case .series(let isProduct, let variable, let fromNode, let toNode, let body):
            let from = Int(try evaluate(fromNode, values).rounded())
            let to = Int(try evaluate(toNode, values).rounded())
            guard to >= from else { return isProduct ? 1 : 0 }
            guard to - from <= 1_000_000 else { throw MathError.syntax }
            var scope = values
            var result = isProduct ? 1.0 : 0.0
            for k in from...to {
                scope[variable] = Double(k)
                let term = try evaluate(body, scope)
                result = isProduct ? result * term : result + term
            }
            return result
        case .binary(let op, let a, let b):
            let x = try evaluate(a, values)
            let y = try evaluate(b, values)
            switch op {
            case "+": return x + y
            case "-": return x - y
            case "*": return x * y
            case "/": return x / y
            case "^": return pow(x, y)
            default: throw MathError.syntax
            }
        case .call(let name, let argument):
            let v = try evaluate(argument, values)
            switch name {
            case "sqrt": return sqrt(v)
            case "cbrt": return cbrt(v)
            case "sin": return sin(angle(v))
            case "cos": return cos(angle(v))
            case "tan": return tan(angle(v))
            case "sec": return 1 / cos(angle(v))
            case "csc": return 1 / sin(angle(v))
            case "cot": return 1 / tan(angle(v))
            case "arcsin": return fromAngle(asin(v))
            case "arccos": return fromAngle(acos(v))
            case "arctan": return fromAngle(atan(v))
            case "sinh": return sinh(v)
            case "cosh": return cosh(v)
            case "tanh": return tanh(v)
            case "log": return log10(v)
            case "lg": return log10(v)
            case "log2": return log2(v)
            case "ln": return log(v)
            case "exp": return exp(v)
            case "abs": return abs(v)
            case "floor": return floor(v)
            case "ceil": return ceil(v)
            case "deg": return degrees ? v : v * .pi / 180     // value written with °
            default: throw MathError.syntax
            }
        }
    }

    /// Finds real roots of lhs − rhs in [−1000, 1000] by scanning for sign changes and bisecting.
    static func solve(_ lhs: MathNode, _ rhs: MathNode, for unknown: String) -> [Double] {
        func f(_ x: Double) -> Double? {
            guard let a = try? evaluate(lhs, [unknown: x]), let b = try? evaluate(rhs, [unknown: x]) else { return nil }
            let value = a - b
            return value.isFinite ? value : nil
        }

        var roots: [Double] = []
        func add(_ root: Double) {
            var cleaned = (root * 1e9).rounded() / 1e9
            if abs(cleaned - cleaned.rounded()) < 1e-7 { cleaned = cleaned.rounded() }
            if cleaned == 0 { cleaned = 0 }   // no "-0"
            if !roots.contains(where: { abs($0 - cleaned) < 1e-6 * max(1, abs(cleaned)) }) {
                roots.append(cleaned)
            }
        }

        var x = -1000.0
        var previousX = x
        var previousY = f(x)
        while x < 1000 && roots.count < 6 {
            x += abs(x) >= 100 ? 1 : (abs(x) >= 10 ? 0.1 : 0.01)
            let y = f(x)
            if let y = y, y == 0 {
                add(x)
            } else if let p = previousY, let y = y, p * y < 0 {
                var low = previousX
                var high = x
                var fLow = p
                for _ in 0..<80 {
                    let mid = (low + high) / 2
                    guard let fMid = f(mid) else { break }
                    if fLow * fMid <= 0 {
                        high = mid
                    } else {
                        low = mid
                        fLow = fMid
                    }
                }
                let root = (low + high) / 2
                // A sign change across a pole (like 1/x at 0) isn't a root.
                if let value = f(root), abs(value) < 1e-6 {
                    add(root)
                }
            }
            previousX = x
            previousY = y
        }
        return roots.sorted()
    }
}

// MARK: - Parser

enum MathError: Error {
    case syntax, unbound, indefiniteIntegral
}

indirect enum MathNode {
    case number(Double)
    case variable(String)
    case negate(MathNode)
    case binary(Character, MathNode, MathNode)
    case call(String, MathNode)
    case factorial(MathNode)
    /// ∫ from lower to upper of body d(variable)
    case integral(MathNode, MathNode, MathNode, String)
    /// Σ (or Π when the flag is true) of body for variable = from … to
    case series(Bool, String, MathNode, MathNode, MathNode)
}

struct MathParser {
    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case op(Character)
        case open
        case close
    }

    private static let functions: Set<String> = ["sqrt", "sin", "cos", "tan", "log", "ln", "abs"]
    private static let words: [String] = ["sqrt", "sin", "cos", "tan", "log", "ln", "abs", "pi"]

    private var tokens: [Token]
    private var index = 0

    static func parse(_ text: String) throws -> MathNode {
        var parser = MathParser(tokens: try tokenize(text))
        let node = try parser.expression()
        guard parser.index == parser.tokens.count else { throw MathError.syntax }
        return node
    }

    private init(tokens: [Token]) {
        self.tokens = tokens
    }

    private static func tokenize(_ text: String) throws -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isNumber || c == "." {
                var j = i
                while j < chars.count, chars[j].isNumber || chars[j] == "." { j += 1 }
                guard let value = Double(String(chars[i..<j])) else { throw MathError.syntax }
                tokens.append(.number(value))
                i = j
            } else if c.isLetter {
                var j = i
                while j < chars.count, chars[j].isLetter { j += 1 }
                var word = Substring(String(chars[i..<j]))
                // Split runs like "xy" or "2pix" into known words and single-letter unknowns.
                while !word.isEmpty {
                    if let known = words.first(where: { word.hasPrefix($0) }) {
                        tokens.append(.identifier(known))
                        word = word.dropFirst(known.count)
                    } else {
                        tokens.append(.identifier(String(word.prefix(1))))
                        word = word.dropFirst()
                    }
                }
                i = j
            } else if "+-*/^".contains(c) {
                tokens.append(.op(c))
                i += 1
            } else if "([{".contains(c) {
                tokens.append(.open)
                i += 1
            } else if ")]}".contains(c) {
                tokens.append(.close)
                i += 1
            } else if c == "," {
                i += 1   // thousands separator
            } else {
                throw MathError.syntax
            }
        }
        return tokens
    }

    private var peek: Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func next() -> Token? {
        defer { index += 1 }
        return peek
    }

    private func startsOperand(_ token: Token) -> Bool {
        switch token {
        case .number, .identifier, .open: return true
        default: return false
        }
    }

    // expression := term (('+'|'-') term)*
    private mutating func expression() throws -> MathNode {
        var node = try term()
        while let token = peek, case .op(let c) = token, c == "+" || c == "-" {
            index += 1
            node = .binary(c, node, try term())
        }
        return node
    }

    // term := power (('*'|'/') power | implicit power)*
    private mutating func term() throws -> MathNode {
        var node = try power()
        while let token = peek {
            if case .op(let c) = token, c == "*" || c == "/" {
                index += 1
                node = .binary(c, node, try power())
            } else if startsOperand(token) {
                node = .binary("*", node, try power())
            } else {
                break
            }
        }
        return node
    }

    // power := ('-'|'+') power | primary ('^' power)?
    private mutating func power() throws -> MathNode {
        if let token = peek, case .op(let c) = token, c == "-" || c == "+" {
            index += 1
            let inner = try power()
            return c == "-" ? .negate(inner) : inner
        }
        let base = try primary()
        if let token = peek, case .op(let c) = token, c == "^" {
            index += 1
            return .binary("^", base, try power())
        }
        return base
    }

    private mutating func primary() throws -> MathNode {
        guard let token = next() else { throw MathError.syntax }
        switch token {
        case .number(let value):
            return .number(value)
        case .open:
            let node = try expression()
            guard next() == .close else { throw MathError.syntax }
            return node
        case .identifier(let name):
            if Self.functions.contains(name) {
                return .call(name, try power())
            }
            if name == "pi" { return .number(.pi) }
            if name == "e" { return .number(M_E) }
            return .variable(name)
        default:
            throw MathError.syntax
        }
    }
}
