import Foundation

// MARK: - Editable Math Tree (Mathway-style [?] slot model)

enum LimitDirection: String, Codable, Equatable {
    case twoSided = ""
    case right = "+"
    case left = "-"
}

enum BigOpKind: String, Codable, Equatable {
    case sum, prod
    var latex: String { self == .sum ? "\\sum" : "\\prod" }
    var funcName: String { self == .sum ? "sum" : "prod" }
}

struct MathSlot: Identifiable, Codable, Equatable {
    var id = UUID()
    var items: [MathAtom] = []

    init(id: UUID = UUID(), items: [MathAtom] = []) {
        self.id = id
        self.items = items
    }

    static func text(_ s: String) -> MathSlot {
        MathSlot(items: s.map { MathAtom(.char(String($0))) })
    }
}

struct MathAtom: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: Kind

    init(id: UUID = UUID(), _ kind: Kind) {
        self.id = id
        self.kind = kind
    }

    indirect enum Kind: Codable, Equatable {
        case char(String)
        case symbol(latex: String, display: String, evalToken: String)
        case fraction(num: MathSlot, den: MathSlot)
        case power(exp: MathSlot)
        case sub(sub: MathSlot)
        case sqrt(body: MathSlot)
        case nthRoot(index: MathSlot, body: MathSlot)
        case abs(body: MathSlot)
        case parens(body: MathSlot)
        case funcCall(name: String, latexName: String, arg: MathSlot)
        case logBase(base: MathSlot, arg: MathSlot)
        case integral(lower: MathSlot?, upper: MathSlot?, body: MathSlot, diffVar: MathSlot)
        case derivative(varSlot: MathSlot, body: MathSlot, at: MathSlot?)
        case partial(varSlot: MathSlot, body: MathSlot)
        case limit(varSlot: MathSlot, target: MathSlot, direction: LimitDirection, body: MathSlot)
        case bigOp(kind: BigOpKind, varSlot: MathSlot, from: MathSlot, to: MathSlot, body: MathSlot)
        case matrix(rows: [[MathSlot]])

        var childSlots: [MathSlot] {
            switch self {
            case .char, .symbol: return []
            case .fraction(let n, let d): return [n, d]
            case .power(let e): return [e]
            case .sub(let s): return [s]
            case .sqrt(let b): return [b]
            case .nthRoot(let i, let b): return [i, b]
            case .abs(let b), .parens(let b): return [b]
            case .funcCall(_, _, let a): return [a]
            case .logBase(let b, let a): return [b, a]
            case .integral(let l, let u, let b, let v): return [l, u, b, v].compactMap { $0 }
            case .derivative(let v, let b, let at): return [v, b, at].compactMap { $0 }
            case .partial(let v, let b): return [v, b]
            case .limit(let v, let t, _, let b): return [v, t, b]
            case .bigOp(_, let v, let f, let t, let b): return [v, f, t, b]
            case .matrix(let rows): return rows.flatMap { $0 }
            }
        }
    }
}

struct MathCursor: Codable, Equatable {
    var slotID: UUID
    var index: Int
}

struct MathSelection: Equatable {
    var slotID: UUID
    var range: Range<Int>
}

// MARK: - Templates

enum MathTemplate {
    case fraction
    case square
    case power
    case subscriptSlot
    case sqrt
    case nthRoot
    case abs
    case parens
    case expE
    case ln
    case log10
    case logBase
    case funcCall(name: String, latex: String)
    case definiteIntegral
    case indefiniteIntegral
    case derivative
    case derivativeAt
    case partial
    case limit(LimitDirection)
    case bigOp(BigOpKind)
    case matrix(rows: Int, cols: Int)
    case vector(length: Int)
    case transpose
    case inversePower
    case norm
    case symbol(latex: String, display: String, evalToken: String)
}

// MARK: - Editable Document + Navigation + Serializers

struct MathDocument: Codable, Equatable {
    var root: MathSlot
    var cursor: MathCursor

    init() {
        let r = MathSlot()
        self.root = r
        self.cursor = MathCursor(slotID: r.id, index: 0)
    }

    init(root: MathSlot, cursor: MathCursor? = nil) {
        self.root = root
        self.cursor = cursor ?? MathCursor(slotID: root.id, index: root.items.count)
    }

    static func sampleIntegral() -> MathDocument {
        let lower = MathSlot.text("0")
        let upper = MathSlot.text("1")
        let body = MathSlot(items: [
            MathAtom(.char("x")),
            MathAtom(.power(exp: MathSlot.text("2"))),
        ])
        let dv = MathSlot.text("x")
        let atom = MathAtom(.integral(lower: lower, upper: upper, body: body, diffVar: dv))
        let root = MathSlot(items: [atom])
        return MathDocument(root: root, cursor: MathCursor(slotID: body.id, index: body.items.count))
    }

    // MARK: Slot Lookup & Mutation

    func slot(withID id: UUID) -> MathSlot? {
        findSlot(id, in: root)
    }

    private func findSlot(_ id: UUID, in s: MathSlot) -> MathSlot? {
        if s.id == id { return s }
        for atom in s.items {
            for child in atom.kind.childSlots {
                if let hit = findSlot(id, in: child) { return hit }
            }
        }
        return nil
    }

    func allSlots() -> [MathSlot] {
        var out: [MathSlot] = []
        func walk(_ s: MathSlot) {
            out.append(s)
            for atom in s.items {
                for child in atom.kind.childSlots { walk(child) }
            }
        }
        walk(root)
        return out
    }

    private struct ParentLocation {
        let parentSlotID: UUID
        let atomIndex: Int
        let atom: MathAtom
        let childIndex: Int
    }

    private func parentOf(_ targetID: UUID) -> ParentLocation? {
        func walk(_ s: MathSlot) -> ParentLocation? {
            for (idx, atom) in s.items.enumerated() {
                let children = atom.kind.childSlots
                for (cIdx, child) in children.enumerated() {
                    if child.id == targetID {
                        return ParentLocation(parentSlotID: s.id, atomIndex: idx, atom: atom, childIndex: cIdx)
                    }
                    if let hit = walk(child) { return hit }
                }
            }
            return nil
        }
        return walk(root)
    }

    @discardableResult
    mutating func updateSlot(_ id: UUID, _ mutate: (inout MathSlot) -> Void) -> Bool {
        func walk(_ s: inout MathSlot) -> Bool {
            if s.id == id { mutate(&s); return true }
            for i in s.items.indices {
                switch s.items[i].kind {
                case .char, .symbol: continue
                case .fraction(var n, var d):
                    if walk(&n) { s.items[i].kind = .fraction(num: n, den: d); return true }
                    if walk(&d) { s.items[i].kind = .fraction(num: n, den: d); return true }
                case .power(var e):
                    if walk(&e) { s.items[i].kind = .power(exp: e); return true }
                case .sub(var sub):
                    if walk(&sub) { s.items[i].kind = .sub(sub: sub); return true }
                case .sqrt(var b):
                    if walk(&b) { s.items[i].kind = .sqrt(body: b); return true }
                case .nthRoot(var ix, var b):
                    if walk(&ix) { s.items[i].kind = .nthRoot(index: ix, body: b); return true }
                    if walk(&b) { s.items[i].kind = .nthRoot(index: ix, body: b); return true }
                case .abs(var b):
                    if walk(&b) { s.items[i].kind = .abs(body: b); return true }
                case .parens(var b):
                    if walk(&b) { s.items[i].kind = .parens(body: b); return true }
                case .funcCall(let name, let tex, var a):
                    if walk(&a) { s.items[i].kind = .funcCall(name: name, latexName: tex, arg: a); return true }
                case .logBase(var base, var a):
                    if walk(&base) { s.items[i].kind = .logBase(base: base, arg: a); return true }
                    if walk(&a) { s.items[i].kind = .logBase(base: base, arg: a); return true }
                case .integral(var l, var u, var b, var v):
                    if l != nil, walk(&l!) { s.items[i].kind = .integral(lower: l, upper: u, body: b, diffVar: v); return true }
                    if u != nil, walk(&u!) { s.items[i].kind = .integral(lower: l, upper: u, body: b, diffVar: v); return true }
                    if walk(&b) { s.items[i].kind = .integral(lower: l, upper: u, body: b, diffVar: v); return true }
                    if walk(&v) { s.items[i].kind = .integral(lower: l, upper: u, body: b, diffVar: v); return true }
                case .derivative(var v, var b, var at):
                    if walk(&v) { s.items[i].kind = .derivative(varSlot: v, body: b, at: at); return true }
                    if walk(&b) { s.items[i].kind = .derivative(varSlot: v, body: b, at: at); return true }
                    if at != nil, walk(&at!) { s.items[i].kind = .derivative(varSlot: v, body: b, at: at); return true }
                case .partial(var v, var b):
                    if walk(&v) { s.items[i].kind = .partial(varSlot: v, body: b); return true }
                    if walk(&b) { s.items[i].kind = .partial(varSlot: v, body: b); return true }
                case .limit(var v, var t, let dir, var b):
                    if walk(&v) { s.items[i].kind = .limit(varSlot: v, target: t, direction: dir, body: b); return true }
                    if walk(&t) { s.items[i].kind = .limit(varSlot: v, target: t, direction: dir, body: b); return true }
                    if walk(&b) { s.items[i].kind = .limit(varSlot: v, target: t, direction: dir, body: b); return true }
                case .bigOp(let k, var v, var f, var t, var b):
                    if walk(&v) { s.items[i].kind = .bigOp(kind: k, varSlot: v, from: f, to: t, body: b); return true }
                    if walk(&f) { s.items[i].kind = .bigOp(kind: k, varSlot: v, from: f, to: t, body: b); return true }
                    if walk(&t) { s.items[i].kind = .bigOp(kind: k, varSlot: v, from: f, to: t, body: b); return true }
                    if walk(&b) { s.items[i].kind = .bigOp(kind: k, varSlot: v, from: f, to: t, body: b); return true }
                case .matrix(var rows):
                    for r in rows.indices {
                        for c in rows[r].indices {
                            if walk(&rows[r][c]) {
                                s.items[i].kind = .matrix(rows: rows)
                                return true
                            }
                        }
                    }
                }
            }
            return false
        }
        return walk(&root)
    }

    // MARK: Insertion & Smart Typing

    mutating func focusSlot(_ id: UUID, at index: Int? = nil) {
        guard let s = slot(withID: id) else { return }
        let idx = index.map { min(max(0, $0), s.items.count) } ?? s.items.count
        cursor = MathCursor(slotID: id, index: idx)
    }

    mutating func insertTyped(_ raw: String, selection: MathSelection? = nil) {
        if let selection { deleteSelection(selection) }
        for ch in raw {
            insertSingleChar(ch)
        }
    }

    private mutating func insertSingleChar(_ ch: Character) {
        switch ch {
        case "/":
            insertFractionWrappingPreceding()
        case "^":
            insertTemplate(.power)
        case "_":
            insertTemplate(.subscriptSlot)
        case "(":
            insertTemplate(.parens)
        case ")":
            if let parent = parentOf(cursor.slotID) {
                switch parent.atom.kind {
                case .parens, .abs, .funcCall:
                    cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex + 1)
                    return
                case .logBase(_, let arg) where arg.id == cursor.slotID:
                    cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex + 1)
                    return
                default: break
                }
            }
            insertAtom(MathAtom(.char(")")))
        case "*":
            insertAtom(MathAtom(.symbol(latex: "\\cdot", display: "·", evalToken: "*")))
        case "=":
            if replaceTrailingChar("<", with: MathAtom(.symbol(latex: "\\le", display: "≤", evalToken: "<="))) { return }
            if replaceTrailingChar(">", with: MathAtom(.symbol(latex: "\\ge", display: "≥", evalToken: ">="))) { return }
            if replaceTrailingChar("!", with: MathAtom(.symbol(latex: "\\neq", display: "≠", evalToken: "!="))) { return }
            insertAtom(MathAtom(.char("=")))
        default:
            guard !ch.isNewline else { return }
            insertAtom(MathAtom(.char(String(ch))))
        }
    }

    private mutating func replaceTrailingChar(_ expected: String, with atom: MathAtom) -> Bool {
        guard cursor.index > 0, let curSlot = slot(withID: cursor.slotID),
              case .char(let prev) = curSlot.items[cursor.index - 1].kind, prev == expected else { return false }
        let targetIdx = cursor.index - 1
        updateSlot(cursor.slotID) { s in s.items[targetIdx] = atom }
        return true
    }

    private mutating func insertFractionWrappingPreceding() {
        guard let curSlot = slot(withID: cursor.slotID) else { return }
        let end = min(cursor.index, curSlot.items.count)
        var start = end
        // Grab preceding single template or contiguous alphanumeric/decimal token.
        if start > 0 {
            let prev = curSlot.items[start - 1]
            switch prev.kind {
            case .parens, .sqrt, .nthRoot, .abs, .funcCall, .logBase, .symbol:
                start -= 1
            case .char(let c) where isNumeratorChar(c):
                while start > 0 {
                    let k = curSlot.items[start - 1].kind
                    if case .char(let ch) = k, isNumeratorChar(ch) {
                        start -= 1
                    } else if case .power = k {
                        start -= 1
                    } else if case .sub = k {
                        start -= 1
                    } else {
                        break
                    }
                }
            default:
                break
            }
        }
        let grabbed = Array(curSlot.items[start..<end])
        let num = MathSlot(items: grabbed)
        let den = MathSlot()
        let frac = MathAtom(.fraction(num: num, den: den))
        updateSlot(cursor.slotID) { s in
            s.items.replaceSubrange(start..<end, with: [frac])
        }
        cursor = MathCursor(slotID: grabbed.isEmpty ? num.id : den.id, index: 0)
    }

    private func isNumeratorChar(_ c: String) -> Bool {
        guard let ch = c.first, c.count == 1 else { return false }
        return ch.isLetter || ch.isNumber || ch == "."
    }

    mutating func insertAtom(_ atom: MathAtom, moveAfter: Bool = true) {
        let slotID = cursor.slotID
        let idx = cursor.index
        updateSlot(slotID) { s in
            let safe = min(max(0, idx), s.items.count)
            s.items.insert(atom, at: safe)
        }
        if moveAfter {
            cursor = MathCursor(slotID: slotID, index: idx + 1)
        }
    }

    mutating func insertTemplate(_ template: MathTemplate, selection: MathSelection? = nil) {
        if let selection { deleteSelection(selection) }
        switch template {
        case .fraction:
            insertFractionWrappingPreceding()
        case .square:
            let exp = MathSlot.text("2")
            insertAtom(MathAtom(.power(exp: exp)))
        case .power:
            let exp = MathSlot()
            insertAtom(MathAtom(.power(exp: exp)), moveAfter: false)
            cursor = MathCursor(slotID: exp.id, index: 0)
        case .subscriptSlot:
            let sub = MathSlot()
            insertAtom(MathAtom(.sub(sub: sub)), moveAfter: false)
            cursor = MathCursor(slotID: sub.id, index: 0)
        case .sqrt:
            let b = MathSlot()
            insertAtom(MathAtom(.sqrt(body: b)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .nthRoot:
            let i = MathSlot(), b = MathSlot()
            insertAtom(MathAtom(.nthRoot(index: i, body: b)), moveAfter: false)
            cursor = MathCursor(slotID: i.id, index: 0)
        case .abs:
            let b = MathSlot()
            insertAtom(MathAtom(.abs(body: b)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .parens:
            let b = MathSlot()
            insertAtom(MathAtom(.parens(body: b)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .expE:
            insertAtom(MathAtom(.symbol(latex: "e", display: "e", evalToken: "e")))
            let exp = MathSlot()
            insertAtom(MathAtom(.power(exp: exp)), moveAfter: false)
            cursor = MathCursor(slotID: exp.id, index: 0)
        case .ln:
            let a = MathSlot()
            insertAtom(MathAtom(.funcCall(name: "ln", latexName: "\\ln", arg: a)), moveAfter: false)
            cursor = MathCursor(slotID: a.id, index: 0)
        case .log10:
            let a = MathSlot()
            insertAtom(MathAtom(.funcCall(name: "log", latexName: "\\log", arg: a)), moveAfter: false)
            cursor = MathCursor(slotID: a.id, index: 0)
        case .logBase:
            let b = MathSlot(), a = MathSlot()
            insertAtom(MathAtom(.logBase(base: b, arg: a)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .funcCall(let name, let latex):
            let a = MathSlot()
            insertAtom(MathAtom(.funcCall(name: name, latexName: latex, arg: a)), moveAfter: false)
            cursor = MathCursor(slotID: a.id, index: 0)
        case .definiteIntegral:
            let l = MathSlot(), u = MathSlot(), b = MathSlot(), v = MathSlot.text("x")
            insertAtom(MathAtom(.integral(lower: l, upper: u, body: b, diffVar: v)), moveAfter: false)
            cursor = MathCursor(slotID: l.id, index: 0)
        case .indefiniteIntegral:
            let b = MathSlot(), v = MathSlot.text("x")
            insertAtom(MathAtom(.integral(lower: nil, upper: nil, body: b, diffVar: v)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .derivative:
            let v = MathSlot.text("x"), b = MathSlot()
            insertAtom(MathAtom(.derivative(varSlot: v, body: b, at: nil)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .derivativeAt:
            let v = MathSlot.text("x"), b = MathSlot(), at = MathSlot()
            insertAtom(MathAtom(.derivative(varSlot: v, body: b, at: at)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .partial:
            let v = MathSlot.text("x"), b = MathSlot()
            insertAtom(MathAtom(.partial(varSlot: v, body: b)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .limit(let dir):
            let v = MathSlot.text("x"), t = MathSlot(), b = MathSlot()
            insertAtom(MathAtom(.limit(varSlot: v, target: t, direction: dir, body: b)), moveAfter: false)
            cursor = MathCursor(slotID: t.id, index: 0)
        case .bigOp(let kind):
            let v = MathSlot.text("i"), f = MathSlot.text("1"), t = MathSlot(), b = MathSlot()
            insertAtom(MathAtom(.bigOp(kind: kind, varSlot: v, from: f, to: t, body: b)), moveAfter: false)
            cursor = MathCursor(slotID: t.id, index: 0)
        case .matrix(let r, let c):
            let rows = (0..<max(1, r)).map { _ in (0..<max(1, c)).map { _ in MathSlot() } }
            insertAtom(MathAtom(.matrix(rows: rows)), moveAfter: false)
            cursor = MathCursor(slotID: rows[0][0].id, index: 0)
        case .vector(let n):
            let rows = [(0..<max(1, n)).map { _ in MathSlot() }]
            insertAtom(MathAtom(.matrix(rows: rows)), moveAfter: false)
            cursor = MathCursor(slotID: rows[0][0].id, index: 0)
        case .transpose:
            insertAtom(MathAtom(.power(exp: MathSlot.text("T"))))
        case .inversePower:
            insertAtom(MathAtom(.power(exp: MathSlot.text("-1"))))
        case .norm:
            let b = MathSlot()
            insertAtom(MathAtom(.funcCall(name: "norm", latexName: "\\operatorname{norm}", arg: b)), moveAfter: false)
            cursor = MathCursor(slotID: b.id, index: 0)
        case .symbol(let latex, let display, let eval):
            insertAtom(MathAtom(.symbol(latex: latex, display: display, evalToken: eval)))
        }
    }

    // MARK: Deletion & Selection

    mutating func deleteSelection(_ sel: MathSelection) {
        guard let s = slot(withID: sel.slotID), !sel.range.isEmpty else { return }
        let safe = max(0, sel.range.lowerBound)..<min(s.items.count, sel.range.upperBound)
        guard !safe.isEmpty else { return }
        updateSlot(sel.slotID) { slot in slot.items.removeSubrange(safe) }
        cursor = MathCursor(slotID: sel.slotID, index: safe.lowerBound)
    }

    mutating func deleteBackward(selection: MathSelection? = nil) {
        if let selection, !selection.range.isEmpty {
            deleteSelection(selection)
            return
        }
        guard let curSlot = slot(withID: cursor.slotID) else { return }
        if cursor.index > 0 {
            let targetIdx = cursor.index - 1
            let victim = curSlot.items[targetIdx]
            let children = victim.kind.childSlots
            if children.contains(where: { !$0.items.isEmpty }) {
                // Step into the non-empty template's last child slot instead of erasing its whole subtree.
                if let last = children.last {
                    cursor = MathCursor(slotID: last.id, index: last.items.count)
                }
                return
            }
            updateSlot(cursor.slotID) { s in s.items.remove(at: targetIdx) }
            cursor = MathCursor(slotID: cursor.slotID, index: targetIdx)
            return
        }

        // At index 0 of a child slot: unwrap empty template or exit.
        guard let parent = parentOf(cursor.slotID) else { return }
        let unwrapItems: [MathAtom]? = {
            switch parent.atom.kind {
            case .fraction(let n, let d) where curSlot.items.isEmpty:
                if d.id == curSlot.id { return n.items }
                if n.id == curSlot.id && d.items.isEmpty { return [] }
                return nil
            case .parens(let b) where b.id == curSlot.id:
                return b.items
            case .abs(let b) where b.id == curSlot.id:
                return b.items
            case .sqrt(let b) where b.id == curSlot.id:
                return b.items
            case .power(let e) where e.id == curSlot.id && e.items.isEmpty:
                return []
            case .sub(let s) where s.id == curSlot.id && s.items.isEmpty:
                return []
            default:
                if parent.atom.kind.childSlots.allSatisfy({ $0.items.isEmpty }) { return [] }
                return nil
            }
        }()
        if let replacement = unwrapItems {
            updateSlot(parent.parentSlotID) { pSlot in
                pSlot.items.replaceSubrange(parent.atomIndex...parent.atomIndex, with: replacement)
            }
            cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex + replacement.count)
        } else {
            // Move out before the parent atom
            cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex)
        }
    }

    // MARK: Navigation (← → ↑ ↓ Tab ⇧Tab)

    mutating func moveLeft() {
        guard let curSlot = slot(withID: cursor.slotID) else { return }
        if cursor.index > 0 {
            let prev = curSlot.items[cursor.index - 1]
            if let lastChild = prev.kind.childSlots.last {
                cursor = MathCursor(slotID: lastChild.id, index: lastChild.items.count)
            } else {
                cursor.index -= 1
            }
            return
        }
        guard let parent = parentOf(cursor.slotID) else { return }
        let children = parent.atom.kind.childSlots
        if parent.childIndex > 0 {
            let prevSibling = children[parent.childIndex - 1]
            cursor = MathCursor(slotID: prevSibling.id, index: prevSibling.items.count)
        } else {
            cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex)
        }
    }

    mutating func moveRight() {
        guard let curSlot = slot(withID: cursor.slotID) else { return }
        if cursor.index < curSlot.items.count {
            let next = curSlot.items[cursor.index]
            if let firstChild = next.kind.childSlots.first {
                cursor = MathCursor(slotID: firstChild.id, index: 0)
            } else {
                cursor.index += 1
            }
            return
        }
        guard let parent = parentOf(cursor.slotID) else { return }
        let children = parent.atom.kind.childSlots
        if parent.childIndex + 1 < children.count {
            let nextSibling = children[parent.childIndex + 1]
            cursor = MathCursor(slotID: nextSibling.id, index: 0)
        } else {
            cursor = MathCursor(slotID: parent.parentSlotID, index: parent.atomIndex + 1)
        }
    }

    mutating func moveVertical(up: Bool) {
        guard let parent = parentOf(cursor.slotID) else { return }
        switch parent.atom.kind {
        case .fraction(let n, let d):
            let dest = up ? n : d
            if dest.id != cursor.slotID { cursor = MathCursor(slotID: dest.id, index: dest.items.count) }
        case .integral(let l, let u, let b, _):
            if up, let u, l?.id == cursor.slotID || b.id == cursor.slotID {
                cursor = MathCursor(slotID: u.id, index: u.items.count)
            } else if !up, let l, u?.id == cursor.slotID || b.id == cursor.slotID {
                cursor = MathCursor(slotID: l.id, index: l.items.count)
            }
        case .bigOp(_, _, let f, let t, _):
            let dest = up ? t : f
            if dest.id != cursor.slotID { cursor = MathCursor(slotID: dest.id, index: dest.items.count) }
        case .nthRoot(let ix, let b):
            let dest = up ? ix : b
            if dest.id != cursor.slotID { cursor = MathCursor(slotID: dest.id, index: dest.items.count) }
        case .logBase(let base, let arg):
            let dest = up ? arg : base
            if dest.id != cursor.slotID { cursor = MathCursor(slotID: dest.id, index: dest.items.count) }
        case .matrix(let rows):
            let cols = rows.first?.count ?? 1
            let r = parent.childIndex / cols
            let c = parent.childIndex % cols
            let nr = up ? r - 1 : r + 1
            if nr >= 0 && nr < rows.count && c < rows[nr].count {
                let dest = rows[nr][c]
                cursor = MathCursor(slotID: dest.id, index: dest.items.count)
            }
        default: break
        }
    }

    mutating func jumpSlot(forward: Bool) {
        let slots = allSlots()
        guard slots.count > 1 else { return }
        let idx = slots.firstIndex(where: { $0.id == cursor.slotID }) ?? 0
        let n = slots.count
        // Prefer the next empty [?] slot first; otherwise step to the adjacent slot.
        for offset in 1..<n {
            let i = (idx + (forward ? offset : n - offset)) % n
            if slots[i].items.isEmpty && slots[i].id != root.id {
                cursor = MathCursor(slotID: slots[i].id, index: 0)
                return
            }
        }
        let nextIdx = (idx + (forward ? 1 : n - 1)) % n
        let dest = slots[nextIdx]
        cursor = MathCursor(slotID: dest.id, index: dest.items.count)
    }

    // MARK: Matrix Resize Helpers

    func activeMatrixID() -> UUID? {
        guard let parent = parentOf(cursor.slotID), case .matrix = parent.atom.kind else { return nil }
        return parent.atom.id
    }

    mutating func mutateMatrix(atomID: UUID, addRow: Bool = false, removeRow: Bool = false,
                               addCol: Bool = false, removeCol: Bool = false) {
        for candidate in allSlots() where candidate.items.contains(where: { $0.id == atomID }) {
            updateSlot(candidate.id) { parentSlot in
                for i in parentSlot.items.indices where parentSlot.items[i].id == atomID {
                    if case .matrix(var rows) = parentSlot.items[i].kind {
                        let cols = rows.first?.count ?? 1
                        if addRow { rows.append((0..<cols).map { _ in MathSlot() }) }
                        else if removeRow, rows.count > 1 { rows.removeLast() }
                        else if addCol { rows = rows.map { $0 + [MathSlot()] } }
                        else if removeCol, cols > 1 { rows = rows.map { Array($0.dropLast()) } }
                        parentSlot.items[i].kind = .matrix(rows: rows)
                    }
                }
            }
            if slot(withID: cursor.slotID) == nil {
                cursor = MathCursor(slotID: root.id, index: root.items.count)
            }
            return
        }
    }

    // MARK: Serialization (LaTeX & Evaluator)

    func toLaTeX() -> String { Self.slotToLaTeX(root) }

    func toLaTeX(selection: MathSelection) -> String? {
        guard let s = slot(withID: selection.slotID), !selection.range.isEmpty else { return nil }
        let safe = max(0, selection.range.lowerBound)..<min(s.items.count, selection.range.upperBound)
        guard !safe.isEmpty else { return nil }
        return Self.atomsToLaTeX(Array(s.items[safe]))
    }

    func toEvalString() -> String { Self.slotToEval(root) }

    static func slotToLaTeX(_ slot: MathSlot) -> String {
        if slot.items.isEmpty { return "\\square" }
        return atomsToLaTeX(slot.items)
    }

    static func atomsToLaTeX(_ atoms: [MathAtom]) -> String {
        atoms.map(atomToLaTeX).joined()
    }

    static func atomToLaTeX(_ atom: MathAtom) -> String {
        switch atom.kind {
        case .char(let s): return s
        case .symbol(let tex, _, _): return tex + " "
        case .fraction(let n, let d): return "\\frac{\(slotToLaTeX(n))}{\(slotToLaTeX(d))}"
        case .power(let e): return "^{\(slotToLaTeX(e))}"
        case .sub(let s): return "_{\(slotToLaTeX(s))}"
        case .sqrt(let b): return "\\sqrt{\(slotToLaTeX(b))}"
        case .nthRoot(let i, let b): return "\\sqrt[\(slotToLaTeX(i))]{\(slotToLaTeX(b))}"
        case .abs(let b): return "\\left|\(slotToLaTeX(b))\\right|"
        case .parens(let b): return "\\left(\(slotToLaTeX(b))\\right)"
        case .funcCall(_, let tex, let a): return "\(tex)\\left(\(slotToLaTeX(a))\\right)"
        case .logBase(let base, let a): return "\\log_{\(slotToLaTeX(base))}\\left(\(slotToLaTeX(a))\\right)"
        case .integral(let l, let u, let b, let v):
            var out = "\\int"
            if let l { out += "_{\(slotToLaTeX(l))}" }
            if let u { out += "^{\(slotToLaTeX(u))}" }
            return out + " \(slotToLaTeX(b)) \\, d\(slotToLaTeX(v))"
        case .derivative(let v, let b, let at):
            let dv = slotToLaTeX(v)
            let core = "\\frac{d}{d\(dv)}\\left(\(slotToLaTeX(b))\\right)"
            if let at, !at.items.isEmpty {
                return "\\left.\(core)\\right|_{\(dv)=\(slotToLaTeX(at))}"
            }
            return core
        case .partial(let v, let b):
            return "\\frac{\\partial}{\\partial \(slotToLaTeX(v))}\\left(\(slotToLaTeX(b))\\right)"
        case .limit(let v, let t, let dir, let b):
            let suffix = dir == .twoSided ? "" : "^{\(dir.rawValue)}"
            return "\\lim_{\(slotToLaTeX(v)) \\to \(slotToLaTeX(t))\(suffix)} \(slotToLaTeX(b))"
        case .bigOp(let k, let v, let f, let t, let b):
            return "\(k.latex)_{\(slotToLaTeX(v))=\(slotToLaTeX(f))}^{\(slotToLaTeX(t))} \(slotToLaTeX(b))"
        case .matrix(let rows):
            let body = rows.map { $0.map(slotToLaTeX).joined(separator: " & ") }.joined(separator: " \\\\ ")
            return "\\begin{bmatrix} \(body) \\end{bmatrix}"
        }
    }

    static func slotToEval(_ slot: MathSlot) -> String {
        slot.items.map(atomToEval).joined()
    }

    static func atomToEval(_ atom: MathAtom) -> String {
        switch atom.kind {
        case .char(let s): return s
        case .symbol(_, _, let tok): return " \(tok) "
        case .fraction(let n, let d): return "((\(slotToEval(n)))/(\(slotToEval(d))))"
        case .power(let e):
            let inner = slotToEval(e).trimmingCharacters(in: .whitespaces)
            if inner == "T" || inner == "t" { return "^T" }
            return "^(\(inner))"
        case .sub(let s): return "_\(slotToEval(s))"
        case .sqrt(let b): return "sqrt(\(slotToEval(b)))"
        case .nthRoot(let i, let b): return "((\(slotToEval(b)))^(1/(\(slotToEval(i)))))"
        case .abs(let b): return "abs(\(slotToEval(b)))"
        case .parens(let b): return "(\(slotToEval(b)))"
        case .funcCall(let name, _, let a): return "\(name)(\(slotToEval(a)))"
        case .logBase(let base, let a): return "logb(\(slotToEval(base)), \(slotToEval(a)))"
        case .integral(let l, let u, let b, let v):
            guard let l, let u, !l.items.isEmpty, !u.items.isEmpty else {
                return "indefint(\(slotToEval(b)), \(slotToEval(v)))"
            }
            return "int(\(slotToEval(b)), \(slotToEval(v)), \(slotToEval(l)), \(slotToEval(u)))"
        case .derivative(let v, let b, let at):
            let vStr = slotToEval(v).trimmingCharacters(in: .whitespaces)
            if let at, !at.items.isEmpty {
                return "deriv(\(slotToEval(b)), \(vStr), \(slotToEval(at)))"
            }
            return "symderiv(\(slotToEval(b)), \(vStr))"
        case .partial(let v, let b):
            return "symderiv(\(slotToEval(b)), \(slotToEval(v).trimmingCharacters(in: .whitespaces)))"
        case .limit(let v, let t, let dir, let b):
            let fn = dir == .right ? "limplus" : (dir == .left ? "limminus" : "lim")
            return "\(fn)(\(slotToEval(b)), \(slotToEval(v)), \(slotToEval(t)))"
        case .bigOp(let k, let v, let f, let t, let b):
            return "\(k.funcName)(\(slotToEval(b)), \(slotToEval(v)), \(slotToEval(f)), \(slotToEval(t)))"
        case .matrix(let rows):
            return "[" + rows.map { "[" + $0.map(slotToEval).joined(separator: ", ") + "]" }.joined(separator: ", ") + "]"
        }
    }
}
