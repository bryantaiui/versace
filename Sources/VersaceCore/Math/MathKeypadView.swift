import SwiftUI

// MARK: - Subject-Switched Visual Math Keypad (No 0-9 digits; keyboard handles numbers)

struct MathKeypadView: View {
    @ObservedObject var store: MathStore
    @Binding var focusToken: Int
    var compact: Bool

    private struct KeySpec: Identifiable {
        let id = UUID()
        let label: String
        let help: String
        let action: (MathStore) -> Void

        init(_ label: String, _ help: String, _ template: MathTemplate) {
            self.label = label
            self.help = help
            self.action = { $0.insertTemplate(template) }
        }

        init(_ label: String, _ help: String, typed: String) {
            self.label = label
            self.help = help
            self.action = { $0.typeText(typed) }
        }
    }

    var body: some View {
        VStack(spacing: 5) {
            ForEach(Array(rows(for: store.subject).enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    ForEach(row) { key in
                        Button {
                            key.action(store)
                            focusToken += 1
                        } label: {
                            Text(key.label)
                                .font(.system(size: compact ? 11.5 : 12.5, weight: .medium, design: .serif))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .frame(height: compact ? 27 : 32)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.card))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help(key.help)
                    }
                }
            }
            navigationStrip
        }
    }

    private var navigationStrip: some View {
        HStack(spacing: 4) {
            navButton("arrow.left", help: "Move left (←)") { store.moveLeft() }
            navButton("arrow.right", help: "Move right (→)") { store.moveRight() }
            navButton("arrow.up", help: "Move up (↑)") { store.moveVertical(up: true) }
            navButton("arrow.down", help: "Move down (↓)") { store.moveVertical(up: false) }
            Button {
                store.jumpSlot(forward: true); focusToken += 1
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.right.to.line").font(.system(size: 10))
                    Text("Next [?]").font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity).frame(height: compact ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.13)))
            }
            .buttonStyle(.plain)
            .help("Jump to next placeholder [?] (Tab)")

            navButton("arrow.uturn.backward", help: "Undo (⌘Z)") { store.undo() }
                .disabled(!store.canUndo).opacity(store.canUndo ? 1 : 0.45)

            Button {
                store.backspace(); focusToken += 1
            } label: {
                Image(systemName: "delete.left").font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .frame(width: 40, height: compact ? 24 : 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain).help("Backspace")

            Button {
                store.clear(); focusToken += 1
            } label: {
                Text("Clear").font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Ink.red)
                    .frame(width: 44, height: compact ? 24 : 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.red.opacity(0.12)))
            }
            .buttonStyle(.plain).help("Clear canvas")
        }
    }

    private func navButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button {
            action(); focusToken += 1
        } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Ink.secondary)
                .frame(width: 30, height: compact ? 24 : 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Ink.card))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Ink.hairline, lineWidth: 0.5))
        }
        .buttonStyle(.plain).help(help)
    }

    private func rows(for subject: MathSubject) -> [[KeySpec]] {
        switch subject {
        case .basic:
            return [
                [
                    KeySpec("□/□", "Fraction (shortcut: /)", .fraction),
                    KeySpec("□²", "Square", .square),
                    KeySpec("□ⁿ", "Exponent (shortcut: ^)", .power),
                    KeySpec("□_□", "Subscript (shortcut: _)", .subscriptSlot),
                    KeySpec("√□", "Square root", .sqrt),
                    KeySpec("ⁿ√□", "n-th root", .nthRoot),
                    KeySpec("|□|", "Absolute value", .abs),
                    KeySpec("(□)", "Parentheses", .parens),
                ],
                [
                    KeySpec("ln", "Natural log", .ln),
                    KeySpec("log", "Log base 10", .log10),
                    KeySpec("log_□", "Log with custom base", .logBase),
                    KeySpec("e^□", "Exponential e^x", .expE),
                    KeySpec("π", "Pi", .symbol(latex: "\\pi", display: "π", evalToken: "pi")),
                    KeySpec("e", "Euler's number", .symbol(latex: "e", display: "e", evalToken: "e")),
                    KeySpec("∞", "Infinity", .symbol(latex: "\\infty", display: "∞", evalToken: "inf")),
                    KeySpec("!", "Factorial", typed: "!"),
                ],
                [
                    KeySpec("≤", "Less than or equal", .symbol(latex: "\\le", display: "≤", evalToken: "<=")),
                    KeySpec("≥", "Greater than or equal", .symbol(latex: "\\ge", display: "≥", evalToken: ">=")),
                    KeySpec("≠", "Not equal", .symbol(latex: "\\neq", display: "≠", evalToken: "!=")),
                    KeySpec("±", "Plus-minus", .symbol(latex: "\\pm", display: "±", evalToken: "+")),
                    KeySpec("=", "Equals / Solve", typed: "="),
                    KeySpec("x", "Variable x", typed: "x"),
                    KeySpec("y", "Variable y", typed: "y"),
                    KeySpec("t", "Variable t", typed: "t"),
                ],
            ]

        case .calculus:
            return [
                [
                    KeySpec("∫ₐᵇ", "Definite integral", .definiteIntegral),
                    KeySpec("∫", "Indefinite integral", .indefiniteIntegral),
                    KeySpec("d/dx", "Symbolic derivative", .derivative),
                    KeySpec("d/dx|ₐ", "Derivative at x = a", .derivativeAt),
                    KeySpec("∂/∂x", "Partial derivative", .partial),
                    KeySpec("lim", "Two-sided limit", .limit(.twoSided)),
                    KeySpec("lim⁺", "Right-hand limit", .limit(.right)),
                ],
                [
                    KeySpec("∑", "Summation", .bigOp(.sum)),
                    KeySpec("∏", "Product", .bigOp(.prod)),
                    KeySpec("□/□", "Fraction (/)", .fraction),
                    KeySpec("□ⁿ", "Exponent (^)", .power),
                    KeySpec("√□", "Square root", .sqrt),
                    KeySpec("e^□", "e^x", .expE),
                    KeySpec("ln", "Natural log", .ln),
                    KeySpec("∞", "Infinity", .symbol(latex: "\\infty", display: "∞", evalToken: "inf")),
                ],
                [
                    KeySpec("sin", "Sine", .funcCall(name: "sin", latex: "\\sin")),
                    KeySpec("cos", "Cosine", .funcCall(name: "cos", latex: "\\cos")),
                    KeySpec("tan", "Tangent", .funcCall(name: "tan", latex: "\\tan")),
                    KeySpec("asin", "Inverse sine", .funcCall(name: "asin", latex: "\\arcsin")),
                    KeySpec("acos", "Inverse cosine", .funcCall(name: "acos", latex: "\\arccos")),
                    KeySpec("atan", "Inverse tangent", .funcCall(name: "atan", latex: "\\arctan")),
                    KeySpec("sinh", "Hyperbolic sine", .funcCall(name: "sinh", latex: "\\sinh")),
                    KeySpec("cosh", "Hyperbolic cosine", .funcCall(name: "cosh", latex: "\\cosh")),
                ],
            ]

        case .linear:
            return [
                [
                    KeySpec("[2×2]", "2×2 Matrix", .matrix(rows: 2, cols: 2)),
                    KeySpec("[3×3]", "3×3 Matrix", .matrix(rows: 3, cols: 3)),
                    KeySpec("[2×3]", "2×3 Matrix", .matrix(rows: 2, cols: 3)),
                    KeySpec("[3×4]", "3×4 Augmented Matrix", .matrix(rows: 3, cols: 4)),
                    KeySpec("[u₁,u₂,u₃]", "3D Row Vector", .vector(length: 3)),
                    KeySpec("□ᵀ", "Transpose", .transpose),
                    KeySpec("□⁻¹", "Inverse power", .inversePower),
                    KeySpec("□ⁿ", "Matrix power", .power),
                ],
                [
                    KeySpec("det", "Determinant", .funcCall(name: "det", latex: "\\det")),
                    KeySpec("inv", "Exact matrix inverse", .funcCall(name: "inv", latex: "\\operatorname{inv}")),
                    KeySpec("rref", "Reduced row echelon form", .funcCall(name: "rref", latex: "\\operatorname{rref}")),
                    KeySpec("rank", "Matrix rank", .funcCall(name: "rank", latex: "\\operatorname{rank}")),
                    KeySpec("tr", "Matrix trace", .funcCall(name: "tr", latex: "\\operatorname{tr}")),
                    KeySpec("eig", "Real eigenvalues (2×2 / 3×3)", .funcCall(name: "eig", latex: "\\operatorname{eig}")),
                    KeySpec("·", "Multiply / dot", .symbol(latex: "\\cdot", display: "·", evalToken: "*")),
                    KeySpec("‖□‖", "Vector norm", .norm),
                ],
                [
                    KeySpec("□/□", "Fraction (/)", .fraction),
                    KeySpec("λ", "Lambda", .symbol(latex: "\\lambda", display: "λ", evalToken: "lambda")),
                    KeySpec("θ", "Theta", .symbol(latex: "\\theta", display: "θ", evalToken: "theta")),
                    KeySpec("α", "Alpha", .symbol(latex: "\\alpha", display: "α", evalToken: "alpha")),
                    KeySpec("β", "Beta", .symbol(latex: "\\beta", display: "β", evalToken: "beta")),
                    KeySpec("γ", "Gamma", .symbol(latex: "\\gamma", display: "γ", evalToken: "gamma")),
                    KeySpec("Δ", "Delta", .symbol(latex: "\\Delta", display: "Δ", evalToken: "Delta")),
                    KeySpec("=", "Equals", typed: "="),
                ],
            ]
        }
    }
}
