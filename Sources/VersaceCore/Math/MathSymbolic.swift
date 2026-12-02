import Foundation

// MARK: - Exact Rational Arithmetic (overflow-safe Int64)

struct Rational: Equatable, Hashable {
    let num: Int64
    let den: Int64

    static let zero = Rational(0, 1)
    static let one = Rational(1, 1)

    init(_ num: Int64, _ den: Int64 = 1) {
        if den == 0 {
            self.num = 0; self.den = 1; return
        }
        if num == 0 {
            self.num = 0; self.den = 1; return
        }
        let sign: Int64 = (den < 0) ? -1 : 1
        let a = num == Int64.min ? Int64.max : abs(num)
        let b = den == Int64.min ? Int64.max : abs(den)
        let g = Self.gcd(a, b)
        self.num = (num / g) * sign
        self.den = abs(den) / g
    }

    init?(double x: Double, maxDen: Int64 = 10_000) {
        guard x.isFinite, abs(x) < 1e9 else { return nil }
        if abs(x - x.rounded()) < 1e-11 {
            self.init(Int64(x.rounded()), 1)
            return
        }
        let sign: Int64 = x < 0 ? -1 : 1
        var a = abs(x)
        var h1: Int64 = 1, h0: Int64 = 0
        var k1: Int64 = 0, k0: Int64 = 1
        for _ in 0..<24 {
            let f = Int64(floor(a))
            let (mh, ov1) = f.multipliedReportingOverflow(by: h1)
            let (h2, ov2) = mh.addingReportingOverflow(h0)
            let (mk, ov3) = f.multipliedReportingOverflow(by: k1)
            let (k2, ov4) = mk.addingReportingOverflow(k0)
            if ov1 || ov2 || ov3 || ov4 || k2 > maxDen { break }
            h0 = h1; h1 = h2
            k0 = k1; k1 = k2
            let frac = a - Double(f)
            if frac < 1e-11 { break }
            a = 1.0 / frac
        }
        guard k1 > 0, abs(Double(sign * h1) / Double(k1) - x) < 1e-9 else { return nil }
        self.init(sign * h1, k1)
    }

    var doubleValue: Double { Double(num) / Double(den) }
    var isZero: Bool { num == 0 }
    var isOne: Bool { num == 1 && den == 1 }
    var isInteger: Bool { den == 1 }

    var text: String { den == 1 ? "\(num)" : "\(num)/\(den)" }
    var latex: String {
        if den == 1 { return "\(num)" }
        return num < 0 ? "-\\frac{\(-num)}{\(den)}" : "\\frac{\(num)}{\(den)}"
    }

    func negated() -> Rational? {
        guard num != Int64.min else { return nil }
        return Rational(-num, den)
    }

    func added(to other: Rational) -> Rational? {
        let g = Self.gcd(den, other.den)
        let d1 = den / g
        let d2 = other.den / g
        let (lhs, ov1) = num.multipliedReportingOverflow(by: d2)
        let (rhs, ov2) = other.num.multipliedReportingOverflow(by: d1)
        let (newNum, ov3) = lhs.addingReportingOverflow(rhs)
        let (newDen, ov4) = den.multipliedReportingOverflow(by: d2)
        guard !ov1, !ov2, !ov3, !ov4, newDen > 0 else { return nil }
        return Rational(newNum, newDen)
    }

    func subtracting(_ other: Rational) -> Rational? {
        guard let neg = other.negated() else { return nil }
        return added(to: neg)
    }

    func multiplied(by other: Rational) -> Rational? {
        let g1 = Self.gcd(abs(num), other.den)
        let g2 = Self.gcd(abs(other.num), den)
        let a = num / g1, b = other.num / g2
        let d1 = den / g2, d2 = other.den / g1
        let (newNum, ov1) = a.multipliedReportingOverflow(by: b)
        let (newDen, ov2) = d1.multipliedReportingOverflow(by: d2)
        guard !ov1, !ov2, newDen > 0 else { return nil }
        return Rational(newNum, newDen)
    }

    func divided(by other: Rational) -> Rational? {
        guard !other.isZero else { return nil }
        return multiplied(by: Rational(other.den, other.num))
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a), y = abs(b)
        while y != 0 { let t = x % y; x = y; y = t }
        return max(1, x)
    }
}

// MARK: - Exact Rational Matrix Operations

enum RationalMatrixOps {
    static func toRationalMatrix(_ m: [[Double]]) -> [[Rational]]? {
        var out: [[Rational]] = []
        for row in m {
            var rRow: [Rational] = []
            for v in row {
                guard let q = Rational(double: v) else { return nil }
                rRow.append(q)
            }
            out.append(rRow)
        }
        return out
    }

    static func determinant(_ a: [[Rational]]) -> Rational? {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { return nil }
        var m = a
        var det = Rational.one
        for col in 0..<n {
            guard let pivot = (col..<n).first(where: { !m[$0][col].isZero }) else { return .zero }
            if pivot != col {
                m.swapAt(col, pivot)
                guard let neg = det.negated() else { return nil }
                det = neg
            }
            let d = m[col][col]
            guard let nextDet = det.multiplied(by: d) else { return nil }
            det = nextDet
            for r in (col + 1)..<n where !m[r][col].isZero {
                guard let factor = m[r][col].divided(by: d) else { return nil }
                for c in col..<n {
                    guard let prod = factor.multiplied(by: m[col][c]),
                          let diff = m[r][c].subtracting(prod) else { return nil }
                    m[r][c] = diff
                }
            }
        }
        return det
    }

    static func inverse(_ a: [[Rational]]) -> [[Rational]]? {
        let n = a.count
        guard n > 0, a.allSatisfy({ $0.count == n }) else { return nil }
        var aug = (0..<n).map { r in
            a[r] + (0..<n).map { c in r == c ? Rational.one : .zero }
        }
        for col in 0..<n {
            guard let pivot = (col..<n).first(where: { !aug[$0][col].isZero }) else { return nil }
            if pivot != col { aug.swapAt(col, pivot) }
            let div = aug[col][col]
            for c in 0..<(2 * n) {
                guard let q = aug[col][c].divided(by: div) else { return nil }
                aug[col][c] = q
            }
            for r in 0..<n where r != col && !aug[r][col].isZero {
                let factor = aug[r][col]
                for c in 0..<(2 * n) {
                    guard let prod = factor.multiplied(by: aug[col][c]),
                          let diff = aug[r][c].subtracting(prod) else { return nil }
                    aug[r][c] = diff
                }
            }
        }
        return aug.map { Array($0[n..<(2 * n)]) }
    }

    static func rref(_ a: [[Rational]]) -> [[Rational]]? {
        guard !a.isEmpty, let cols = a.first?.count, cols > 0 else { return a }
        var m = a
        var lead = 0
        for r in 0..<m.count {
            if lead >= cols { break }
            var i = r
            while m[i][lead].isZero {
                i += 1
                if i == m.count {
                    i = r; lead += 1
                    if lead == cols { return m }
                }
            }
            m.swapAt(i, r)
            let lv = m[r][lead]
            for j in 0..<cols {
                guard let q = m[r][j].divided(by: lv) else { return nil }
                m[r][j] = q
            }
            for other in 0..<m.count where other != r && !m[other][lead].isZero {
                let factor = m[other][lead]
                for j in 0..<cols {
                    guard let prod = factor.multiplied(by: m[r][j]),
                          let diff = m[other][j].subtracting(prod) else { return nil }
                    m[other][j] = diff
                }
            }
            lead += 1
        }
        return m
    }

    static func add(_ a: [[Rational]], _ b: [[Rational]], sign: Rational) -> [[Rational]]? {
        guard a.count == b.count, a.first?.count == b.first?.count else { return nil }
        var out: [[Rational]] = []
        for r in a.indices {
            var row: [Rational] = []
            for c in a[r].indices {
                guard let sb = sign.multiplied(by: b[r][c]),
                      let sum = a[r][c].added(to: sb) else { return nil }
                row.append(sum)
            }
            out.append(row)
        }
        return out
    }

    static func mul(_ a: [[Rational]], _ b: [[Rational]]) -> [[Rational]]? {
        guard let colsA = a.first?.count, colsA == b.count, let colsB = b.first?.count else { return nil }
        var out = Array(repeating: Array(repeating: Rational.zero, count: colsB), count: a.count)
        for i in 0..<a.count {
            for k in 0..<colsA where !a[i][k].isZero {
                for j in 0..<colsB where !b[k][j].isZero {
                    guard let p = a[i][k].multiplied(by: b[k][j]),
                          let sum = out[i][j].added(to: p) else { return nil }
                    out[i][j] = sum
                }
            }
        }
        return out
    }
}

// MARK: - Symbolic AST & Differentiation (d/dx)

indirect enum SymExpr: Equatable {
    case rat(Rational)
    case real(Double)
    case sym(String)
    case neg(SymExpr)
    case add(SymExpr, SymExpr)
    case sub(SymExpr, SymExpr)
    case mul(SymExpr, SymExpr)
    case div(SymExpr, SymExpr)
    case pow(SymExpr, SymExpr)
    case call(String, [SymExpr])

    static func int(_ n: Int64) -> SymExpr { .rat(Rational(n, 1)) }

    var isZero: Bool {
        switch self {
        case .rat(let q): return q.isZero
        case .real(let v): return abs(v) < 1e-12
        default: return false
        }
    }

    var isOne: Bool {
        switch self {
        case .rat(let q): return q.isOne
        case .real(let v): return abs(v - 1) < 1e-12
        default: return false
        }
    }

    var isMinusOne: Bool {
        switch self {
        case .rat(let q): return q.num == -1 && q.den == 1
        case .real(let v): return abs(v + 1) < 1e-12
        case .neg(let inner): return inner.isOne
        default: return false
        }
    }

    func depends(on variable: String) -> Bool {
        switch self {
        case .rat, .real: return false
        case .sym(let s): return s == variable
        case .neg(let a): return a.depends(on: variable)
        case .add(let a, let b), .sub(let a, let b), .mul(let a, let b), .div(let a, let b), .pow(let a, let b):
            return a.depends(on: variable) || b.depends(on: variable)
        case .call(_, let args):
            return args.contains { $0.depends(on: variable) }
        }
    }
}

enum SymDifferentiator {
    static func differentiate(_ expr: SymExpr, wrt v: String) throws -> SymExpr {
        let raw = try diff(expr, wrt: v)
        return SymSimplifier.simplify(raw)
    }

    private static func diff(_ expr: SymExpr, wrt v: String) throws -> SymExpr {
        switch expr {
        case .rat, .real:
            return .rat(.zero)
        case .sym(let name):
            return name == v ? .rat(.one) : .rat(.zero)
        case .neg(let a):
            return .neg(try diff(a, wrt: v))
        case .add(let a, let b):
            return .add(try diff(a, wrt: v), try diff(b, wrt: v))
        case .sub(let a, let b):
            return .sub(try diff(a, wrt: v), try diff(b, wrt: v))
        case .mul(let a, let b):
            if !a.depends(on: v) { return .mul(a, try diff(b, wrt: v)) }
            if !b.depends(on: v) { return .mul(try diff(a, wrt: v), b) }
            return .add(.mul(try diff(a, wrt: v), b), .mul(a, try diff(b, wrt: v)))
        case .div(let a, let b):
            if !b.depends(on: v) { return .div(try diff(a, wrt: v), b) }
            return .div(
                .sub(.mul(try diff(a, wrt: v), b), .mul(a, try diff(b, wrt: v))),
                .pow(b, .int(2))
            )
        case .pow(let base, let exp):
            let baseHasV = base.depends(on: v)
            let expHasV = exp.depends(on: v)
            if !baseHasV && !expHasV { return .rat(.zero) }
            if baseHasV && !expHasV {
                let uPrime = try diff(base, wrt: v)
                let newExp = SymSimplifier.simplify(.sub(exp, .rat(.one)))
                return .mul(.mul(exp, .pow(base, newExp)), uPrime)
            }
            if !baseHasV && expHasV {
                let vPrime = try diff(exp, wrt: v)
                if case .sym("e") = base {
                    return .mul(.pow(.sym("e"), exp), vPrime)
                }
                return .mul(.mul(.pow(base, exp), .call("ln", [base])), vPrime)
            }
            // General u(x)^v(x) = u^v * (v' ln(u) + v * u' / u)
            let uPrime = try diff(base, wrt: v)
            let vPrime = try diff(exp, wrt: v)
            return .mul(.pow(base, exp), .add(.mul(vPrime, .call("ln", [base])), .div(.mul(exp, uPrime), base)))

        case .call(let fn, let args):
            if fn == "logb", args.count == 2 {
                let base = args[0], u = args[1]
                guard !base.depends(on: v) else { throw MathEvalError.message("Symbolic derivative requires constant log base") }
                let uPrime = try diff(u, wrt: v)
                return .div(uPrime, .mul(u, .call("ln", [base])))
            }
            guard args.count == 1 else {
                throw MathEvalError.message("Symbolic derivative not supported for \(fn)")
            }
            let u = args[0]
            let uPrime = try diff(u, wrt: v)
            let outer: SymExpr
            switch fn {
            case "sin": outer = .call("cos", [u])
            case "cos": outer = .neg(.call("sin", [u]))
            case "tan": outer = .pow(.call("sec", [u]), .int(2))
            case "sec": outer = .mul(.call("sec", [u]), .call("tan", [u]))
            case "csc": outer = .neg(.mul(.call("csc", [u]), .call("cot", [u])))
            case "cot": outer = .neg(.pow(.call("csc", [u]), .int(2)))
            case "asin", "arcsin": outer = .div(.rat(.one), .call("sqrt", [.sub(.rat(.one), .pow(u, .int(2)))]))
            case "acos", "arccos": outer = .div(.int(-1), .call("sqrt", [.sub(.rat(.one), .pow(u, .int(2)))]))
            case "atan", "arctan": outer = .div(.rat(.one), .add(.rat(.one), .pow(u, .int(2))))
            case "sinh": outer = .call("cosh", [u])
            case "cosh": outer = .call("sinh", [u])
            case "tanh": outer = .div(.rat(.one), .pow(.call("cosh", [u]), .int(2)))
            case "exp": outer = .call("exp", [u])
            case "ln": outer = .div(.rat(.one), u)
            case "log": outer = .div(.rat(.one), .mul(u, .call("ln", [.int(10)])))
            case "sqrt": outer = .div(.rat(.one), .mul(.int(2), .call("sqrt", [u])))
            default:
                throw MathEvalError.message("Symbolic derivative not supported for \(fn)")
            }
            return .mul(outer, uPrime)
        }
    }
}

enum SymSimplifier {
    static func simplify(_ expr: SymExpr) -> SymExpr {
        var cur = expr
        for _ in 0..<6 {
            let next = pass(cur)
            if next == cur { break }
            cur = next
        }
        return cur
    }

    private static func pass(_ expr: SymExpr) -> SymExpr {
        switch expr {
        case .rat, .real, .sym:
            return expr
        case .neg(let a):
            let sa = pass(a)
            if sa.isZero { return .rat(.zero) }
            if case .neg(let inner) = sa { return inner }
            if case .rat(let q) = sa, let n = q.negated() { return .rat(n) }
            if case .real(let v) = sa { return .real(-v) }
            return .neg(sa)

        case .add(let a, let b):
            let sa = pass(a), sb = pass(b)
            if sa.isZero { return sb }
            if sb.isZero { return sa }
            if case .neg(let nb) = sb { return pass(.sub(sa, nb)) }
            if let combined = foldAdd(sa, sb, sign: 1) { return combined }
            return combineAdditiveTerms(.add(sa, sb))

        case .sub(let a, let b):
            let sa = pass(a), sb = pass(b)
            if sb.isZero { return sa }
            if sa.isZero { return pass(.neg(sb)) }
            if sa == sb { return .rat(.zero) }
            if case .neg(let nb) = sb { return pass(.add(sa, nb)) }
            if let combined = foldAdd(sa, sb, sign: -1) { return combined }
            return combineAdditiveTerms(.sub(sa, sb))

        case .mul(let a, let b):
            let sa = pass(a), sb = pass(b)
            if sa.isZero || sb.isZero { return .rat(.zero) }
            if sa.isOne { return sb }
            if sb.isOne { return sa }
            if sa.isMinusOne { return pass(.neg(sb)) }
            if sb.isMinusOne { return pass(.neg(sa)) }
            if case .neg(let na) = sa, case .neg(let nb) = sb { return pass(.mul(na, nb)) }
            if case .neg(let na) = sa { return pass(.neg(.mul(na, sb))) }
            if case .neg(let nb) = sb { return pass(.neg(.mul(sa, nb))) }
            if let combined = foldMul(sa, sb) { return combined }
            // Keep numeric coefficient on the left for cleaner canonical form & term combining.
            if isNumber(sb) && !isNumber(sa) { return pass(.mul(sb, sa)) }
            if case .mul(let c1, let rest) = sb, isNumber(sa) && isNumber(c1), let prod = foldMul(sa, c1) {
                return pass(.mul(prod, rest))
            }
            if case .mul(let c1, let rest) = sa, isNumber(c1) && isNumber(sb), let prod = foldMul(c1, sb) {
                return pass(.mul(prod, rest))
            }
            if case .div(let num, let den) = sb, isNumber(sa) {
                return pass(.div(.mul(sa, num), den))
            }
            if case .div(let num, let den) = sa, isNumber(sb) {
                return pass(.div(.mul(sb, num), den))
            }
            return .mul(sa, sb)

        case .div(let a, let b):
            let sa = pass(a), sb = pass(b)
            if sa.isZero { return .rat(.zero) }
            if sb.isOne { return sa }
            if sb.isMinusOne { return pass(.neg(sa)) }
            if sa == sb { return .rat(.one) }
            if case .rat(let qa) = sa, case .rat(let qb) = sb, let q = qa.divided(by: qb) {
                return .rat(q)
            }
            if case .neg(let na) = sa, case .neg(let nb) = sb { return pass(.div(na, nb)) }
            if case .neg(let na) = sa { return pass(.neg(.div(na, sb))) }
            return .div(sa, sb)

        case .pow(let a, let b):
            let sa = pass(a), sb = pass(b)
            if sb.isZero { return .rat(.one) }
            if sb.isOne { return sa }
            if sa.isOne { return .rat(.one) }
            if sa.isZero { return .rat(.zero) }
            if case .rat(let qa) = sa, case .rat(let qb) = sb, qb.isInteger, abs(qb.num) <= 10 {
                if qb.num > 0 {
                    var acc = Rational.one
                    var ok = true
                    for _ in 0..<qb.num {
                        if let nxt = acc.multiplied(by: qa) { acc = nxt } else { ok = false; break }
                    }
                    if ok { return .rat(acc) }
                }
            }
            return .pow(sa, sb)

        case .call(let fn, let args):
            let sArgs = args.map(pass)
            if fn == "ln", sArgs.count == 1, case .sym("e") = sArgs[0] { return .rat(.one) }
            if fn == "ln", sArgs.count == 1, sArgs[0].isOne { return .rat(.zero) }
            if fn == "exp", sArgs.count == 1, sArgs[0].isZero { return .rat(.one) }
            return .call(fn, sArgs)
        }
    }

    private static func isNumber(_ e: SymExpr) -> Bool {
        switch e {
        case .rat, .real: return true
        default: return false
        }
    }

    private static func foldAdd(_ a: SymExpr, _ b: SymExpr, sign: Int) -> SymExpr? {
        switch (a, b) {
        case (.rat(let qa), .rat(let qb)):
            return (sign > 0 ? qa.added(to: qb) : qa.subtracting(qb)).map(SymExpr.rat)
        case (.real(let x), .real(let y)):
            return .real(x + Double(sign) * y)
        case (.rat(let q), .real(let y)):
            return .real(q.doubleValue + Double(sign) * y)
        case (.real(let x), .rat(let q)):
            return .real(x + Double(sign) * q.doubleValue)
        default:
            return nil
        }
    }

    private static func foldMul(_ a: SymExpr, _ b: SymExpr) -> SymExpr? {
        switch (a, b) {
        case (.rat(let qa), .rat(let qb)):
            return qa.multiplied(by: qb).map(SymExpr.rat)
        case (.real(let x), .real(let y)):
            return .real(x * y)
        case (.rat(let q), .real(let y)):
            return .real(q.doubleValue * y)
        case (.real(let x), .rat(let q)):
            return .real(x * q.doubleValue)
        default:
            return nil
        }
    }

    /// Combine simple like terms `c1 * base ± c2 * base` across flat sums.
    private static func combineAdditiveTerms(_ root: SymExpr) -> SymExpr {
        var terms: [(sign: Rational, expr: SymExpr)] = []
        func collect(_ e: SymExpr, sign: Rational) {
            switch e {
            case .add(let l, let r): collect(l, sign: sign); collect(r, sign: sign)
            case .sub(let l, let r): collect(l, sign: sign); collect(r, sign: sign.negated() ?? .one)
            case .neg(let inner): collect(inner, sign: sign.negated() ?? .one)
            default: terms.append((sign, e))
            }
        }
        collect(root, sign: .one)
        guard terms.count >= 2 else { return root }

        var order: [String] = []
        var coeffByKey: [String: (coeff: Rational, base: SymExpr)] = [:]
        var unmerged: [SymExpr] = []

        for (sign, e) in terms {
            let (coeff, base): (Rational, SymExpr) = {
                switch e {
                case .rat(let q): return (q, .rat(.one))
                case .mul(let c, let b):
                    if case .rat(let q) = c { return (q, b) }
                    return (.one, e)
                default:
                    return (.one, e)
                }
            }()
            guard let signedCoeff = sign.multiplied(by: coeff) else {
                unmerged.append(sign.num < 0 ? .neg(e) : e)
                continue
            }
            let key = base.toPlainText()
            if var cur = coeffByKey[key] {
                if let sum = cur.coeff.added(to: signedCoeff) {
                    cur.coeff = sum
                    coeffByKey[key] = cur
                } else {
                    unmerged.append(sign.num < 0 ? .neg(e) : e)
                }
            } else {
                order.append(key)
                coeffByKey[key] = (signedCoeff, base)
            }
        }

        var parts: [SymExpr] = []
        for k in order {
            guard let entry = coeffByKey[k], !entry.coeff.isZero else { continue }
            if entry.base.isOne {
                parts.append(.rat(entry.coeff))
            } else if entry.coeff.isOne {
                parts.append(entry.base)
            } else if entry.coeff.num == -1 && entry.coeff.den == 1 {
                parts.append(.neg(entry.base))
            } else if entry.coeff.num < 0, let pos = entry.coeff.negated() {
                parts.append(.neg(.mul(.rat(pos), entry.base)))
            } else {
                parts.append(.mul(.rat(entry.coeff), entry.base))
            }
        }
        parts.append(contentsOf: unmerged)
        guard !parts.isEmpty else { return .rat(.zero) }
        var acc = parts[0]
        for p in parts.dropFirst() {
            if case .neg(let inner) = p { acc = .sub(acc, inner) }
            else if case .rat(let q) = p, q.num < 0, let pos = q.negated() { acc = .sub(acc, .rat(pos)) }
            else { acc = .add(acc, p) }
        }
        return acc
    }
}

// MARK: - Symbolic Serialization (LaTeX & Plain)

extension SymExpr {
    private var precedence: Int {
        switch self {
        case .add, .sub: return 1
        case .neg: return 2
        case .mul, .div: return 3
        case .pow: return 4
        case .rat, .real, .sym, .call: return 5
        }
    }

    func toLaTeX() -> String {
        switch self {
        case .rat(let q): return q.latex
        case .real(let v): return MathFormat.scalar(v)
        case .sym(let s):
            let greek = ["pi", "alpha", "beta", "gamma", "delta", "theta", "lambda", "mu", "sigma", "omega", "Delta", "Sigma", "Omega"]
            return greek.contains(s) ? "\\\(s)" : s
        case .neg(let a):
            let inner = a.precedence < 2 ? "\\left(\(a.toLaTeX())\\right)" : a.toLaTeX()
            return "-\(inner)"
        case .add(let a, let b):
            return "\(a.toLaTeX()) + \(b.toLaTeX())"
        case .sub(let a, let b):
            let rhs = b.precedence <= 1 ? "\\left(\(b.toLaTeX())\\right)" : b.toLaTeX()
            return "\(a.toLaTeX()) - \(rhs)"
        case .mul(let a, let b):
            let lhs = a.precedence < 3 ? "\\left(\(a.toLaTeX())\\right)" : a.toLaTeX()
            let rhs = b.precedence < 3 ? "\\left(\(b.toLaTeX())\\right)" : b.toLaTeX()
            if case .rat = a {
                switch b {
                case .sym, .call, .pow: return "\(lhs)\(rhs)"
                default: break
                }
            }
            if case .sym = a, case .call = b { return "\(lhs)\(rhs)" }
            if case .sym = a, case .sym = b { return "\(lhs) \(rhs)" }
            return "\(lhs) \\cdot \(rhs)"
        case .div(let a, let b):
            return "\\frac{\(a.toLaTeX())}{\(b.toLaTeX())}"
        case .pow(let a, let b):
            let base = a.precedence <= 4 ? "\\left(\(a.toLaTeX())\\right)" : a.toLaTeX()
            if case .call(let fn, let args) = a, args.count == 1, ["sin", "cos", "tan", "sec", "csc", "cot", "sinh", "cosh"].contains(fn) {
                return "\\\(fn)^{\(b.toLaTeX())}\\left(\(args[0].toLaTeX())\\right)"
            }
            return "\(base)^{\(b.toLaTeX())}"
        case .call(let fn, let args):
            if fn == "sqrt", args.count == 1 { return "\\sqrt{\(args[0].toLaTeX())}" }
            if fn == "exp", args.count == 1 { return "e^{\(args[0].toLaTeX())}" }
            let renderedArgs = args.map { $0.toLaTeX() }.joined(separator: ", ")
            let roman: Set<String> = ["sin", "cos", "tan", "sec", "csc", "cot", "asin", "acos", "atan",
                                      "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "ln", "log"]
            if roman.contains(fn) { return "\\\(fn)\\left(\(renderedArgs)\\right)" }
            return "\\operatorname{\(fn)}\\left(\(renderedArgs)\\right)"
        }
    }

    func toPlainText() -> String {
        switch self {
        case .rat(let q): return q.text
        case .real(let v): return MathFormat.scalar(v)
        case .sym(let s): return s
        case .neg(let a): return "-(\(a.toPlainText()))"
        case .add(let a, let b): return "(\(a.toPlainText())+\(b.toPlainText()))"
        case .sub(let a, let b): return "(\(a.toPlainText())-\(b.toPlainText()))"
        case .mul(let a, let b): return "(\(a.toPlainText())*\(b.toPlainText()))"
        case .div(let a, let b): return "(\(a.toPlainText())/\(b.toPlainText()))"
        case .pow(let a, let b): return "(\(a.toPlainText())^\(b.toPlainText()))"
        case .call(let fn, let args): return "\(fn)(\(args.map { $0.toPlainText() }.joined(separator: ",")))"
        }
    }
}
