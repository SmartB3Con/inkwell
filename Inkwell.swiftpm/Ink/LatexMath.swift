import Foundation

/// Result of "Convert to Maths": the LaTeX that was read, plus a calculated answer when there is one.
struct LatexAnalysis {
    var latex: String
    var answerLatex: String?
    var answerText: String?
    var note: String?
}

/// Understands the LaTeX the handwriting model produces (fractions, roots, powers, trig, logs,
/// definite integrals, sums/products, factorials, |abs|, degrees) and works it out with `MathEngine`.
enum LatexMath {

    static func analyze(_ latex: String) -> LatexAnalysis {
        let display = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = LatexAnalysis(latex: display, answerLatex: nil, answerText: nil, note: nil)
        let tokens = clean(tokenize(display))
        guard !tokens.isEmpty else {
            result.note = "Nothing recognised."
            return result
        }
        let parts = splitTopLevel(tokens, on: "=")

        do {
            switch parts.count {
            case 1:
                let node = try LatexParser.parse(parts[0])
                let unknowns = MathEngine.variables(in: node)
                guard unknowns.isEmpty else {
                    result.note = "Add “= …” to solve for \(unknowns.sorted().joined(separator: ", "))."
                    return result
                }
                let value = try MathEngine.evaluate(node, [:])
                result.answerLatex = "= " + number(value)
                result.answerText = "= " + MathEngine.formatAnswer(value)

            case 2 where parts[1].isEmpty:
                let node = try LatexParser.parse(parts[0])
                guard MathEngine.variables(in: node).isEmpty else { throw MathError.syntax }
                let value = try MathEngine.evaluate(node, [:])
                result.answerLatex = number(value)
                result.answerText = MathEngine.formatAnswer(value)

            case 2:
                let lhs = try LatexParser.parse(parts[0])
                let rhs = try LatexParser.parse(parts[1])
                let unknowns = MathEngine.variables(in: lhs).union(MathEngine.variables(in: rhs))
                if unknowns.isEmpty {
                    let a = try MathEngine.evaluate(lhs, [:])
                    let b = try MathEngine.evaluate(rhs, [:])
                    let equal = abs(a - b) <= 1e-9 * max(1, abs(a), abs(b))
                    result.answerLatex = equal ? "\\checkmark" : "\\neq\\ (" + number(a) + "\\text{ vs }" + number(b) + ")"
                    result.answerText = equal ? "✓ Correct" : "✗ Left side is \(MathEngine.format(a)), right side is \(MathEngine.format(b))"
                } else if unknowns.count == 1, let unknown = unknowns.first {
                    let roots = MathEngine.solve(lhs, rhs, for: unknown)
                    if roots.isEmpty {
                        result.note = "No real solution found between −1000 and 1000."
                    } else {
                        result.answerLatex = roots.map { "\(unknown) = " + number($0) }.joined(separator: ",\\quad ")
                        result.answerText = roots.map { "\(unknown) = " + MathEngine.formatAnswer($0) }.joined(separator: "   or   ")
                    }
                } else {
                    result.note = "I can solve for one unknown at a time."
                }

            default:
                result.note = "Too many “=” signs to work out."
            }
        } catch MathError.indefiniteIntegral {
            result.note = "Add limits (like ∫₀¹ … dx) and I'll calculate the integral."
        } catch {
            result.note = "Couldn't calculate that – you can still insert it as typed maths."
        }
        return result
    }

    // MARK: Numbers as LaTeX

    static func number(_ value: Double) -> String {
        if value.isNaN { return "\\text{undefined}" }
        if value.isInfinite { return value > 0 ? "\\infty" : "-\\infty" }
        if abs(value - value.rounded()) < 1e-9, abs(value) < 1e15 {
            return String(Int64(value.rounded()))
        }
        // Multiples of π (common in trig answers).
        for denominator in 1...12 {
            let ratio = value / .pi * Double(denominator)
            if abs(ratio - ratio.rounded()) < 1e-9, abs(ratio) >= 1, abs(ratio) < 100 {
                let n = Int(ratio.rounded())
                let sign = n < 0 ? "-" : ""
                let top = abs(n) == 1 ? "\\pi" : "\(abs(n))\\pi"
                return denominator == 1 ? sign + top : sign + "\\frac{\(top)}{\(denominator)}"
            }
        }
        let decimal = MathEngine.format(value)
        for denominator in 2...64 {
            let numerator = value * Double(denominator)
            if abs(numerator - numerator.rounded()) < 1e-7 {
                let n = Int64(numerator.rounded())
                let sign = n < 0 ? "-" : ""
                return sign + "\\frac{\(abs(n))}{\(denominator)} \\approx " + decimal
            }
        }
        return "\\approx " + decimal
    }

    // MARK: Tokens

    static func tokenize(_ latex: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(latex)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
            } else if c == "\\" {
                var j = i + 1
                if j < chars.count, chars[j].isLetter {
                    while j < chars.count, chars[j].isLetter { j += 1 }
                    if j < chars.count, chars[j] == "*" { j += 1 }
                } else if j < chars.count {
                    j += 1
                }
                tokens.append(String(chars[i..<j]))
                i = j
            } else {
                tokens.append(String(c))
                i += 1
            }
        }
        return tokens
    }

    private static let ignored: Set<String> = [
        "\\left", "\\right", "\\middle", "\\big", "\\Big", "\\bigg", "\\Bigg", "\\bigl", "\\bigr", "\\Bigl", "\\Bigr",
        "\\biggl", "\\biggr", "\\Biggl", "\\Biggr", "\\bigm", "\\Bigm", "\\biggm", "\\Biggm",
        "\\displaystyle", "\\textstyle", "\\scriptstyle", "\\limits", "\\nolimits",
        "\\,", "\\;", "\\:", "\\!", "\\ ", "\\quad", "\\qquad", "~"
    ]

    static func clean(_ tokens: [String]) -> [String] {
        tokens.compactMap { token in
            if ignored.contains(token) { return nil }
            switch token {
            case "\\cdot", "\\times", "\\ast", "\\cdotp": return "*"
            case "\\div": return "/"
            case "\\lbrace", "\\{": return "\\{"
            case "\\rbrace", "\\}": return "\\}"
            case "\\lvert", "\\rvert", "\\vert", "\\mid": return "|"
            case "\\degree", "\\textdegree", "°": return "\\circ"
            default: return token
            }
        }
    }

    private static func splitTopLevel(_ tokens: [String], on separator: String) -> [[String]] {
        var parts: [[String]] = [[]]
        var depth = 0
        for token in tokens {
            if ["{", "(", "[", "\\{"].contains(token) { depth += 1 }
            if ["}", ")", "]", "\\}"].contains(token) { depth = max(0, depth - 1) }
            if token == separator && depth == 0 {
                parts.append([])
            } else {
                parts[parts.count - 1].append(token)
            }
        }
        return parts
    }
}

// MARK: - Parser

struct LatexParser {
    private var tokens: [String]
    private var index = 0

    private static let functions: [String: String] = [
        "\\sin": "sin", "\\cos": "cos", "\\tan": "tan", "\\sec": "sec", "\\csc": "csc", "\\cot": "cot",
        "\\arcsin": "arcsin", "\\arccos": "arccos", "\\arctan": "arctan",
        "\\sinh": "sinh", "\\cosh": "cosh", "\\tanh": "tanh",
        "\\ln": "ln", "\\log": "log", "\\lg": "lg", "\\exp": "exp"
    ]
    private static let greek: Set<String> = [
        "\\alpha", "\\beta", "\\gamma", "\\delta", "\\epsilon", "\\varepsilon", "\\zeta", "\\eta", "\\theta",
        "\\vartheta", "\\iota", "\\kappa", "\\lambda", "\\mu", "\\nu", "\\xi", "\\rho", "\\sigma", "\\tau",
        "\\upsilon", "\\phi", "\\varphi", "\\chi", "\\psi", "\\omega"
    ]
    private static let wordCommands: Set<String> = [
        "\\operatorname", "\\operatorname*", "\\mathrm", "\\text", "\\textrm", "\\mathit", "\\mathbf",
        "\\boldsymbol", "\\mathsf", "\\textit", "\\textbf", "\\mathnormal"
    ]

    static func parse(_ tokens: [String]) throws -> MathNode {
        var parser = LatexParser(tokens: tokens)
        let node = try parser.expression()
        guard parser.index == parser.tokens.count else { throw MathError.syntax }
        return node
    }

    private init(tokens: [String]) {
        self.tokens = tokens
    }

    // MARK: Helpers

    private var peek: String? { index < tokens.count ? tokens[index] : nil }

    private func token(at position: Int) -> String? {
        position < tokens.count ? tokens[position] : nil
    }

    private mutating func next() -> String? {
        defer { index += 1 }
        return peek
    }

    private mutating func expect(_ expected: String...) throws {
        guard let token = next(), expected.contains(token) else { throw MathError.syntax }
    }

    private static func isLetter(_ token: String) -> Bool {
        token.count == 1 && (token.first?.isLetter ?? false)
    }

    private static func isDigit(_ token: String) -> Bool {
        token.count == 1 && (token.first?.isNumber ?? false || token == ".")
    }

    private func startsOperand(_ token: String) -> Bool {
        if Self.isDigit(token) || Self.isLetter(token) { return true }
        if ["{", "(", "[", "\\{", "|"].contains(token) { return true }
        if Self.functions[token] != nil || Self.greek.contains(token) || Self.wordCommands.contains(token) { return true }
        return ["\\frac", "\\dfrac", "\\tfrac", "\\cfrac", "\\sqrt", "\\pi", "\\infty", "\\infin",
                "\\int", "\\intop", "\\sum", "\\prod"].contains(token)
    }

    // MARK: Grammar

    private mutating func expression() throws -> MathNode {
        var node = try term()
        while let token = peek, token == "+" || token == "-" {
            index += 1
            node = .binary(token == "+" ? "+" : "-", node, try term())
        }
        return node
    }

    private mutating func term() throws -> MathNode {
        var node = try unary()
        while let token = peek {
            if token == "*" {
                index += 1
                node = .binary("*", node, try unary())
            } else if token == "/" {
                index += 1
                node = .binary("/", node, try unary())
            } else if startsOperand(token) {
                node = .binary("*", node, try power())
            } else {
                break
            }
        }
        return node
    }

    private mutating func unary() throws -> MathNode {
        if peek == "-" {
            index += 1
            return .negate(try unary())
        }
        if peek == "+" {
            index += 1
            return try unary()
        }
        return try power()
    }

    private mutating func power() throws -> MathNode {
        var base = try primary()
        while true {
            if peek == "^" {
                index += 1
                if peek == "\\circ" {
                    index += 1
                    base = .call("deg", base)
                } else if peek == "{", token(at: index + 1) == "\\circ", token(at: index + 2) == "}" {
                    index += 3
                    base = .call("deg", base)
                } else {
                    base = .binary("^", base, try argument())
                }
            } else if peek == "!" {
                index += 1
                base = .factorial(base)
            } else if peek == "\\circ" {
                index += 1
                base = .call("deg", base)
            } else {
                return base
            }
        }
    }

    /// `{…}` or a single token, as used after ^ _ \frac \sqrt.
    private mutating func argument() throws -> MathNode {
        if peek == "{" {
            index += 1
            let node = try expression()
            try expect("}")
            return node
        }
        return try primary(singleToken: true)
    }

    private mutating func primary(singleToken: Bool = false) throws -> MathNode {
        guard let token = next() else { throw MathError.syntax }
        switch token {
        case "{":
            let node = try expression()
            try expect("}")
            return node
        case "(", "[":
            let node = try expression()
            try expect(")", "]")
            return node
        case "\\{":
            let node = try expression()
            try expect("\\}")
            return node
        case "|":
            let node = try expression()
            try expect("|")
            return .call("abs", node)
        case "\\frac", "\\dfrac", "\\tfrac", "\\cfrac":
            let top = try argument()
            let bottom = try argument()
            return .binary("/", top, bottom)
        case "\\sqrt":
            if peek == "[" {
                index += 1
                let degree = try expression()
                try expect("]")
                let radicand = try argument()
                return .binary("^", radicand, .binary("/", .number(1), degree))
            }
            return .call("sqrt", try argument())
        case "\\pi":
            return .number(.pi)
        case "\\infty", "\\infin":
            return .number(.infinity)
        case "\\int", "\\intop", "\\smallint":
            return try integral()
        case "\\sum", "\\prod":
            return try series(product: token == "\\prod")
        default:
            break
        }

        if Self.wordCommands.contains(token) {
            let word = try readWord()
            if let function = Self.functions["\\" + word] { return try functionCall(function) }
            if word.count == 1 { return word == "e" ? .number(M_E) : .variable(word) }
            return .variable(word)
        }
        if let function = Self.functions[token] {
            return try functionCall(function)
        }
        if Self.greek.contains(token) {
            return .variable(String(token.dropFirst()))
        }
        if Self.isDigit(token) {
            var text = token
            // Multi-digit numbers come out of the model one digit at a time.
            while !singleToken, let next = peek, Self.isDigit(next) {
                text += next
                index += 1
            }
            guard let value = Double(text) else { throw MathError.syntax }
            return .number(value)
        }
        if Self.isLetter(token) {
            var name = token
            if peek == "_" {
                index += 1
                if peek == "{" {
                    index += 1
                    var sub = ""
                    while let t = peek, t != "}" {
                        sub += t
                        index += 1
                    }
                    try expect("}")
                    name += "_" + sub
                } else if let t = next() {
                    name += "_" + t
                }
            }
            return name == "e" ? .number(M_E) : .variable(name)
        }
        throw MathError.syntax
    }

    /// Reads `{ s i n }` after \operatorname / \mathrm etc. as one word.
    private mutating func readWord() throws -> String {
        guard peek == "{" else { return next() ?? "" }
        index += 1
        var word = ""
        while let t = peek, t != "}" {
            word += t.hasPrefix("\\") ? String(t.dropFirst()) : t
            index += 1
        }
        try expect("}")
        return word
    }

    private mutating func functionCall(_ name: String) throws -> MathNode {
        var function = name
        var exponent: MathNode?
        var base: MathNode?

        if peek == "^" {
            index += 1
            // \sin^{-1} x means arcsin x
            if peek == "{", token(at: index + 1) == "-", token(at: index + 2) == "1", token(at: index + 3) == "}",
               ["sin", "cos", "tan"].contains(function) {
                index += 4
                function = "arc" + function
            } else {
                exponent = try argument()
            }
        }
        if peek == "_" && function == "log" {
            index += 1
            base = try argument()
        }

        let input: MathNode
        if let next = peek, ["(", "{", "[", "\\{", "|"].contains(next) {
            input = try power()
        } else {
            // \sin 2x, \cos x, \tan 30^\circ
            var node = try power()
            while let next = peek, Self.isDigit(next) || Self.isLetter(next) || Self.greek.contains(next) || next == "\\pi" {
                node = .binary("*", node, try power())
            }
            input = node
        }

        var call: MathNode = .call(function, input)
        if let base = base {
            call = .binary("/", .call("ln", input), .call("ln", base))
        }
        if let exponent = exponent {
            call = .binary("^", call, exponent)
        }
        return call
    }

    private mutating func integral() throws -> MathNode {
        var lower: MathNode?
        var upper: MathNode?
        for _ in 0..<2 {
            if peek == "_" {
                index += 1
                lower = try argument()
            } else if peek == "^" {
                index += 1
                upper = try argument()
            }
        }

        // Body runs up to the differential: "d x" or "\mathrm { d } x".
        let start = index
        var depth = 0
        var cursor = index
        var bodyEnd = tokens.count
        var resume = tokens.count
        var variable = "x"
        while cursor < tokens.count {
            let t = tokens[cursor]
            if ["{", "(", "[", "\\{"].contains(t) {
                depth += 1
            } else if ["}", ")", "]", "\\}"].contains(t) {
                if depth == 0 { bodyEnd = cursor; resume = cursor; break }
                depth -= 1
            }
            if depth == 0 {
                if t == "d", let v = token(at: cursor + 1), Self.isLetter(v) {
                    bodyEnd = cursor
                    variable = v
                    resume = cursor + 2
                    break
                }
                if ["\\mathrm", "\\text", "\\operatorname"].contains(t), token(at: cursor + 1) == "{", token(at: cursor + 2) == "d",
                   token(at: cursor + 3) == "}", let v = token(at: cursor + 4), Self.isLetter(v) {
                    bodyEnd = cursor
                    variable = v
                    resume = cursor + 5
                    break
                }
            }
            cursor += 1
        }

        guard bodyEnd > start else { throw MathError.syntax }
        let body = try LatexParser.parse(Array(tokens[start..<bodyEnd]))
        index = resume
        guard let a = lower, let b = upper else { throw MathError.indefiniteIntegral }
        return .integral(a, b, body, variable)
    }

    private mutating func series(product: Bool) throws -> MathNode {
        var variable = "n"
        var from: MathNode = .number(1)
        var to: MathNode?
        for _ in 0..<2 {
            if peek == "_" {
                index += 1
                try expect("{")
                if let v = next() { variable = v }
                try expect("=")
                from = try expression()
                try expect("}")
            } else if peek == "^" {
                index += 1
                to = try argument()
            }
        }
        guard let upper = to else { throw MathError.syntax }
        let body = try term()
        return .series(product, variable, from, upper, body)
    }
}
