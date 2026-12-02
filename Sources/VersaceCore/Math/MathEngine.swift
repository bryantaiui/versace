import Foundation

// MARK: - Angle Mode & Evaluation Value

enum AngleMode: String, Codable, CaseIterable {
    case radians = "Rad"
    case degrees = "Deg"
}

enum MathSubject: String, Codable, CaseIterable, Identifiable {
    case basic = "Basic"
    case calculus = "Calculus"
    case linear = "Linear Alg"
    var id: String { rawValue }
}

enum MathValue: Equatable {
    case scalar(Double)
    case rational(Rational)
    case matrix([[Double]])
    case rationalMatrix([[Rational]])
    case symbolic(SymExpr)

    var asScalar: Double? {
        switch self {
        case .scalar(let v): return v
        case .rational(let q): return q.doubleValue
        default: return nil
        }
    }

    var asRational: Rational? {
        switch self {
        case .rational(let q): return q
        case .scalar(let v): return Rational(double: v)
        default: return nil
        }
    }

    var asMatrix: [[Double]]? {
        switch self {
        case .matrix(let m): return m
        case .rationalMatrix(let rm): return rm.map { $0.map(\.doubleValue) }
        default: return nil
        }
    }

    var asRationalMatrix: [[Rational]]? {
        switch self {
        case .rationalMatrix(let rm): return rm
        case .matrix(let m): return RationalMatrixOps.toRationalMatrix(m)
        default: return nil
        }
    }
}

enum MathEvalError: Error, LocalizedError, Equatable {
    case message(String)
    var errorDescription: String? {
        if case .message(let s) = self { return s }
        return nil
    }
}

// MARK: - Formatting & Rational Hint

enum MathFormat {
    static func scalar(_ v: Double) -> String {
        if v.isNaN { return "NaN" }
        if v.isInfinite { return v > 0 ? "∞" : "-∞" }
        if abs(v) < 1e-12 { return "0" }
        if abs(v - v.rounded()) < 1e-10 && abs(v) < 1e14 {
            return String(Int64(v.rounded()))
        }
        let s = String(format: "%.8g", v)
        return s == "-0" ? "0" : s
    }

    static func rationalHint(_ v: Double) -> String? {
        guard v.isFinite, abs(v) < 1e6 else { return nil }
        if abs(v - v.rounded()) < 1e-10 { return nil }
        if let q = Rational(double: v, maxDen: 500), q.den > 1 { return q.text }
        return nil
    }

    static func display(_ val: MathValue, preferFractions: Bool = true) -> (main: String, hint: String?) {
        switch val {
        case .rational(let q):
            if preferFractions || q.isInteger {
                return (q.text, q.isInteger ? nil : scalar(q.doubleValue))
            }
            return (scalar(q.doubleValue), q.den > 1 ? q.text : nil)

        case .scalar(let v):
            return (scalar(v), rationalHint(v))

        case .rationalMatrix(let rm):
            let rows = rm.map { row in
                "[ " + row.map { preferFractions ? $0.text : scalar($0.doubleValue) }.joined(separator: "  ") + " ]"
            }
            return (rows.joined(separator: "\n"), "\(rm.count)×\(rm.first?.count ?? 0) matrix")

        case .matrix(let m):
            let rows = m.map { row in
                "[ " + row.map { v in
                    if preferFractions, let q = Rational(double: v, maxDen: 500) { return q.text }
                    return scalar(v)
                }.joined(separator: "  ") + " ]"
            }
            return (rows.joined(separator: "\n"), "\(m.count)×\(m.first?.count ?? 0) matrix")

        case .symbolic(let expr):
            return (MathUnicode.fromLaTeX(expr.toLaTeX()), "exact")
        }
    }

    static func latex(_ val: MathValue, preferFractions: Bool = true) -> String {
        switch val {
        case .rational(let q):
            return preferFractions ? q.latex : scalar(q.doubleValue)
        case .scalar(let v):
            if preferFractions, let q = Rational(double: v, maxDen: 500), q.den > 1 { return q.latex }
            return scalar(v)
        case .rationalMatrix(let rm):
            let body = rm.map { row in
                row.map { preferFractions ? $0.latex : scalar($0.doubleValue) }.joined(separator: " & ")
            }.joined(separator: " \\\\ ")
            return "\\begin{bmatrix} \(body) \\end{bmatrix}"
        case .matrix(let m):
            let body = m.map { row in
                row.map { v in
                    if preferFractions, let q = Rational(double: v, maxDen: 500) { return q.latex }
                    return scalar(v)
                }.joined(separator: " & ")
            }.joined(separator: " \\\\ ")
            return "\\begin{bmatrix} \(body) \\end{bmatrix}"
        case .symbolic(let expr):
            return expr.toLaTeX()
        }
    }
}

// MARK: - Natural Math Shorthand → LaTeX (retained for compatibility & pasted expressions)

enum MathShorthand {
    private static let symbols: [(String, String)] = [
        ("infinity", "\\infty"), ("infty", "\\infty"), ("inf", "\\infty"),
        ("alpha", "\\alpha"), ("beta", "\\beta"), ("gamma", "\\gamma"), ("delta", "\\delta"),
        ("epsilon", "\\epsilon"), ("zeta", "\\zeta"), ("eta", "\\eta"), ("theta", "\\theta"),
        ("iota", "\\iota"), ("kappa", "\\kappa"), ("lambda", "\\lambda"), ("mu", "\\mu"),
        ("nu", "\\nu"), ("xi", "\\xi"), ("rho", "\\rho"), ("sigma", "\\sigma"),
        ("tau", "\\tau"), ("upsilon", "\\upsilon"), ("phi", "\\phi"), ("chi", "\\chi"),
        ("psi", "\\psi"), ("omega", "\\omega"),
        ("Gamma", "\\Gamma"), ("Delta", "\\Delta"), ("Theta", "\\Theta"),
        ("Lambda", "\\Lambda"), ("Sigma", "\\Sigma"), ("Omega", "\\Omega"), ("Phi", "\\Phi"),
        ("pi", "\\pi"), ("partial", "\\partial"), ("nabla", "\\nabla"),
    ]
    private static let funcs: Set<String> = [
        "sin", "cos", "tan", "csc", "sec", "cot",
        "asin", "acos", "atan", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "ln", "log", "exp", "det", "lim", "min", "max",
    ]
    private static let opNames: Set<String> = ["rref", "inv", "rank", "trace", "tr", "eig", "dot", "cross", "norm", "transpose"]

    static func toLaTeX(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        let parts = splitTopLevelStatements(s)
        if parts.count > 1 { return parts.map { convertSingle($0) }.joined(separator: " \\\\ ") }
        return convertSingle(s)
    }

    private static func splitTopLevelStatements(_ s: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        for ch in s {
            if ch == "(" || ch == "[" || ch == "{" { depth += 1 }
            else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1) }
            if (ch == ";" || ch == "\n") && depth == 0 {
                let t = cur.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { out.append(t) }
                cur = ""
            } else { cur.append(ch) }
        }
        let t = cur.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { out.append(t) }
        return out
    }

    private static func convertSingle(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return "" }
        s = replaceMatrices(s)
        s = replaceFunctionN(s, name: "int", arity: 4) { a in "\\int_{\(convertSingle(a[2]))}^{\(convertSingle(a[3]))} \(convertSingle(a[0])) \\, d\(a[1])" }
        s = replaceFunctionN(s, name: "sum", arity: 4) { a in "\\sum_{\(a[1])=\(convertSingle(a[2]))}^{\(convertSingle(a[3]))} \(convertSingle(a[0]))" }
        s = replaceFunctionN(s, name: "prod", arity: 4) { a in "\\prod_{\(a[1])=\(convertSingle(a[2]))}^{\(convertSingle(a[3]))} \(convertSingle(a[0]))" }
        s = replaceFunctionN(s, name: "deriv", arity: 3) { a in "\\left.\\frac{d}{d\(a[1])}\\left(\(convertSingle(a[0]))\\right)\\right|_{\(a[1])=\(convertSingle(a[2]))}" }
        s = replaceFunctionN(s, name: "lim", arity: 3) { a in "\\lim_{\(a[1]) \\to \(convertSingle(a[2]))} \(convertSingle(a[0]))" }
        s = replaceInlineBigOp(s, keyword: "int", latex: "\\int")
        s = replaceInlineBigOp(s, keyword: "sum", latex: "\\sum")
        s = replaceInlineBigOp(s, keyword: "prod", latex: "\\prod")
        s = replaceInlineLim(s)
        s = replaceDerivativePrefix(s)
        s = replaceFunctionN(s, name: "sqrt", arity: 1) { a in "\\sqrt{\(convertSingle(a[0]))}" }
        s = replaceFunctionN(s, name: "cbrt", arity: 1) { a in "\\sqrt[3]{\(convertSingle(a[0]))}" }
        s = replaceFunctionN(s, name: "abs", arity: 1) { a in "\\left|\(convertSingle(a[0]))\\right|" }
        s = s.replacingOccurrences(of: "<->", with: " \\leftrightarrow ")
        s = s.replacingOccurrences(of: "->", with: " \\to ")
        s = s.replacingOccurrences(of: "<=", with: " \\le ")
        s = s.replacingOccurrences(of: ">=", with: " \\ge ")
        s = s.replacingOccurrences(of: "!=", with: " \\neq ")
        s = s.replacingOccurrences(of: "+-", with: " \\pm ")
        s = convertSlashesToFrac(s)
        s = replaceGroupedScript(s, marker: "^")
        s = replaceGroupedScript(s, marker: "_")
        s = replaceWordTokens(s)
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func replaceMatrices(_ s: String) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i] == "[", next < s.endIndex, s[next] == "[",
               let end = findMatchingBracket(s, openIndex: i, open: "[", close: "]") {
                let inner = String(s[s.index(after: i)..<end])
                if let tex = parseMatrixLiteralToLaTeX(inner) {
                    out += tex; i = s.index(after: end); continue
                }
            }
            out.append(s[i]); i = next
        }
        return out
    }

    private static func parseMatrixLiteralToLaTeX(_ inner: String) -> String? {
        var rows: [[String]] = []; var i = inner.startIndex
        while i < inner.endIndex {
            if inner[i] == "[" {
                guard let end = findMatchingBracket(inner, openIndex: i, open: "[", close: "]") else { return nil }
                let rowStr = String(inner[inner.index(after: i)..<end])
                rows.append(splitTopLevelComma(rowStr).map { convertSingle($0) })
                i = inner.index(after: end)
            } else { i = inner.index(after: i) }
        }
        guard !rows.isEmpty else { return nil }
        return "\\begin{bmatrix} " + rows.map { $0.joined(separator: " & ") }.joined(separator: " \\\\ ") + " \\end{bmatrix}"
    }

    private static func replaceInlineBigOp(_ s: String, keyword: String, latex: String) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix(keyword), isWordBoundaryBefore(s, i) {
                let afterKw = s.index(i, offsetBy: keyword.count)
                if afterKw == s.endIndex || (!s[afterKw].isLetter && !s[afterKw].isNumber) {
                    var idx = afterKw; var sub: String?; var sup: String?
                    while idx < s.endIndex && s[idx] == " " { idx = s.index(after: idx) }
                    if idx < s.endIndex && s[idx] == "_" {
                        let (tok, next) = readScriptAtom(s, after: s.index(after: idx)); sub = tok; idx = next
                    }
                    if idx < s.endIndex && s[idx] == "^" {
                        let (tok, next) = readScriptAtom(s, after: s.index(after: idx)); sup = tok; idx = next
                    }
                    if sub != nil || sup != nil {
                        out += latex
                        if let sub { out += "_{\(convertSingle(sub))}" }
                        if let sup { out += "^{\(convertSingle(sup))}" }
                        out += " "; i = idx; continue
                    }
                }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    private static func replaceInlineLim(_ s: String) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("lim_"), isWordBoundaryBefore(s, i) {
                let (tok, next) = readScriptAtom(s, after: s.index(i, offsetBy: 4))
                out += "\\lim_{\(tok.replacingOccurrences(of: "->", with: " \\to "))} "
                i = next; continue
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    private static func replaceDerivativePrefix(_ s: String) -> String {
        var result = s
        for v in ["x", "t", "y", "z", "u", "n"] {
            let pat = "d/d\(v)"
            var out = ""; var i = result.startIndex
            while i < result.endIndex {
                if result[i...].hasPrefix(pat), isWordBoundaryBefore(result, i) {
                    let after = result.index(i, offsetBy: pat.count)
                    if after == result.endIndex || (!result[after].isLetter && !result[after].isNumber) {
                        out += "\\frac{d}{d\(v)}"; i = after; continue
                    }
                }
                out.append(result[i]); i = result.index(after: i)
            }
            result = out
        }
        return result
    }

    private static func convertSlashesToFrac(_ s: String) -> String {
        var chars = Array(s)
        for _ in 0..<16 {
            guard let slashIdx = (0..<chars.count).first(where: { chars[$0] == "/" && ($0 == 0 || chars[$0 - 1] != "\\") }) else { break }
            let (lStart, lExpr) = extractLeftOperand(chars, before: slashIdx)
            let (rEnd, rExpr) = extractRightOperand(chars, after: slashIdx)
            guard !lExpr.isEmpty && !rExpr.isEmpty else { break }
            let rep = Array("\\frac{\(stripOuterParens(lExpr))}{\(stripOuterParens(rExpr))}")
            chars.replaceSubrange(lStart...rEnd, with: rep)
        }
        return String(chars)
    }

    private static func extractLeftOperand(_ chars: [Character], before slash: Int) -> (Int, String) {
        var i = slash - 1
        while i >= 0 && chars[i] == " " { i -= 1 }
        guard i >= 0 else { return (slash, "") }
        if chars[i] == ")" || chars[i] == "}" {
            let close = chars[i], open: Character = close == ")" ? "(" : "{"
            var depth = 1, j = i - 1
            while j >= 0 && depth > 0 {
                if chars[j] == close { depth += 1 } else if chars[j] == open { depth -= 1 }
                if depth == 0 { break }; j -= 1
            }
            var start = max(0, j), k = start - 1
            while k >= 0 && (chars[k].isLetter || chars[k] == "\\" || chars[k] == "_") { start = k; k -= 1 }
            return (start, String(chars[start...i]))
        }
        var start = i
        while start > 0 {
            let prev = chars[start - 1]
            if prev.isLetter || prev.isNumber || prev == "." || prev == "_" || prev == "^" || prev == "\\" { start -= 1 } else { break }
        }
        return (start, String(chars[start...i]))
    }

    private static func extractRightOperand(_ chars: [Character], after slash: Int) -> (Int, String) {
        var i = slash + 1
        while i < chars.count && chars[i] == " " { i += 1 }
        guard i < chars.count else { return (slash, "") }
        if chars[i] == "(" || chars[i] == "{" {
            let open = chars[i], close: Character = open == "(" ? ")" : "}"
            var depth = 1, j = i + 1
            while j < chars.count && depth > 0 {
                if chars[j] == open { depth += 1 } else if chars[j] == close { depth -= 1 }
                if depth == 0 { break }; j += 1
            }
            let end = min(chars.count - 1, j)
            return (end, String(chars[i...end]))
        }
        var end = i
        while end + 1 < chars.count {
            let nxt = chars[end + 1]
            if nxt.isLetter || nxt.isNumber || nxt == "." || nxt == "_" || nxt == "^" { end += 1 } else { break }
        }
        if end + 1 < chars.count && chars[end + 1] == "(" {
            var depth = 1, j = end + 2
            while j < chars.count && depth > 0 {
                if chars[j] == "(" { depth += 1 } else if chars[j] == ")" { depth -= 1 }
                if depth == 0 { break }; j += 1
            }
            end = min(chars.count - 1, j)
        }
        return (end, String(chars[i...end]))
    }

    private static func stripOuterParens(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("(") && t.hasSuffix(")") else { return t }
        var depth = 0
        for (idx, c) in t.enumerated() {
            if c == "(" { depth += 1 }
            else if c == ")" { depth -= 1; if depth == 0 && idx < t.count - 1 { return t } }
        }
        return String(t.dropFirst().dropLast())
    }

    private static func replaceGroupedScript(_ s: String, marker: Character) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i] == marker {
                let after = s.index(after: i)
                if after < s.endIndex && s[after] == "(",
                   let end = findMatchingBracket(s, openIndex: after, open: "(", close: ")") {
                    out.append(marker); out += "{\(s[s.index(after: after)..<end])}"
                    i = s.index(after: end); continue
                } else if after < s.endIndex && s[after] != "{" {
                    var end = after
                    while end < s.endIndex && (s[end].isNumber || s[end].isLetter) { end = s.index(after: end) }
                    let tok = String(s[after..<end])
                    if tok.count > 1 { out.append(marker); out += "{\(tok)}"; i = end; continue }
                }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    private static func replaceWordTokens(_ s: String) -> String {
        let symMap = Dictionary(uniqueKeysWithValues: symbols)
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "\\" {
                out.append(s[i]); i = s.index(after: i)
                while i < s.endIndex && s[i].isLetter { out.append(s[i]); i = s.index(after: i) }
                continue
            }
            if s[i].isLetter {
                var end = i
                while end < s.endIndex && s[end].isLetter { end = s.index(after: end) }
                let word = String(s[i..<end])
                if let tex = symMap[word] { out += tex }
                else if funcs.contains(word) { out += "\\\(word)" }
                else if opNames.contains(word) { out += "\\operatorname{\(word)}" }
                else { out += word }
                i = end; continue
            }
            if s[i] == "*" { out += " \\cdot "; i = s.index(after: i); continue }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    private static func replaceFunctionN(_ s: String, name: String, arity: Int, format: ([String]) -> String) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("\(name)("), isWordBoundaryBefore(s, i) {
                let openIdx = s.index(i, offsetBy: name.count)
                if let closeIdx = findMatchingBracket(s, openIndex: openIdx, open: "(", close: ")") {
                    let args = splitTopLevelComma(String(s[s.index(after: openIdx)..<closeIdx]))
                    if args.count == arity { out += format(args); i = s.index(after: closeIdx); continue }
                }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    static func splitTopLevelComma(_ s: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        for ch in s {
            if ch == "(" || ch == "[" || ch == "{" { depth += 1 }
            else if ch == ")" || ch == "]" || ch == "}" { depth = max(0, depth - 1) }
            if ch == "," && depth == 0 { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" }
            else { cur.append(ch) }
        }
        let tail = cur.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty || !out.isEmpty { out.append(tail) }
        return out
    }

    private static func readScriptAtom(_ s: String, after idx: String.Index) -> (String, String.Index) {
        guard idx < s.endIndex else { return ("", idx) }
        if s[idx] == "(" || s[idx] == "{" {
            let open = s[idx], close: Character = open == "(" ? ")" : "}"
            if let end = findMatchingBracket(s, openIndex: idx, open: open, close: close) {
                return (String(s[s.index(after: idx)..<end]), s.index(after: end))
            }
        }
        var end = idx
        while end < s.endIndex && !s[end].isWhitespace && s[end] != "^" && s[end] != "_" { end = s.index(after: end) }
        return (String(s[idx..<end]), end)
    }

    private static func findMatchingBracket(_ s: String, openIndex: String.Index, open: Character, close: Character) -> String.Index? {
        var depth = 0, i = openIndex
        while i < s.endIndex {
            if s[i] == open { depth += 1 }
            else if s[i] == close { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    private static func isWordBoundaryBefore(_ s: String, _ i: String.Index) -> Bool {
        guard i > s.startIndex else { return true }
        let prev = s[s.index(before: i)]
        return !prev.isLetter && !prev.isNumber && prev != "_" && prev != "\\"
    }
}

// MARK: - Unicode Converter (from LaTeX)

enum MathUnicode {
    private static let replacements: [(String, String)] = [
        ("\\leftrightarrow", "↔"), ("\\to", "→"), ("\\Rightarrow", "⇒"), ("\\le", "≤"), ("\\ge", "≥"),
        ("\\neq", "≠"), ("\\pm", "±"), ("\\infty", "∞"), ("\\cdot", "·"), ("\\times", "×"),
        ("\\partial", "∂"), ("\\nabla", "∇"), ("\\approx", "≈"), ("\\equiv", "≡"),
        ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\epsilon", "ε"),
        ("\\zeta", "ζ"), ("\\eta", "η"), ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"),
        ("\\pi", "π"), ("\\rho", "ρ"), ("\\sigma", "σ"), ("\\tau", "τ"), ("\\phi", "φ"), ("\\omega", "ω"),
        ("\\Gamma", "Γ"), ("\\Delta", "Δ"), ("\\Theta", "Θ"), ("\\Lambda", "Λ"), ("\\Sigma", "Σ"), ("\\Omega", "Ω"),
        ("\\int", "∫"), ("\\sum", "∑"), ("\\prod", "∏"), ("\\lim", "lim"),
        ("\\sqrt", "√"), ("\\,", " "), ("\\left", ""), ("\\right", ""),
        ("\\sin", "sin"), ("\\cos", "cos"), ("\\tan", "tan"), ("\\sec", "sec"), ("\\csc", "csc"), ("\\cot", "cot"),
        ("\\ln", "ln"), ("\\log", "log"),
    ]
    private static let supMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ", "T": "ᵀ",
    ]
    private static let subMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎", "i": "ᵢ", "j": "ⱼ", "n": "ₙ", "x": "ₓ",
    ]

    static func fromLaTeX(_ latex: String) -> String {
        var s = latex
        while let r = s.range(of: "\\frac{") {
            let after = r.upperBound
            guard let (num, afterNum) = readBraceGroup(s, start: after),
                  afterNum < s.endIndex, s[afterNum] == "{",
                  let (den, afterDen) = readBraceGroup(s, start: s.index(after: afterNum)) else { break }
            let nStr = num.count <= 2 && !num.contains(" ") ? num : "(\(num))"
            let dStr = den.count <= 2 && !den.contains(" ") ? den : "(\(den))"
            s.replaceSubrange(r.lowerBound..<afterDen, with: "\(nStr)/\(dStr)")
        }
        for (k, v) in replacements { s = s.replacingOccurrences(of: k, with: v) }
        s = convertScripts(s, marker: "^", map: supMap)
        s = convertScripts(s, marker: "_", map: subMap)
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convertScripts(_ s: String, marker: Character, map: [Character: Character]) -> String {
        var out = ""; var i = s.startIndex
        while i < s.endIndex {
            if s[i] == marker {
                let next = s.index(after: i)
                if next < s.endIndex && s[next] == "{", let (grp, end) = readBraceGroup(s, start: s.index(after: next)) {
                    if grp.allSatisfy({ map[$0] != nil }) { out += String(grp.compactMap { map[$0] }); i = end; continue }
                } else if next < s.endIndex, let mapped = map[s[next]] {
                    out.append(mapped); i = s.index(after: next); continue
                }
            }
            out.append(s[i]); i = s.index(after: i)
        }
        return out
    }

    private static func readBraceGroup(_ s: String, start: String.Index) -> (String, String.Index)? {
        var depth = 1, i = start
        while i < s.endIndex && depth > 0 {
            if s[i] == "{" { depth += 1 }
            else if s[i] == "}" { depth -= 1; if depth == 0 { return (String(s[start..<i]), s.index(after: i)) } }
            i = s.index(after: i)
        }
        return nil
    }
}

// MARK: - Math Evaluator (Scalar, Symbolic d/dx, Calculus, Exact Rational Linear Algebra)

enum MathEvaluator {
    private enum Tok: Equatable {
        case num(Double)
        case ident(String)
        case op(String)
        case lparen, rparen, lbracket, rbracket, comma
    }

    private indirect enum Expr {
        case num(Double)
        case variable(String)
        case vector([Expr])
        case unary(String, Expr)
        case factorial(Expr)
        case transpose(Expr)
        case binary(String, Expr, Expr)
        case call(String, [Expr])
    }

    static func evaluate(_ input: String, angleMode: AngleMode = .radians) throws -> MathValue {
        let normalized = preprocessCalculusAndLaTeX(input)
        let statements = splitStatements(normalized)
        guard !statements.isEmpty else { throw MathEvalError.message("Enter an expression to evaluate.") }
        var env: [String: MathValue] = [
            "pi": .scalar(.pi), "e": .scalar(M_E), "tau": .scalar(2 * .pi), "inf": .scalar(.infinity),
        ]
        var last: MathValue = .scalar(0)
        for st in statements {
            if let eq = topLevelEqualsIndex(st) {
                let lhs = String(st[..<eq]).trimmingCharacters(in: .whitespaces)
                let rhs = String(st[st.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !lhs.isEmpty && lhs.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
                    && !rhs.isEmpty && !lhs.contains("x") && lhs != "x" {
                    let expr = try parse(rhs)
                    let val = try eval(expr, env: env, angle: angleMode)
                    env[lhs] = val
                    last = val
                } else if lhs == "x" && !rhs.contains("x") {
                    let expr = try parse(rhs)
                    let val = try eval(expr, env: env, angle: angleMode)
                    env[lhs] = val
                    last = val
                } else {
                    let lExpr = try parse(lhs), rExpr = try parse(rhs)
                    let root = try solveForX(lhs: lExpr, rhs: rExpr, env: env, angle: angleMode)
                    last = Rational(double: root).map(MathValue.rational) ?? .scalar(root)
                }
            } else {
                let expr = try parse(st)
                last = try eval(expr, env: env, angle: angleMode)
            }
        }
        return last
    }

    private static func preprocessCalculusAndLaTeX(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "\\cdot", with: "*")
        s = s.replacingOccurrences(of: "\\times", with: "*")
        s = s.replacingOccurrences(of: "\\pi", with: "pi")
        s = s.replacingOccurrences(of: "\\infty", with: "inf")
        s = s.replacingOccurrences(of: "\\left", with: "")
        s = s.replacingOccurrences(of: "\\right", with: "")
        while let r = s.range(of: "\\frac{") {
            let after = r.upperBound
            if let (n, afterN) = readBrace(s, start: after),
               afterN < s.endIndex, s[afterN] == "{",
               let (d, afterD) = readBrace(s, start: s.index(after: afterN)) {
                s.replaceSubrange(r.lowerBound..<afterD, with: "((\(n))/(\(d)))")
            } else { break }
        }
        for fn in ["sqrt", "sin", "cos", "tan", "asin", "acos", "atan", "ln", "log", "exp", "det"] {
            s = s.replacingOccurrences(of: "\\\(fn)", with: fn)
        }
        s = s.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")

        if let m = matchInlineIntegral(s) { return m }
        if let m = matchInlineSumProd(s, op: "sum") { return m }
        if let m = matchInlineSumProd(s, op: "prod") { return m }
        if let m = matchInlineLimit(s) { return m }
        return s
    }

    private static func readBrace(_ s: String, start: String.Index) -> (String, String.Index)? {
        var depth = 1, i = start
        while i < s.endIndex {
            if s[i] == "{" { depth += 1 }
            else if s[i] == "}" { depth -= 1; if depth == 0 { return (String(s[start..<i]), s.index(after: i)) } }
            i = s.index(after: i)
        }
        return nil
    }

    private static func matchInlineIntegral(_ s: String) -> String? {
        let pattern = #"^\s*int_([^\s^]+|\([^)]+\))\^([^\s]+|\([^)]+\))\s+(.+?)\s+d([A-Za-z])\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges == 5 else { return nil }
        func g(_ idx: Int) -> String { String(s[Range(m.range(at: idx), in: s)!]) }
        return "int(\(g(3)), \(g(4)), \(g(1)), \(g(2)))"
    }

    private static func matchInlineSumProd(_ s: String, op: String) -> String? {
        let pattern = #"^\s*"# + op + #"_\(([A-Za-z])\s*=\s*([^)]+)\)\^([^\s]+|\([^)]+\))\s+(.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges == 5 else { return nil }
        func g(_ idx: Int) -> String { String(s[Range(m.range(at: idx), in: s)!]) }
        return "\(op)(\(g(4)), \(g(1)), \(g(2)), \(g(3)))"
    }

    private static func matchInlineLimit(_ s: String) -> String? {
        let pattern = #"^\s*lim_\(([A-Za-z])\s*->\s*([^)]+)\)\s+(.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges == 4 else { return nil }
        func g(_ idx: Int) -> String { String(s[Range(m.range(at: idx), in: s)!]) }
        return "lim(\(g(3)), \(g(1)), \(g(2)))"
    }

    private static func splitStatements(_ s: String) -> [String] {
        var out: [String] = [], cur = "", depth = 0
        for ch in s {
            if ch == "(" || ch == "[" { depth += 1 } else if ch == ")" || ch == "]" { depth = max(0, depth - 1) }
            if (ch == ";" || ch == "\n") && depth == 0 {
                let t = cur.trimmingCharacters(in: .whitespaces); if !t.isEmpty { out.append(t) }; cur = ""
            } else { cur.append(ch) }
        }
        let t = cur.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { out.append(t) }
        return out
    }

    private static func topLevelEqualsIndex(_ s: String) -> String.Index? {
        var depth = 0
        for i in s.indices {
            let c = s[i]
            if c == "(" || c == "[" { depth += 1 } else if c == ")" || c == "]" { depth = max(0, depth - 1) }
            else if c == "=" && depth == 0 { return i }
        }
        return nil
    }

    private static let knownFunctions: Set<String> = [
        "sin", "cos", "tan", "csc", "sec", "cot", "asin", "acos", "atan", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "ln", "log", "log2", "logb", "exp", "sqrt", "cbrt", "abs",
        "floor", "ceil", "round", "min", "max", "ncr", "npr",
        "det", "inv", "rref", "transpose", "tr", "trace", "rank", "eig", "dot", "cross", "norm",
        "int", "deriv", "symderiv", "sum", "prod", "lim", "limplus", "limminus",
    ]

    private static func tokenize(_ s: String) throws -> [Tok] {
        var toks: [Tok] = [], i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c.isWhitespace { i = s.index(after: i); continue }
            if c.isNumber || (c == "." && s.index(after: i) < s.endIndex && s[s.index(after: i)].isNumber) {
                var end = s.index(after: i), sawDot = (c == "."), sawExp = false
                while end < s.endIndex {
                    let ch = s[end]
                    if ch.isNumber { end = s.index(after: end) }
                    else if ch == "." && !sawDot && !sawExp { sawDot = true; end = s.index(after: end) }
                    else if (ch == "e" || ch == "E") && !sawExp {
                        let nxt = s.index(after: end)
                        if nxt < s.endIndex && (s[nxt].isNumber || s[nxt] == "+" || s[nxt] == "-") {
                            sawExp = true; end = s.index(after: nxt)
                            while end < s.endIndex && s[end].isNumber { end = s.index(after: end) }
                        } else { break }
                    } else { break }
                }
                guard let v = Double(String(s[i..<end])) else { throw MathEvalError.message("Invalid number") }
                toks.append(.num(v)); i = end; continue
            }
            if c.isLetter || c == "_" {
                var end = i
                while end < s.endIndex && (s[end].isLetter || s[end].isNumber || s[end] == "_") { end = s.index(after: end) }
                toks.append(.ident(String(s[i..<end]))); i = end; continue
            }
            switch c {
            case "+", "-", "*", "/", "^", "!": toks.append(.op(String(c)))
            case "(": toks.append(.lparen)
            case ")": toks.append(.rparen)
            case "[": toks.append(.lbracket)
            case "]": toks.append(.rbracket)
            case ",": toks.append(.comma)
            default: throw MathEvalError.message("Unexpected character '\(c)'")
            }
            i = s.index(after: i)
        }
        return insertImplicitMultiplication(toks)
    }

    private static func insertImplicitMultiplication(_ toks: [Tok]) -> [Tok] {
        guard toks.count > 1 else { return toks }
        var out: [Tok] = [toks[0]]
        for i in 1..<toks.count {
            let prev = toks[i - 1], cur = toks[i]
            let prevEndsVal: Bool = switch prev {
            case .num, .rparen, .rbracket, .op("!"): true
            case .ident(let n): !knownFunctions.contains(n.lowercased())
            default: false
            }
            let curStartsVal: Bool = switch cur {
            case .num, .lparen, .lbracket, .ident: true
            default: false
            }
            if prevEndsVal && curStartsVal {
                if case .ident(let n) = prev, knownFunctions.contains(n.lowercased()), cur == .lparen {
                    // function call
                } else { out.append(.op("*")) }
            }
            out.append(cur)
        }
        return out
    }

    private static func parse(_ s: String) throws -> Expr {
        let toks = try tokenize(s)
        var pos = 0
        func peek() -> Tok? { pos < toks.count ? toks[pos] : nil }
        func next() -> Tok { let t = toks[pos]; pos += 1; return t }

        func parseAdd() throws -> Expr {
            var lhs = try parseMul()
            while let t = peek(), t == .op("+") || t == .op("-") {
                _ = next(); lhs = .binary(t == .op("+") ? "+" : "-", lhs, try parseMul())
            }
            return lhs
        }
        func parseMul() throws -> Expr {
            var lhs = try parseUnary()
            while let t = peek(), t == .op("*") || t == .op("/") {
                _ = next(); lhs = .binary(t == .op("*") ? "*" : "/", lhs, try parseUnary())
            }
            return lhs
        }
        func parseUnary() throws -> Expr {
            if peek() == .op("-") { _ = next(); return .unary("-", try parseUnary()) }
            if peek() == .op("+") { _ = next(); return try parseUnary() }
            return try parsePower()
        }
        func parsePower() throws -> Expr {
            let base = try parsePostfix()
            if peek() == .op("^") {
                _ = next()
                if peek() == .ident("T") || peek() == .ident("t") { _ = next(); return .transpose(base) }
                return .binary("^", base, try parseUnary())
            }
            return base
        }
        func parsePostfix() throws -> Expr {
            var e = try parsePrimary()
            while peek() == .op("!") { _ = next(); e = .factorial(e) }
            return e
        }
        func parsePrimary() throws -> Expr {
            guard let t = peek() else { throw MathEvalError.message("Fill in all [?] slots to evaluate") }
            switch t {
            case .num(let v): _ = next(); return .num(v)
            case .lparen:
                _ = next(); let inner = try parseAdd()
                guard peek() == .rparen else { throw MathEvalError.message("Missing ')'") }
                _ = next(); return inner
            case .lbracket:
                _ = next(); var items: [Expr] = []
                if peek() != .rbracket {
                    items.append(try parseAdd())
                    while peek() == .comma { _ = next(); items.append(try parseAdd()) }
                }
                guard peek() == .rbracket else { throw MathEvalError.message("Missing ']'") }
                _ = next(); return .vector(items)
            case .ident(let name):
                _ = next()
                if peek() == .lparen {
                    _ = next(); var args: [Expr] = []
                    if peek() != .rparen {
                        args.append(try parseAdd())
                        while peek() == .comma { _ = next(); args.append(try parseAdd()) }
                    }
                    guard peek() == .rparen else { throw MathEvalError.message("Missing ')' after \(name)") }
                    _ = next(); return .call(name.lowercased(), args)
                }
                return .variable(name)
            default:
                throw MathEvalError.message("Incomplete expression")
            }
        }

        let ast = try parseAdd()
        if pos < toks.count { throw MathEvalError.message("Unexpected trailing syntax") }
        return ast
    }

    private static func toSymExpr(_ expr: Expr) throws -> SymExpr {
        switch expr {
        case .num(let v): return Rational(double: v).map(SymExpr.rat) ?? .real(v)
        case .variable(let name): return .sym(name)
        case .unary("-", let a): return .neg(try toSymExpr(a))
        case .unary(_, let a): return try toSymExpr(a)
        case .binary("+", let l, let r): return .add(try toSymExpr(l), try toSymExpr(r))
        case .binary("-", let l, let r): return .sub(try toSymExpr(l), try toSymExpr(r))
        case .binary("*", let l, let r): return .mul(try toSymExpr(l), try toSymExpr(r))
        case .binary("/", let l, let r): return .div(try toSymExpr(l), try toSymExpr(r))
        case .binary("^", let l, let r): return .pow(try toSymExpr(l), try toSymExpr(r))
        case .call(let fn, let args): return .call(fn, try args.map(toSymExpr))
        default: throw MathEvalError.message("Cannot convert expression to symbolic form")
        }
    }

    private static func eval(_ expr: Expr, env: [String: MathValue], angle: AngleMode) throws -> MathValue {
        switch expr {
        case .num(let v):
            if let q = Rational(double: v) { return .rational(q) }
            return .scalar(v)
        case .variable(let name):
            if let v = env[name] ?? env[name.lowercased()] { return v }
            throw MathEvalError.message("Unknown symbol '\(name)'")
        case .vector(let items):
            let evaluated = try items.map { try eval($0, env: env, angle: angle) }
            if evaluated.allSatisfy({ $0.asScalar != nil }) {
                if evaluated.allSatisfy({ $0.asRational != nil }) {
                    return .rationalMatrix([evaluated.compactMap(\.asRational)])
                }
                return .matrix([evaluated.compactMap(\.asScalar)])
            }
            var rows: [[Double]] = []
            for item in evaluated {
                guard let m = item.asMatrix, m.count == 1 else { throw MathEvalError.message("Invalid matrix row") }
                rows.append(m[0])
            }
            let cols = rows.first?.count ?? 0
            guard rows.allSatisfy({ $0.count == cols }) && cols > 0 else {
                throw MathEvalError.message("Matrix rows must have equal length")
            }
            if let rm = RationalMatrixOps.toRationalMatrix(rows) { return .rationalMatrix(rm) }
            return .matrix(rows)

        case .unary("-", let inner):
            switch try eval(inner, env: env, angle: angle) {
            case .rational(let q): return q.negated().map(MathValue.rational) ?? .scalar(-q.doubleValue)
            case .scalar(let v): return .scalar(-v)
            case .rationalMatrix(let rm):
                let neg = rm.map { $0.compactMap { $0.negated() } }
                if neg.count == rm.count && neg.enumerated().allSatisfy({ $0.element.count == rm[$0.offset].count }) {
                    return .rationalMatrix(neg)
                }
                return .matrix(rm.map { $0.map { -$0.doubleValue } })
            case .matrix(let m): return .matrix(m.map { $0.map { -$0 } })
            case .symbolic(let s): return .symbolic(SymSimplifier.simplify(.neg(s)))
            }
        case .unary(_, let inner):
            return try eval(inner, env: env, angle: angle)
        case .transpose(let inner):
            let val = try eval(inner, env: env, angle: angle)
            if let rm = val.asRationalMatrix {
                let cols = rm.first?.count ?? 0
                return .rationalMatrix((0..<cols).map { c in rm.map { $0[c] } })
            }
            guard let m = val.asMatrix else { throw MathEvalError.message("Transpose requires a matrix") }
            return .matrix(MatrixOps.transpose(m))
        case .factorial(let inner):
            guard let v = try eval(inner, env: env, angle: angle).asScalar, v >= 0, v <= 170, abs(v - v.rounded()) < 1e-9 else {
                throw MathEvalError.message("Factorial requires integer 0…170")
            }
            let res = tgamma(v + 1)
            return Rational(double: res).map(MathValue.rational) ?? .scalar(res)
        case .binary(let op, let l, let r):
            let lv = try eval(l, env: env, angle: angle), rv = try eval(r, env: env, angle: angle)
            return try applyBinary(op, lv, rv)
        case .call(let fn, let args):
            return try evalCall(fn, args: args, env: env, angle: angle)
        }
    }

    private static func applyBinary(_ op: String, _ lv: MathValue, _ rv: MathValue) throws -> MathValue {
        if let qa = lv.asRational, let qb = rv.asRational {
            switch op {
            case "+": if let q = qa.added(to: qb) { return .rational(q) }
            case "-": if let q = qa.subtracting(qb) { return .rational(q) }
            case "*": if let q = qa.multiplied(by: qb) { return .rational(q) }
            case "/":
                guard !qb.isZero else { throw MathEvalError.message("Division by zero") }
                if let q = qa.divided(by: qb) { return .rational(q) }
            default: break
            }
        }
        if let a = lv.asScalar, let b = rv.asScalar {
            switch op {
            case "+": return .scalar(a + b)
            case "-": return .scalar(a - b)
            case "*": return .scalar(a * b)
            case "/": guard abs(b) > 1e-15 else { throw MathEvalError.message("Division by zero") }; return .scalar(a / b)
            case "^":
                let p = pow(a, b)
                return Rational(double: p).map(MathValue.rational) ?? .scalar(p)
            default: throw MathEvalError.message("Unsupported operator \(op)")
            }
        }
        if let ra = lv.asRationalMatrix, let rb = rv.asRationalMatrix {
            switch op {
            case "+": if let m = RationalMatrixOps.add(ra, rb, sign: .one) { return .rationalMatrix(m) }
            case "-": if let m = RationalMatrixOps.add(ra, rb, sign: Rational(-1, 1)) { return .rationalMatrix(m) }
            case "*": if let m = RationalMatrixOps.mul(ra, rb) { return .rationalMatrix(m) }
            default: break
            }
        }
        if let ma = lv.asMatrix, let mb = rv.asMatrix {
            switch op {
            case "+": return .matrix(try MatrixOps.add(ma, mb, sign: 1))
            case "-": return .matrix(try MatrixOps.add(ma, mb, sign: -1))
            case "*": return .matrix(try MatrixOps.mul(ma, mb))
            default: throw MathEvalError.message("Unsupported matrix operation")
            }
        }
        if let m = lv.asMatrix, let s = rv.asScalar {
            switch op {
            case "*": return .matrix(m.map { $0.map { $0 * s } })
            case "/": guard abs(s) > 1e-15 else { throw MathEvalError.message("Division by zero") }; return .matrix(m.map { $0.map { $0 / s } })
            case "^":
                guard abs(s - s.rounded()) < 1e-9 else { throw MathEvalError.message("Matrix exponent must be an integer") }
                let exp = Int(s.rounded())
                if exp == -1, let rm = lv.asRationalMatrix, let inv = RationalMatrixOps.inverse(rm) { return .rationalMatrix(inv) }
                return .matrix(try MatrixOps.power(m, exp))
            default: throw MathEvalError.message("Unsupported matrix-scalar operation")
            }
        }
        if let s = lv.asScalar, let m = rv.asMatrix, op == "*" {
            return .matrix(m.map { $0.map { s * $0 } })
        }
        throw MathEvalError.message("Incompatible operands")
    }

    private static func evalCall(_ fn: String, args: [Expr], env: [String: MathValue], angle: AngleMode) throws -> MathValue {
        switch fn {
        case "symderiv":
            guard args.count == 2, case .variable(let v) = args[1] else {
                throw MathEvalError.message("Use d/dx(expr)")
            }
            let sym = try toSymExpr(args[0])
            let deriv = try SymDifferentiator.differentiate(sym, wrt: v)
            return .symbolic(deriv)

        case "deriv":
            guard args.count == 3, case .variable(let v) = args[1],
                  let at = try eval(args[2], env: env, angle: angle).asScalar else {
                throw MathEvalError.message("Use deriv(expr, var, x0)")
            }
            let h = max(1e-5, abs(at) * 1e-5)
            func f(_ x: Double) throws -> Double {
                var local = env; local[v] = .scalar(x)
                guard let s = try eval(args[0], env: local, angle: angle).asScalar else { throw MathEvalError.message("Scalar expected") }
                return s
            }
            return .scalar(try (-f(at + 2 * h) + 8 * f(at + h) - 8 * f(at - h) + f(at - 2 * h)) / (12 * h))

        case "int":
            guard args.count == 4, case .variable(let v) = args[1],
                  let a = try eval(args[2], env: env, angle: angle).asScalar,
                  let b = try eval(args[3], env: env, angle: angle).asScalar else {
                throw MathEvalError.message("Use int(expr, var, a, b)")
            }
            if a == b { return .rational(.zero) }
            let n = 128, h = (b - a) / Double(n)
            var sum = 0.0
            for i in 0...n {
                let x = a + Double(i) * h
                var local = env; local[v] = .scalar(x)
                guard let y = try eval(args[0], env: local, angle: angle).asScalar, y.isFinite else {
                    throw MathEvalError.message("Integrand undefined at \(v)=\(x)")
                }
                let coeff = (i == 0 || i == n) ? 1.0 : (i % 2 == 1 ? 4.0 : 2.0)
                sum += coeff * y
            }
            return .scalar(sum * h / 3.0)

        case "sum", "prod":
            guard args.count == 4, case .variable(let v) = args[1],
                  let aD = try eval(args[2], env: env, angle: angle).asScalar,
                  let bD = try eval(args[3], env: env, angle: angle).asScalar else {
                throw MathEvalError.message("Use \(fn)(expr, var, start, end)")
            }
            let a = Int(aD.rounded()), b = Int(bD.rounded())
            guard a <= b, b - a <= 50_000 else { throw MathEvalError.message("Range must be ≤ 50,000 terms") }
            var acc = fn == "sum" ? 0.0 : 1.0
            for k in a...b {
                var local = env; local[v] = .scalar(Double(k))
                guard let y = try eval(args[0], env: local, angle: angle).asScalar else { throw MathEvalError.message("Scalar expected") }
                if fn == "sum" { acc += y } else { acc *= y }
            }
            return Rational(double: acc).map(MathValue.rational) ?? .scalar(acc)

        case "lim", "limplus", "limminus":
            guard args.count == 3, case .variable(let v) = args[1],
                  let target = try eval(args[2], env: env, angle: angle).asScalar else {
                throw MathEvalError.message("Use lim(expr, var, target)")
            }
            func f(_ x: Double) throws -> Double {
                var local = env; local[v] = .scalar(x)
                guard let s = try eval(args[0], env: local, angle: angle).asScalar else { throw MathEvalError.message("Scalar expected") }
                return s
            }
            if target.isInfinite {
                return .scalar(try f(target > 0 ? 1e6 : -1e6))
            }
            let d = max(1e-6, abs(target) * 1e-6)
            if fn == "limplus" { return .scalar(try f(target + d)) }
            if fn == "limminus" { return .scalar(try f(target - d)) }
            let left = try f(target - d), right = try f(target + d)
            guard left.isFinite && right.isFinite, abs(left - right) < max(1e-3, 1e-3 * max(abs(left), abs(right))) else {
                throw MathEvalError.message("Limit diverges or does not exist")
            }
            return .scalar((left + right) / 2.0)
        default: break
        }

        let vals = try args.map { try eval($0, env: env, angle: angle) }
        switch fn {
        case "det":
            guard vals.count == 1 else { throw MathEvalError.message("det(M) expects a matrix") }
            if let rm = vals[0].asRationalMatrix, let q = RationalMatrixOps.determinant(rm) { return .rational(q) }
            guard let m = vals[0].asMatrix else { throw MathEvalError.message("det(M) expects a matrix") }
            return .scalar(try MatrixOps.determinant(m))
        case "inv":
            guard vals.count == 1 else { throw MathEvalError.message("inv(M) expects a matrix") }
            if let rm = vals[0].asRationalMatrix {
                if let inv = RationalMatrixOps.inverse(rm) { return .rationalMatrix(inv) }
            }
            guard let m = vals[0].asMatrix else { throw MathEvalError.message("inv(M) expects a matrix") }
            return .matrix(try MatrixOps.inverse(m))
        case "rref":
            guard vals.count == 1 else { throw MathEvalError.message("rref(M) expects a matrix") }
            if let rm = vals[0].asRationalMatrix, let r = RationalMatrixOps.rref(rm) { return .rationalMatrix(r) }
            guard let m = vals[0].asMatrix else { throw MathEvalError.message("rref(M) expects a matrix") }
            return .matrix(MatrixOps.rref(m))
        case "transpose", "tr":
            guard vals.count == 1, let m = vals[0].asMatrix else { throw MathEvalError.message("\(fn)(M) expects a matrix") }
            if fn == "tr" {
                let t = try MatrixOps.trace(m)
                return Rational(double: t).map(MathValue.rational) ?? .scalar(t)
            }
            if let rm = vals[0].asRationalMatrix {
                let cols = rm.first?.count ?? 0
                return .rationalMatrix((0..<cols).map { c in rm.map { $0[c] } })
            }
            return .matrix(MatrixOps.transpose(m))
        case "trace":
            guard vals.count == 1, let m = vals[0].asMatrix else { throw MathEvalError.message("trace(M) expects a matrix") }
            let t = try MatrixOps.trace(m)
            return Rational(double: t).map(MathValue.rational) ?? .scalar(t)
        case "rank":
            guard vals.count == 1, let m = vals[0].asMatrix else { throw MathEvalError.message("rank(M) expects a matrix") }
            return .rational(Rational(Int64(MatrixOps.rank(m)), 1))
        case "eig":
            guard vals.count == 1, let m = vals[0].asMatrix else { throw MathEvalError.message("eig(M) expects a 2×2 or 3×3 matrix") }
            return .matrix([try MatrixOps.realEigenvalues(m)])
        case "dot":
            guard vals.count == 2, let a = vals[0].asMatrix, let b = vals[1].asMatrix else {
                throw MathEvalError.message("dot(u, v) expects two vectors")
            }
            return .scalar(try MatrixOps.dot(a, b))
        case "cross":
            guard vals.count == 2, let a = vals[0].asMatrix, let b = vals[1].asMatrix else {
                throw MathEvalError.message("cross(u, v) expects two 3D vectors")
            }
            return .matrix([try MatrixOps.cross(a, b)])
        case "norm":
            guard vals.count == 1, let a = vals[0].asMatrix else { throw MathEvalError.message("norm(v) expects a vector") }
            return .scalar(sqrt(a.flatMap { $0 }.reduce(0) { $0 + $1 * $1 }))
        default: break
        }

        let scalars = vals.compactMap(\.asScalar)
        guard scalars.count == vals.count else { throw MathEvalError.message("Expected scalar arguments for \(fn)") }
        let toRad: (Double) -> Double = { angle == .degrees ? $0 * .pi / 180.0 : $0 }
        let fromRad: (Double) -> Double = { angle == .degrees ? $0 * 180.0 / .pi : $0 }

        switch (fn, scalars.count) {
        case ("sin", 1): return .scalar(sin(toRad(scalars[0])))
        case ("cos", 1): return .scalar(cos(toRad(scalars[0])))
        case ("tan", 1): return .scalar(tan(toRad(scalars[0])))
        case ("sec", 1): return .scalar(1.0 / cos(toRad(scalars[0])))
        case ("csc", 1): return .scalar(1.0 / sin(toRad(scalars[0])))
        case ("cot", 1): return .scalar(1.0 / tan(toRad(scalars[0])))
        case ("asin", 1), ("arcsin", 1): return .scalar(fromRad(asin(scalars[0])))
        case ("acos", 1), ("arccos", 1): return .scalar(fromRad(acos(scalars[0])))
        case ("atan", 1), ("arctan", 1): return .scalar(fromRad(atan(scalars[0])))
        case ("sinh", 1): return .scalar(sinh(scalars[0]))
        case ("cosh", 1): return .scalar(cosh(scalars[0]))
        case ("tanh", 1): return .scalar(tanh(scalars[0]))
        case ("ln", 1): guard scalars[0] > 0 else { throw MathEvalError.message("ln domain > 0") }; return .scalar(log(scalars[0]))
        case ("log", 1): guard scalars[0] > 0 else { throw MathEvalError.message("log domain > 0") }; return .scalar(log10(scalars[0]))
        case ("log2", 1): guard scalars[0] > 0 else { throw MathEvalError.message("log2 domain > 0") }; return .scalar(log2(scalars[0]))
        case ("logb", 2):
            guard scalars[0] > 0 && scalars[0] != 1 && scalars[1] > 0 else { throw MathEvalError.message("Invalid log base or argument") }
            let r = log(scalars[1]) / log(scalars[0])
            return Rational(double: r).map(MathValue.rational) ?? .scalar(r)
        case ("exp", 1): return .scalar(exp(scalars[0]))
        case ("sqrt", 1): guard scalars[0] >= 0 else { throw MathEvalError.message("sqrt of negative number") }; return .scalar(sqrt(scalars[0]))
        case ("cbrt", 1): return .scalar(cbrt(scalars[0]))
        case ("abs", 1): return .scalar(abs(scalars[0]))
        case ("floor", 1): return .scalar(floor(scalars[0]))
        case ("ceil", 1): return .scalar(ceil(scalars[0]))
        case ("round", 1): return .scalar(scalars[0].rounded())
        case ("min", _) where !scalars.isEmpty: return .scalar(scalars.min()!)
        case ("max", _) where !scalars.isEmpty: return .scalar(scalars.max()!)
        case ("ncr", 2):
            let n = Int(scalars[0].rounded()), r = Int(scalars[1].rounded())
            guard n >= 0, r >= 0, r <= n, n <= 60 else { throw MathEvalError.message("Invalid nCr") }
            var res = 1.0; let k = min(r, n - r)
            for i in 0..<k { res = res * Double(n - i) / Double(i + 1) }
            return .scalar(res.rounded())
        case ("npr", 2):
            let n = Int(scalars[0].rounded()), r = Int(scalars[1].rounded())
            guard n >= 0, r >= 0, r <= n, n <= 20 else { throw MathEvalError.message("Invalid nPr") }
            var res = 1.0; for i in 0..<r { res *= Double(n - i) }; return .scalar(res)
        default: throw MathEvalError.message("Unknown function '\(fn)'")
        }
    }

    private static func solveForX(lhs: Expr, rhs: Expr, env: [String: MathValue], angle: AngleMode) throws -> Double {
        func g(_ x: Double) -> Double? {
            var local = env; local["x"] = .scalar(x)
            guard let l = try? eval(lhs, env: local, angle: angle).asScalar,
                  let r = try? eval(rhs, env: local, angle: angle).asScalar,
                  l.isFinite, r.isFinite else { return nil }
            return l - r
        }
        let probes: [Double] = [-100, -20, -10, -5, -2, -1, -0.5, 0, 0.5, 1, 2, 5, 10, 20, 100]
        var prevX = probes[0], prevY = g(prevX)
        for x in probes.dropFirst() {
            let y = g(x)
            if let y, abs(y) < 1e-11 { return x }
            if let py = prevY, let cy = y, (py < 0 && cy > 0) || (py > 0 && cy < 0) {
                var lo = prevX, hi = x, yLo = py
                for _ in 0..<60 {
                    let mid = (lo + hi) * 0.5
                    guard let ym = g(mid) else { break }
                    if abs(ym) < 1e-12 { return mid }
                    if (yLo < 0 && ym < 0) || (yLo > 0 && ym > 0) { lo = mid; yLo = ym } else { hi = mid }
                }
                return (lo + hi) * 0.5
            }
            prevX = x; prevY = y
        }
        throw MathEvalError.message("No real root found in [-100, 100]")
    }
}

// MARK: - Matrix Operations (Double fallback + Eigenvalues)

enum MatrixOps {
    static func add(_ a: [[Double]], _ b: [[Double]], sign: Double) throws -> [[Double]] {
        guard a.count == b.count, a.first?.count == b.first?.count else { throw MathEvalError.message("Matrix dimensions must match") }
        return zip(a, b).map { rA, rB in zip(rA, rB).map { $0 + sign * $1 } }
    }

    static func mul(_ a: [[Double]], _ b: [[Double]]) throws -> [[Double]] {
        guard let colsA = a.first?.count, colsA == b.count, let colsB = b.first?.count else {
            throw MathEvalError.message("Matrix dimensions incompatible for multiplication")
        }
        var out = Array(repeating: Array(repeating: 0.0, count: colsB), count: a.count)
        for i in 0..<a.count { for k in 0..<colsA { for j in 0..<colsB { out[i][j] += a[i][k] * b[k][j] } } }
        return out
    }

    static func transpose(_ a: [[Double]]) -> [[Double]] {
        guard let cols = a.first?.count, cols > 0 else { return [] }
        return (0..<cols).map { c in a.map { $0[c] } }
    }

    static func trace(_ a: [[Double]]) throws -> Double {
        guard !a.isEmpty, a.count == a.first?.count else { throw MathEvalError.message("Trace requires a square matrix") }
        return (0..<a.count).reduce(0.0) { $0 + a[$1][$1] }
    }

    static func determinant(_ a: [[Double]]) throws -> Double {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { throw MathEvalError.message("det() requires a square matrix") }
        var m = a, det = 1.0
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<n where abs(m[r][col]) > abs(m[pivot][col]) { pivot = r }
            if abs(m[pivot][col]) < 1e-12 { return 0 }
            if pivot != col { m.swapAt(col, pivot); det = -det }
            let d = m[col][col]; det *= d
            for r in (col + 1)..<n {
                let factor = m[r][col] / d
                for c in col..<n { m[r][c] -= factor * m[col][c] }
            }
        }
        return det
    }

    static func inverse(_ a: [[Double]]) throws -> [[Double]] {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { throw MathEvalError.message("inv() requires a square matrix") }
        var aug = (0..<n).map { r in a[r] + (0..<n).map { c in r == c ? 1.0 : 0.0 } }
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<n where abs(aug[r][col]) > abs(aug[pivot][col]) { pivot = r }
            guard abs(aug[pivot][col]) > 1e-12 else { throw MathEvalError.message("Matrix is singular (det = 0)") }
            if pivot != col { aug.swapAt(col, pivot) }
            let div = aug[col][col]
            for c in 0..<(2 * n) { aug[col][c] /= div }
            for r in 0..<n where r != col {
                let factor = aug[r][col]
                for c in 0..<(2 * n) { aug[r][c] -= factor * aug[col][c] }
            }
        }
        return aug.map { Array($0[n..<(2 * n)]) }
    }

    static func power(_ a: [[Double]], _ exp: Int) throws -> [[Double]] {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { throw MathEvalError.message("Power requires a square matrix") }
        if exp == 0 { return (0..<n).map { r in (0..<n).map { c in r == c ? 1.0 : 0.0 } } }
        var base = exp < 0 ? try inverse(a) : a, e = abs(exp)
        var res = (0..<n).map { r in (0..<n).map { c in r == c ? 1.0 : 0.0 } }
        while e > 0 {
            if e & 1 == 1 { res = try mul(res, base) }
            e >>= 1; if e > 0 { base = try mul(base, base) }
        }
        return res
    }

    static func rref(_ a: [[Double]]) -> [[Double]] {
        guard !a.isEmpty, let cols = a.first?.count, cols > 0 else { return a }
        var m = a, lead = 0
        for r in 0..<m.count {
            if lead >= cols { break }
            var i = r
            while abs(m[i][lead]) < 1e-12 {
                i += 1
                if i == m.count { i = r; lead += 1; if lead == cols { return cleanZeros(m) } }
            }
            m.swapAt(i, r)
            let lv = m[r][lead]
            for j in 0..<cols { m[r][j] /= lv }
            for other in 0..<m.count where other != r {
                let factor = m[other][lead]
                for j in 0..<cols { m[other][j] -= factor * m[r][j] }
            }
            lead += 1
        }
        return cleanZeros(m)
    }

    static func rank(_ a: [[Double]]) -> Int {
        rref(a).filter { row in row.contains { abs($0) > 1e-9 } }.count
    }

    static func realEigenvalues(_ a: [[Double]]) throws -> [Double] {
        let n = a.count
        guard (n == 2 || n == 3), a.allSatisfy({ $0.count == n }) else {
            throw MathEvalError.message("eig() supports 2×2 and 3×3 square matrices")
        }
        if n == 2 {
            let tr = a[0][0] + a[1][1]
            let det = a[0][0] * a[1][1] - a[0][1] * a[1][0]
            let disc = tr * tr - 4 * det
            guard disc >= -1e-10 else { throw MathEvalError.message("Complex eigenvalues (discriminant < 0)") }
            let s = sqrt(max(0, disc))
            return [(tr + s) / 2, (tr - s) / 2]
        }
        let tr = try trace(a)
        let a2 = try mul(a, a)
        let tr2 = try trace(a2)
        let c2 = tr, c1 = 0.5 * (tr * tr - tr2), c0 = try determinant(a)
        func p(_ x: Double) -> Double { x * x * x - c2 * x * x + c1 * x - c0 }
        let bound = 1.0 + max(abs(c2), max(abs(c1), abs(c0)))
        var r1: Double?
        let steps = 200
        var prevX = -bound, prevY = p(prevX)
        for i in 1...steps {
            let x = -bound + (2 * bound) * Double(i) / Double(steps)
            let y = p(x)
            if abs(y) < 1e-11 { r1 = x; break }
            if (prevY < 0 && y > 0) || (prevY > 0 && y < 0) {
                var lo = prevX, hi = x, yLo = prevY
                for _ in 0..<60 {
                    let mid = 0.5 * (lo + hi), ym = p(mid)
                    if abs(ym) < 1e-12 { lo = mid; hi = mid; break }
                    if (yLo < 0 && ym < 0) || (yLo > 0 && ym > 0) { lo = mid; yLo = ym } else { hi = mid }
                }
                r1 = 0.5 * (lo + hi); break
            }
            prevX = x; prevY = y
        }
        guard let root1 = r1 else { throw MathEvalError.message("Could not isolate 3×3 eigenvalue") }
        let b = root1 - c2, c = c1 + root1 * b, disc = b * b - 4 * c
        guard disc >= -1e-9 else { return [root1] }
        let s = sqrt(max(0, disc))
        return [root1, (-b + s) / 2, (-b - s) / 2].sorted(by: >)
    }

    static func dot(_ a: [[Double]], _ b: [[Double]]) throws -> Double {
        let vA = a.flatMap { $0 }, vB = b.flatMap { $0 }
        guard vA.count == vB.count, !vA.isEmpty else { throw MathEvalError.message("Vectors must have the same length") }
        return zip(vA, vB).reduce(0.0) { $0 + $1.0 * $1.1 }
    }

    static func cross(_ a: [[Double]], _ b: [[Double]]) throws -> [Double] {
        let u = a.flatMap { $0 }, v = b.flatMap { $0 }
        guard u.count == 3, v.count == 3 else { throw MathEvalError.message("cross() requires 3D vectors") }
        return [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
    }

    private static func cleanZeros(_ m: [[Double]]) -> [[Double]] {
        m.map { row in row.map { abs($0) < 1e-11 ? 0 : $0 } }
    }
}

// MARK: - MathStore

struct MathHistoryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var rawInput: String
    var latex: String
    var resultText: String?
    var document: MathDocument? = nil
}

final class MathStore: ObservableObject {
    @Published var document: MathDocument = MathDocument.sampleIntegral() {
        didSet {
            if autoSyncLaTeX { syncFromDocument() }
        }
    }
    @Published var selection: MathSelection? = nil
    private var selectionAnchor: Int? = nil

    @Published var subject: MathSubject = .calculus
    @Published var angleMode: AngleMode = .radians {
        didSet { evaluateCurrent() }
    }
    @Published var preferFractions: Bool = true {
        didSet { evaluateCurrent() }
    }

    @Published var latexOutput: String = ""
    @Published var autoSyncLaTeX: Bool = true {
        didSet { if autoSyncLaTeX { syncFromDocument() } }
    }
    @Published private(set) var evalText: String? = nil
    @Published private(set) var evalHint: String? = nil
    @Published private(set) var evalLaTeX: String? = nil
    @Published private(set) var evalError: String? = nil
    @Published private(set) var history: [MathHistoryItem] = []

    var onPopOut: (() -> Void)?
    private var undoStack: [MathDocument] = []
    private var redoStack: [MathDocument] = []
    private static let historyKey = "math.history"

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init() {
        loadHistory()
        syncFromDocument()
    }

    func syncFromDocument() {
        latexOutput = document.toLaTeX()
        evaluate(document.toEvalString())
    }

    func evaluateCurrent() {
        if autoSyncLaTeX { evaluate(document.toEvalString()) }
        else { evaluate(latexOutput) }
    }

    func evaluate(_ source: String) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            evalText = nil; evalHint = nil; evalLaTeX = nil; evalError = nil; return
        }
        do {
            let val = try MathEvaluator.evaluate(trimmed, angleMode: angleMode)
            let d = MathFormat.display(val, preferFractions: preferFractions)
            evalText = d.main
            evalHint = d.hint
            evalLaTeX = MathFormat.latex(val, preferFractions: preferFractions)
            evalError = nil
        } catch {
            evalText = nil; evalHint = nil; evalLaTeX = nil
            evalError = looksEvaluable(trimmed) ? error.localizedDescription : nil
        }
    }

    // MARK: Document Editing (with Undo/Redo)

    private func recordUndo() {
        undoStack.append(document)
        if undoStack.count > 50 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(document)
        selection = nil; selectionAnchor = nil
        autoSyncLaTeX = true
        document = prev
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        selection = nil; selectionAnchor = nil
        autoSyncLaTeX = true
        document = next
    }

    func typeText(_ text: String) {
        recordUndo()
        autoSyncLaTeX = true
        document.insertTyped(text, selection: selection)
        clearSelection()
    }

    func insertTemplate(_ template: MathTemplate) {
        recordUndo()
        autoSyncLaTeX = true
        document.insertTemplate(template, selection: selection)
        clearSelection()
    }

    func backspace() {
        recordUndo()
        autoSyncLaTeX = true
        document.deleteBackward(selection: selection)
        clearSelection()
    }

    func focusSlot(_ id: UUID, at index: Int? = nil) {
        clearSelection()
        document.focusSlot(id, at: index)
    }

    func moveLeft() { clearSelection(); document.moveLeft() }
    func moveRight() { clearSelection(); document.moveRight() }
    func moveVertical(up: Bool) { clearSelection(); document.moveVertical(up: up) }
    func jumpSlot(forward: Bool) { clearSelection(); document.jumpSlot(forward: forward) }

    func extendSelection(forward: Bool) {
        let sid = document.cursor.slotID
        guard let slot = document.slot(withID: sid), !slot.items.isEmpty else { return }
        if selection?.slotID != sid { selectionAnchor = document.cursor.index }
        let anchor = selectionAnchor ?? document.cursor.index
        let nextIdx = forward ? min(slot.items.count, document.cursor.index + 1) : max(0, document.cursor.index - 1)
        document.cursor.index = nextIdx
        let lo = min(anchor, nextIdx), hi = max(anchor, nextIdx)
        selection = lo < hi ? MathSelection(slotID: sid, range: lo..<hi) : nil
    }

    func selectCurrentSlotAll() {
        let sid = document.cursor.slotID
        guard let slot = document.slot(withID: sid), !slot.items.isEmpty else { return }
        selectionAnchor = 0
        selection = MathSelection(slotID: sid, range: 0..<slot.items.count)
        document.cursor.index = slot.items.count
    }

    func clearSelection() {
        selection = nil
        selectionAnchor = nil
    }

    func clear() {
        recordUndo()
        clearSelection()
        autoSyncLaTeX = true
        document = MathDocument()
    }

    func mutateActiveMatrix(addRow: Bool = false, removeRow: Bool = false, addCol: Bool = false, removeCol: Bool = false) {
        guard let mid = document.activeMatrixID() else { return }
        recordUndo()
        document.mutateMatrix(atomID: mid, addRow: addRow, removeRow: removeRow, addCol: addCol, removeCol: removeCol)
    }

    // MARK: Copy & History

    enum CopyFormat { case wrappedBlock, wrappedInline, rawLaTeX, unicode }

    func textToCopy(format: CopyFormat) -> String {
        let targetLaTeX: String
        if autoSyncLaTeX, let sel = selection, let sub = document.toLaTeX(selection: sel) {
            targetLaTeX = sub
        } else {
            targetLaTeX = latexOutput
        }
        switch format {
        case .wrappedBlock: return "$$\n\(targetLaTeX)\n$$"
        case .wrappedInline: return "$\(targetLaTeX)$"
        case .rawLaTeX: return targetLaTeX
        case .unicode: return MathUnicode.fromLaTeX(targetLaTeX)
        }
    }

    func saveToHistory() {
        let t = latexOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let item = MathHistoryItem(rawInput: document.toEvalString(), latex: t, resultText: evalText, document: document)
        history.removeAll { $0.latex == item.latex }
        history.insert(item, at: 0)
        if history.count > 20 { history = Array(history.prefix(20)) }
        if let d = try? JSONEncoder().encode(history) { UserDefaults.standard.set(d, forKey: Self.historyKey) }
    }

    func loadFromHistory(_ item: MathHistoryItem) {
        recordUndo()
        clearSelection()
        autoSyncLaTeX = true
        if let doc = item.document {
            document = doc
        } else {
            latexOutput = item.latex
            autoSyncLaTeX = false
            evaluate(item.rawInput)
        }
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    private func loadHistory() {
        guard let d = UserDefaults.standard.data(forKey: Self.historyKey),
              let list = try? JSONDecoder().decode([MathHistoryItem].self, from: d) else { return }
        history = list
    }

    private func looksEvaluable(_ s: String) -> Bool {
        !s.contains("?") && (s.contains("=") || s.contains("[[") || s.contains("det(") || s.contains("inv(")
            || s.contains("rref(") || s.contains("eig(") || s.contains("deriv(") || s.contains("symderiv(")
            || s.contains("int(") || s.contains("lim(") || s.contains("sum("))
    }
}
