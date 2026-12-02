import AppKit
import SwiftUI

// MARK: - LaTeX AST for native zero-WebKit rendering

indirect enum MathNode: Equatable {
    case row([MathNode])
    case text(String, italic: Bool)
    case op(String)
    case fraction(MathNode, MathNode)
    case sqrt(index: MathNode?, body: MathNode)
    case script(base: MathNode, sup: MathNode?, sub: MathNode?)
    case bigOp(symbol: String, sub: MathNode?, sup: MathNode?)
    case matrix(kind: MatrixBracketKind, rows: [[MathNode]])
    case delimited(left: String, right: String, body: MathNode)
    case lines([MathNode])
}

enum MatrixBracketKind: String, Equatable {
    case square, round, bars, curly, plain
}

enum LaTeXParser {
    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
        "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "rho": "ρ", "sigma": "σ",
        "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
        "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "pi": "π", "infty": "∞", "partial": "∂", "nabla": "∇", "square": "□",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒",
        "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "pm": "±", "mp": "∓", "cdot": "·", "times": "×", "div": "÷",
        "forall": "∀", "exists": "∃", "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆",
        "cup": "∪", "cap": "∩", "land": "∧", "lor": "∨", "neg": "¬",
        "ldots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱",
        ",": " ", ";": "  ", "quad": "   ", "qquad": "     ",
    ]

    private static let romanFuncs: Set<String> = [
        "sin", "cos", "tan", "csc", "sec", "cot", "asin", "acos", "atan",
        "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "ln", "log", "exp", "det", "min", "max",
        "sec", "csc", "cot",
    ]

    static func parse(_ latex: String) -> MathNode {
        let lines = splitTopLevelLines(latex)
        if lines.count > 1 {
            return .lines(lines.map { parseSingle($0) })
        }
        return parseSingle(latex)
    }

    private static func splitTopLevelLines(_ s: String) -> [String] {
        // Split on `\\` only outside `\begin{...}...\end{...}`
        var out: [String] = []
        var cur = ""
        var envDepth = 0
        var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("\\begin{") { envDepth += 1 }
            else if s[i...].hasPrefix("\\end{") { envDepth = max(0, envDepth - 1) }
            if envDepth == 0 && s[i...].hasPrefix("\\\\") {
                out.append(cur)
                cur = ""
                i = s.index(i, offsetBy: 2)
                continue
            }
            cur.append(s[i])
            i = s.index(after: i)
        }
        if !cur.isEmpty || out.isEmpty { out.append(cur) }
        return out
    }

    private static func parseSingle(_ s: String) -> MathNode {
        var idx = s.startIndex
        return parseSequence(s, idx: &idx, stopAt: nil)
    }

    private static func parseSequence(_ s: String, idx: inout String.Index, stopAt: Character?) -> MathNode {
        var nodes: [MathNode] = []
        while idx < s.endIndex {
            let c = s[idx]
            if let stopAt, c == stopAt {
                idx = s.index(after: idx)
                break
            }
            if c.isWhitespace {
                idx = s.index(after: idx)
                continue
            }
            // Check `\right` delimiter termination
            if s[idx...].hasPrefix("\\right") { break }

            var atom = parseAtom(s, idx: &idx)
            // Attach optional `_sub` and `^sup` in either order
            var sub: MathNode?
            var sup: MathNode?
            for _ in 0..<2 {
                skipSpaces(s, idx: &idx)
                guard idx < s.endIndex else { break }
                if s[idx] == "_" && sub == nil {
                    idx = s.index(after: idx)
                    sub = parseScriptArg(s, idx: &idx)
                } else if s[idx] == "^" && sup == nil {
                    idx = s.index(after: idx)
                    sup = parseScriptArg(s, idx: &idx)
                } else { break }
            }
            if sub != nil || sup != nil {
                if case .bigOp(let sym, nil, nil) = atom {
                    atom = .bigOp(symbol: sym, sub: sub, sup: sup)
                } else {
                    atom = .script(base: atom, sup: sup, sub: sub)
                }
            }
            nodes.append(atom)
        }
        return nodes.count == 1 ? nodes[0] : .row(nodes)
    }

    private static func parseAtom(_ s: String, idx: inout String.Index) -> MathNode {
        let c = s[idx]
        if c == "{" {
            idx = s.index(after: idx)
            return parseSequence(s, idx: &idx, stopAt: "}")
        }
        if c == "\\" {
            return parseCommand(s, idx: &idx)
        }
        if c.isNumber {
            var end = idx
            while end < s.endIndex && (s[end].isNumber || s[end] == ".") { end = s.index(after: end) }
            let val = String(s[idx..<end])
            idx = end
            return .text(val, italic: false)
        }
        if c.isLetter {
            idx = s.index(after: idx)
            return .text(String(c), italic: true)
        }
        if "+-=<>!|,.;:()[]".contains(c) {
            idx = s.index(after: idx)
            let mapped = c == "-" ? "−" : String(c)
            return "+-=<>±·×".contains(c) ? .op(" \(mapped) ") : .text(mapped, italic: false)
        }
        idx = s.index(after: idx)
        return .text(String(c), italic: false)
    }

    private static func parseScriptArg(_ s: String, idx: inout String.Index) -> MathNode {
        skipSpaces(s, idx: &idx)
        guard idx < s.endIndex else { return .text("", italic: false) }
        if s[idx] == "{" {
            idx = s.index(after: idx)
            return parseSequence(s, idx: &idx, stopAt: "}")
        }
        return parseAtom(s, idx: &idx)
    }

    private static func parseCommand(_ s: String, idx: inout String.Index) -> MathNode {
        idx = s.index(after: idx) // skip '\'
        guard idx < s.endIndex else { return .text("\\", italic: false) }

        let cmd: String
        if !s[idx].isLetter {
            cmd = String(s[idx])
            idx = s.index(after: idx)
        } else {
            var end = idx
            while end < s.endIndex && s[end].isLetter { end = s.index(after: end) }
            cmd = String(s[idx..<end])
            idx = end
        }

        switch cmd {
        case "frac", "dfrac", "tfrac":
            let num = parseScriptArg(s, idx: &idx)
            let den = parseScriptArg(s, idx: &idx)
            return .fraction(num, den)

        case "sqrt":
            skipSpaces(s, idx: &idx)
            var rootIdx: MathNode? = nil
            if idx < s.endIndex && s[idx] == "[" {
                idx = s.index(after: idx)
                rootIdx = parseSequence(s, idx: &idx, stopAt: "]")
            }
            let body = parseScriptArg(s, idx: &idx)
            return .sqrt(index: rootIdx, body: body)

        case "int": return .bigOp(symbol: "∫", sub: nil, sup: nil)
        case "iint": return .bigOp(symbol: "∬", sub: nil, sup: nil)
        case "sum": return .bigOp(symbol: "∑", sub: nil, sup: nil)
        case "prod": return .bigOp(symbol: "∏", sub: nil, sup: nil)
        case "lim": return .bigOp(symbol: "lim", sub: nil, sup: nil)

        case "operatorname", "text", "mathrm":
            let arg = readRawBrace(s, idx: &idx) ?? ""
            return .text(arg, italic: false)

        case "left":
            skipSpaces(s, idx: &idx)
            let leftDelim = readDelimiter(s, idx: &idx)
            let body = parseSequence(s, idx: &idx, stopAt: nil)
            var rightDelim = ""
            if s[idx...].hasPrefix("\\right") {
                idx = s.index(idx, offsetBy: 6)
                skipSpaces(s, idx: &idx)
                rightDelim = readDelimiter(s, idx: &idx)
            }
            return .delimited(left: leftDelim, right: rightDelim, body: body)

        case "begin":
            let env = readRawBrace(s, idx: &idx) ?? "bmatrix"
            let endTag = "\\end{\(env)}"
            let body: String
            if let r = s[idx...].range(of: endTag) {
                body = String(s[idx..<r.lowerBound])
                idx = r.upperBound
            } else {
                body = String(s[idx...])
                idx = s.endIndex
            }
            let rows = body.components(separatedBy: "\\\\").map { rowStr in
                rowStr.components(separatedBy: "&").map { parseSingle($0) }
            }
            let kind: MatrixBracketKind = switch env {
            case "pmatrix": .round
            case "vmatrix": .bars
            case "Bmatrix": .curly
            case "matrix": .plain
            default: .square
            }
            return .matrix(kind: kind, rows: rows)

        default:
            if romanFuncs.contains(cmd) { return .text(cmd + " ", italic: false) }
            if let sym = symbols[cmd] {
                let spacedOps = ["→", "←", "↔", "⇒", "≤", "≥", "≠", "≈", "≡", "±", "∓", "·", "×", "÷"]
                return spacedOps.contains(sym) ? .op(" \(sym) ") : .text(sym, italic: false)
            }
            return .text(cmd, italic: false)
        }
    }

    private static func readDelimiter(_ s: String, idx: inout String.Index) -> String {
        guard idx < s.endIndex else { return "" }
        if s[idx] == "\\" {
            idx = s.index(after: idx)
            guard idx < s.endIndex else { return "" }
            let ch = s[idx]; idx = s.index(after: idx)
            return ch == "{" || ch == "}" || ch == "|" ? String(ch) : ""
        }
        let ch = s[idx]; idx = s.index(after: idx)
        return ch == "." ? "" : String(ch)
    }

    private static func readRawBrace(_ s: String, idx: inout String.Index) -> String? {
        skipSpaces(s, idx: &idx)
        guard idx < s.endIndex && s[idx] == "{" else { return nil }
        idx = s.index(after: idx)
        let start = idx
        var depth = 1
        while idx < s.endIndex && depth > 0 {
            if s[idx] == "{" { depth += 1 }
            else if s[idx] == "}" {
                depth -= 1
                if depth == 0 {
                    let text = String(s[start..<idx])
                    idx = s.index(after: idx)
                    return text
                }
            }
            idx = s.index(after: idx)
        }
        return String(s[start..<idx])
    }

    private static func skipSpaces(_ s: String, idx: inout String.Index) {
        while idx < s.endIndex && s[idx].isWhitespace { idx = s.index(after: idx) }
    }
}

// MARK: - SwiftUI Native Math View + PNG Export

struct MathPreviewView: View {
    let latex: String
    var baseSize: CGFloat = 19

    var body: some View {
        let ast = LaTeXParser.parse(latex)
        MathNodeView(node: ast, size: baseSize)
            .foregroundStyle(Ink.primary)
    }

    @MainActor
    static func renderPNG(latex: String) -> Data? {
        let view = MathPreviewView(latex: latex, baseSize: 24)
            .padding(18)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

private struct MathNodeView: View {
    let node: MathNode
    let size: CGFloat

    var body: some View {
        switch node {
        case .row(let items):
            HStack(alignment: .center, spacing: 1) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, child in
                    MathNodeView(node: child, size: size)
                }
            }

        case .text(let s, let italic):
            let font = Font.system(size: size, weight: .regular, design: .serif)
            Text(s).font(italic ? font.italic() : font).fixedSize()

        case .op(let s):
            Text(s).font(.system(size: size, design: .serif)).fixedSize()

        case .fraction(let num, let den):
            VStack(spacing: max(1.5, size * 0.1)) {
                MathNodeView(node: num, size: max(11, size * 0.82))
                    .padding(.horizontal, 3)
                Rectangle()
                    .fill(Color.primary.opacity(0.75))
                    .frame(height: max(1, size * 0.06))
                MathNodeView(node: den, size: max(11, size * 0.82))
                    .padding(.horizontal, 3)
            }
            .fixedSize()
            .padding(.horizontal, 2)

        case .sqrt(let index, let body):
            HStack(alignment: .center, spacing: 0) {
                if let index {
                    MathNodeView(node: index, size: max(9, size * 0.52))
                        .offset(x: 3, y: -size * 0.32)
                }
                Text("√")
                    .font(.system(size: size * 1.15, weight: .light, design: .serif))
                VStack(spacing: 1) {
                    Rectangle().fill(Color.primary.opacity(0.75)).frame(height: max(1, size * 0.06))
                    MathNodeView(node: body, size: size * 0.94).padding(.horizontal, 2)
                }
            }
            .fixedSize()

        case .script(let base, let sup, let sub):
            HStack(alignment: .center, spacing: 0.5) {
                MathNodeView(node: base, size: size)
                VStack(alignment: .leading, spacing: 1) {
                    if let sup {
                        MathNodeView(node: sup, size: max(10, size * 0.65))
                            .offset(y: -size * 0.14)
                    }
                    if let sub {
                        MathNodeView(node: sub, size: max(10, size * 0.65))
                            .offset(y: size * 0.14)
                    }
                }
            }
            .fixedSize()

        case .bigOp(let symbol, let sub, let sup):
            if symbol == "lim" {
                VStack(spacing: 1) {
                    Text("lim").font(.system(size: size * 0.95, design: .serif))
                    if let sub {
                        MathNodeView(node: sub, size: max(9.5, size * 0.58))
                    }
                }
                .fixedSize().padding(.trailing, 3)
            } else {
                HStack(alignment: .center, spacing: 2) {
                    Text(symbol).font(.system(size: size * 1.45, weight: .light, design: .serif))
                    if sup != nil || sub != nil {
                        VStack(alignment: .leading, spacing: 1) {
                            if let sup { MathNodeView(node: sup, size: max(9.5, size * 0.58)) }
                            if let sub { MathNodeView(node: sub, size: max(9.5, size * 0.58)) }
                        }
                    }
                }
                .fixedSize().padding(.trailing, 2)
            }

        case .delimited(let left, let right, let body):
            HStack(alignment: .center, spacing: 2) {
                if !left.isEmpty {
                    Text(left).font(.system(size: size * 1.15, weight: .light, design: .serif))
                }
                MathNodeView(node: body, size: size)
                if !right.isEmpty {
                    Text(right).font(.system(size: size * 1.15, weight: .light, design: .serif))
                }
            }
            .fixedSize()

        case .matrix(let kind, let rows):
            let grid = VStack(spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 10) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            MathNodeView(node: cell, size: max(12, size * 0.86))
                                .frame(minWidth: 16)
                        }
                    }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)

            HStack(spacing: 0) {
                if kind != .plain { MatrixBracket(kind: kind, left: true) }
                grid
                if kind != .plain { MatrixBracket(kind: kind, left: false) }
            }
            .fixedSize()

        case .lines(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, line in
                    MathNodeView(node: line, size: size)
                }
            }
        }
    }
}

private struct MatrixBracket: View {
    let kind: MatrixBracketKind
    let left: Bool

    var body: some View {
        switch kind {
        case .bars:
            Rectangle().fill(Color.primary.opacity(0.75)).frame(width: 1.5)
        case .square:
            GeometryReader { g in
                Path { p in
                    let w = g.size.width, h = g.size.height
                    if left {
                        p.move(to: CGPoint(x: w, y: 0))
                        p.addLine(to: CGPoint(x: 1, y: 0))
                        p.addLine(to: CGPoint(x: 1, y: h))
                        p.addLine(to: CGPoint(x: w, y: h))
                    } else {
                        p.move(to: CGPoint(x: 0, y: 0))
                        p.addLine(to: CGPoint(x: w - 1, y: 0))
                        p.addLine(to: CGPoint(x: w - 1, y: h))
                        p.addLine(to: CGPoint(x: 0, y: h))
                    }
                }
                .stroke(Color.primary.opacity(0.8), lineWidth: 1.4)
            }
            .frame(width: 5)
        case .round, .curly:
            Text(left ? (kind == .round ? "(" : "{") : (kind == .round ? ")" : "}"))
                .font(.system(size: 26, weight: .ultraLight, design: .serif))
        case .plain:
            EmptyView()
        }
    }
}
