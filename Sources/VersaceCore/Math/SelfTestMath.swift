import Foundation

extension SelfTest {
    static let mathTests: [(String, () -> Void)] = [
        ("testMathShorthandToLaTeX", testMathShorthandToLaTeX),
        ("testMathUnicodeConversion", testMathUnicodeConversion),
        ("testMathDocumentSlotsAndFractionWrap", testMathDocumentSlotsAndFractionWrap),
        ("testMathDocumentNavigationAndMatrixResize", testMathDocumentNavigationAndMatrixResize),
        ("testMathSelectionAndWrappedCopy", testMathSelectionAndWrappedCopy),
        ("testSymbolicDifferentiation", testSymbolicDifferentiation),
        ("testExactRationalMatricesAndEigenvalues", testExactRationalMatricesAndEigenvalues),
        ("testMathAngleModeAndLogBase", testMathAngleModeAndLogBase),
        ("testMathScalarAndCalculusEval", testMathScalarAndCalculusEval),
        ("testLaTeXParserAST", testLaTeXParserAST),
        ("testMathStoreHistoryAndSync", testMathStoreHistoryAndSync),
    ]

    private static func testMathShorthandToLaTeX() {
        check(MathShorthand.toLaTeX("(a+b)/(c+d)") == "\\frac{a+b}{c+d}", "fraction conversion")
        check(MathShorthand.toLaTeX("int_0^1 x^2 dx") == "\\int_{0}^{1} x^2 dx", "inline integral conversion")
        check(MathShorthand.toLaTeX("int(x^2, x, 0, 1)") == "\\int_{0}^{1} x^2 \\, dx", "function integral conversion")
        check(MathShorthand.toLaTeX("sum_(i=1)^n i^2") == "\\sum_{i=1}^{n} i^2", "inline sum conversion")
        check(MathShorthand.toLaTeX("lim_(x->0) sin(x)/x") == "\\lim_{x \\to 0} \\frac{\\sin(x)}{x}", "limit conversion")
        check(MathShorthand.toLaTeX("[[1, 2], [3, 4]]") == "\\begin{bmatrix} 1 & 2 \\\\ 3 & 4 \\end{bmatrix}", "matrix conversion")
        check(MathShorthand.toLaTeX("sqrt(x^2 + alpha^2)") == "\\sqrt{x^2 + \\alpha^2}", "sqrt + Greek conversion")
    }

    private static func testMathUnicodeConversion() {
        let u = MathUnicode.fromLaTeX("\\int_{0}^{1} x^2 \\, dx")
        check(u.contains("∫") && u.contains("²"), "Unicode integral & superscript: got \(u)")
        let u2 = MathUnicode.fromLaTeX("\\lim_{x \\to \\infty} \\frac{1}{x}")
        check(u2.contains("→") && u2.contains("∞"), "Unicode arrow & infinity: got \(u2)")
    }

    private static func testMathDocumentSlotsAndFractionWrap() {
        var doc = MathDocument()
        doc.insertTyped("2x/3")
        check(doc.toLaTeX() == "\\frac{2x}{3}", "/ wraps preceding token into numerator and enters denominator: \(doc.toLaTeX())")
        check(doc.toEvalString() == "((2x)/(3))", "eval string for fraction: \(doc.toEvalString())")

        // Backspace in empty denominator unwraps back to 2x
        doc.deleteBackward() // deletes '3'
        check(doc.toLaTeX() == "\\frac{2x}{\\square}", "empty denominator shows [?]")
        doc.deleteBackward() // unwraps fraction
        check(doc.toLaTeX() == "2x", "backspace on empty denominator unwraps numerator: \(doc.toLaTeX())")
    }

    private static func testMathDocumentNavigationAndMatrixResize() {
        var doc = MathDocument()
        doc.insertTemplate(.fraction)
        let frac = doc.root.items[0]
        guard case .fraction(let num, let den) = frac.kind else { check(false, "expected fraction"); return }
        check(doc.cursor.slotID == num.id, "starts inside numerator")
        doc.insertTyped("a")
        doc.moveVertical(up: false)
        check(doc.cursor.slotID == den.id, "down arrow jumps numerator -> denominator")
        doc.insertTyped("b")
        doc.moveVertical(up: true)
        check(doc.cursor.slotID == num.id, "up arrow jumps denominator -> numerator")

        var mdoc = MathDocument()
        mdoc.insertTemplate(.matrix(rows: 2, cols: 2))
        guard let mid = mdoc.activeMatrixID() else { check(false, "expected active matrix ID"); return }
        mdoc.mutateMatrix(atomID: mid, addRow: true)
        mdoc.mutateMatrix(atomID: mid, addCol: true)
        if case .matrix(let rows) = mdoc.root.items[0].kind {
            check(rows.count == 3 && rows[0].count == 3, "matrix resized to 3x3")
        } else { check(false, "expected matrix") }
    }

    private static func testMathSelectionAndWrappedCopy() {
        let store = MathStore()
        store.clear()
        store.typeText("x+1")
        check(store.textToCopy(format: .wrappedBlock) == "$$\nx+1\n$$", "full wrapped $$...$$ copy")
        check(store.textToCopy(format: .wrappedInline) == "$x+1$", "inline $...$ copy")

        store.moveLeft() // before '1'
        store.extendSelection(forward: true) // select '1'
        check(store.textToCopy(format: .wrappedBlock) == "$$\n1\n$$", "partial selection copies only selected sub-expression")
        store.clearSelection()
        check(store.textToCopy(format: .wrappedBlock) == "$$\nx+1\n$$", "clearing selection restores full copy")
    }

    private static func testSymbolicDifferentiation() {
        do {
            let v1 = try MathEvaluator.evaluate("symderiv(x^3 + sin(2*x), x)")
            guard case .symbolic(let s1) = v1 else { check(false, "expected symbolic result"); return }
            let tex = s1.toLaTeX()
            check(tex.contains("3x^{2}") && tex.contains("\\cos") && tex.contains("2"), "d/dx(x^3 + sin(2x)) = \(tex)")

            let v2 = try MathEvaluator.evaluate("symderiv(ln(x) + exp(3*x), x)")
            guard case .symbolic(let s2) = v2 else { check(false, "expected symbolic result"); return }
            let tex2 = s2.toLaTeX()
            check(tex2.contains("\\frac{1}{x}") && tex2.contains("3e^{3x}"), "d/dx(ln x + e^(3x)) = \(tex2)")
        } catch {
            check(false, "symbolic differentiation failed: \(error.localizedDescription)")
        }
    }

    private static func testExactRationalMatricesAndEigenvalues() {
        do {
            let det = try MathEvaluator.evaluate("det([[1, 2], [3, 4]])")
            check(det.asRational == Rational(-2, 1), "2x2 exact det = -2")

            let inv = try MathEvaluator.evaluate("inv([[1, 2], [3, 4]])")
            check(inv.asRationalMatrix == [
                [Rational(-2, 1), Rational(1, 1)],
                [Rational(3, 2), Rational(-1, 2)],
            ], "exact rational matrix inverse")
            check(MathFormat.latex(inv, preferFractions: true).contains("\\frac{3}{2}"), "exact LaTeX fraction in matrix")

            let rref = try MathEvaluator.evaluate("rref([[1, 2, 3], [4, 5, 6]])")
            check(rref.asRationalMatrix == [
                [Rational(1, 1), Rational(0, 1), Rational(-1, 1)],
                [Rational(0, 1), Rational(1, 1), Rational(2, 1)],
            ], "exact rref")

            let eig = try MathEvaluator.evaluate("eig([[4, 1], [2, 3]])")
            guard let vals = eig.asMatrix?.first, vals.count == 2 else { check(false, "expected 2 eigenvalues"); return }
            check(abs(vals[0] - 5) < 1e-9 && abs(vals[1] - 2) < 1e-9, "eigenvalues of [[4,1],[2,3]] = 5, 2")

            let eig3 = try MathEvaluator.evaluate("eig([[2, 0, 0], [0, 3, 0], [0, 0, -1]])")
            guard let vals3 = eig3.asMatrix?.first, vals3.count == 3 else { check(false, "expected 3 eigenvalues"); return }
            check(abs(vals3[0] - 3) < 1e-6 && abs(vals3[1] - 2) < 1e-6 && abs(vals3[2] - (-1)) < 1e-6, "3x3 eigenvalues")
        } catch {
            check(false, "unexpected matrix error: \(error.localizedDescription)")
        }
    }

    private static func testMathAngleModeAndLogBase() {
        do {
            let degSin = try MathEvaluator.evaluate("sin(30)", angleMode: .degrees)
            check(abs((degSin.asScalar ?? 0) - 0.5) < 1e-9, "sin(30 deg) = 0.5")

            let radSin = try MathEvaluator.evaluate("sin(pi/6)", angleMode: .radians)
            check(abs((radSin.asScalar ?? 0) - 0.5) < 1e-9, "sin(pi/6 rad) = 0.5")

            let lb = try MathEvaluator.evaluate("logb(2, 8)")
            check(lb.asRational == Rational(3, 1), "log_2(8) = 3")
        } catch {
            check(false, "angle/logb failed: \(error.localizedDescription)")
        }
    }

    private static func testMathScalarAndCalculusEval() {
        do {
            let v1 = try MathEvaluator.evaluate("x = 3; 2x^2 + 1")
            check(abs((v1.asScalar ?? 0) - 19.0) < 1e-9, "variables + implicit mul")

            let v2 = try MathEvaluator.evaluate("int_0^1 x^2 dx")
            check(abs((v2.asScalar ?? 0) - (1.0 / 3.0)) < 1e-6, "definite integral int_0^1 x^2 dx")
            check(MathFormat.rationalHint(1.0 / 3.0) == "1/3", "rational fraction hint 1/3")

            let v3 = try MathEvaluator.evaluate("deriv(x^3, x, 2)")
            check(abs((v3.asScalar ?? 0) - 12.0) < 1e-6, "numerical derivative d/dx(x^3)|2 = 12")

            let v4 = try MathEvaluator.evaluate("sum_(i=1)^10 i")
            check(abs((v4.asScalar ?? 0) - 55.0) < 1e-9, "summation 1..10 = 55")

            let v5 = try MathEvaluator.evaluate("lim_(x->0) sin(x)/x")
            check(abs((v5.asScalar ?? 0) - 1.0) < 1e-6, "limit sin(x)/x -> 1")
        } catch {
            check(false, "unexpected eval error: \(error.localizedDescription)")
        }
    }

    private static func testLaTeXParserAST() {
        let ast1 = LaTeXParser.parse("\\frac{x+1}{y}")
        if case .fraction = ast1 {} else { check(false, "expected fraction node") }

        let ast2 = LaTeXParser.parse("\\begin{bmatrix} 1 & 2 \\\\ 3 & 4 \\end{bmatrix}")
        if case .matrix(let kind, let rows) = ast2 {
            check(kind == .square && rows.count == 2 && rows[0].count == 2, "2x2 bmatrix AST")
        } else { check(false, "expected matrix node") }
    }

    private static func testMathStoreHistoryAndSync() {
        let key = "math.history"
        let oldH = UserDefaults.standard.data(forKey: key)
        defer {
            if let oldH { UserDefaults.standard.set(oldH, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }

        let s = MathStore()
        s.clearHistory()
        s.clear()
        s.insertTemplate(.funcCall(name: "det", latex: "\\det"))
        s.insertTemplate(.matrix(rows: 2, cols: 2))
        if case .matrix(let rows) = s.document.slot(withID: s.document.root.items[0].kind.childSlots[0].id)?.items[0].kind {
            s.focusSlot(rows[0][0].id); s.typeText("2")
            s.focusSlot(rows[0][1].id); s.typeText("1")
            s.focusSlot(rows[1][0].id); s.typeText("1")
            s.focusSlot(rows[1][1].id); s.typeText("2")
        }
        check(s.latexOutput.contains("\\det") && s.evalText == "3", "visual det([[2,1],[1,2]]) = 3 (got \(s.evalText ?? "nil"))")
        s.saveToHistory()
        check(s.history.count == 1, "saved to history")
    }
}
