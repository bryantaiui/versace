import AppKit
import SwiftUI

// MARK: - AppKit Key-Capture Bridge (works cleanly inside non-activating MenuBarPanel)

struct MathKeyBridge: NSViewRepresentable {
    @ObservedObject var store: MathStore
    @Binding var focusToken: Int
    var onFocusChange: (Bool) -> Void
    var onCopyFeedback: (String) -> Void

    func makeNSView(context: Context) -> MathKeyNSView {
        let v = MathKeyNSView()
        v.store = store
        v.onFocusChange = onFocusChange
        v.onCopyFeedback = onCopyFeedback
        return v
    }

    func updateNSView(_ nsView: MathKeyNSView, context: Context) {
        nsView.store = store
        nsView.onFocusChange = onFocusChange
        nsView.onCopyFeedback = onCopyFeedback
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastFocusToken = 0 }
}

final class MathKeyNSView: NSView {
    weak var store: MathStore?
    var onFocusChange: ((Bool) -> Void)?
    var onCopyFeedback: ((String) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { onFocusChange?(true); return true }
    override func resignFirstResponder() -> Bool { onFocusChange?(false); return true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let store else { super.keyDown(with: event); return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if mods.contains(.command) {
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "z" {
                if mods.contains(.shift) { store.redo() } else { store.undo() }
                return
            }
            if key == "c" { copy(nil); return }
            if key == "a" { selectAll(nil); return }
            if key == "v" { paste(nil); return }
            super.keyDown(with: event)
            return
        }

        switch Int(event.keyCode) {
        case 123: // ←
            if mods.contains(.shift) { store.extendSelection(forward: false) } else { store.moveLeft() }
        case 124: // →
            if mods.contains(.shift) { store.extendSelection(forward: true) } else { store.moveRight() }
        case 126: // ↑
            store.moveVertical(up: true)
        case 125: // ↓
            store.moveVertical(up: false)
        case 48: // Tab
            store.jumpSlot(forward: !mods.contains(.shift))
        case 51, 117: // Backspace / Forward delete
            store.backspace()
        case 53: // Esc clears selection first
            if store.selection != nil { store.clearSelection() }
            else { super.keyDown(with: event) }
        case 36, 76: // Return / Enter evaluates or saves
            store.evaluateCurrent()
        default:
            if !mods.contains(.control), !mods.contains(.option),
               let chars = event.characters, !chars.isEmpty {
                let printable = chars.filter { ch in
                    guard let scalar = ch.unicodeScalars.first else { return false }
                    return scalar.value >= 0x20 && scalar.value != 0x7F
                }
                if !printable.isEmpty {
                    store.typeText(printable)
                    return
                }
            }
            super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let store else { return }
        let text = store.textToCopy(format: .wrappedBlock)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onCopyFeedback?(store.selection != nil ? "Copied selection" : "Copied $$…$$")
    }

    @objc func paste(_ sender: Any?) {
        guard let store, let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else { return }
        store.typeText(s)
    }

    override func selectAll(_ sender: Any?) {
        store?.selectCurrentSlotAll()
    }
}

// MARK: - Interactive Visual Math Canvas

struct MathCanvasView: View {
    @ObservedObject var store: MathStore
    var baseSize: CGFloat
    @Binding var focusToken: Int
    var onFocusChange: (Bool) -> Void
    var onCopyFeedback: (String) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            MathKeyBridge(store: store, focusToken: $focusToken,
                          onFocusChange: onFocusChange, onCopyFeedback: onCopyFeedback)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    MathSlotView(slot: store.document.root, size: baseSize, store: store, onTapSlot: {
                        focusToken += 1
                    })
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    Spacer(minLength: 16)
                }
                .frame(minWidth: 440, minHeight: 60, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    store.focusSlot(store.document.root.id)
                    focusToken += 1
                }
            }
        }
        .frame(minHeight: 62)
    }
}

private struct MathSlotView: View {
    let slot: MathSlot
    let size: CGFloat
    @ObservedObject var store: MathStore
    var onTapSlot: () -> Void

    private var isActiveSlot: Bool { store.document.cursor.slotID == slot.id }

    var body: some View {
        let curIdx = isActiveSlot ? store.document.cursor.index : nil
        let selRange = (store.selection?.slotID == slot.id) ? store.selection?.range : nil

        if slot.items.isEmpty {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(isActiveSlot ? 0.22 : 0.12))
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isActiveSlot ? 0.9 : 0.45),
                                  style: StrokeStyle(lineWidth: isActiveSlot ? 1.4 : 1, dash: isActiveSlot ? [] : [3, 2]))
                HStack(spacing: 1) {
                    if isActiveSlot { MathCaret(height: size * 0.92) }
                    Text("?")
                        .font(.system(size: max(10, size * 0.72), weight: .semibold, design: .serif))
                        .foregroundStyle(Color.accentColor.opacity(0.85))
                }
                .padding(.horizontal, 5)
            }
            .frame(minWidth: max(18, size * 0.95), minHeight: max(18, size * 1.15))
            .fixedSize()
            .contentShape(Rectangle())
            .onTapGesture {
                store.focusSlot(slot.id, at: 0)
                onTapSlot()
            }
        } else {
            HStack(alignment: .center, spacing: 1) {
                if curIdx == 0 { MathCaret(height: size * 1.1) }
                ForEach(Array(slot.items.enumerated()), id: \.element.id) { idx, atom in
                    let isSelected = selRange?.contains(idx) == true
                    MathAtomView(atom: atom, size: size, store: store, onTapSlot: onTapSlot)
                        .background(isSelected ? Color.accentColor.opacity(0.24) : .clear,
                                    in: RoundedRectangle(cornerRadius: 3))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.focusSlot(slot.id, at: idx + 1)
                            onTapSlot()
                        }
                    if curIdx == idx + 1 { MathCaret(height: size * 1.1) }
                }
            }
            .padding(.horizontal, 1)
            .background(isActiveSlot ? Color.accentColor.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .fixedSize()
        }
    }
}

private struct MathCaret: View {
    let height: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Color.accentColor)
            .frame(width: 2, height: height)
    }
}

private struct MathAtomView: View {
    let atom: MathAtom
    let size: CGFloat
    @ObservedObject var store: MathStore
    var onTapSlot: () -> Void

    var body: some View {
        switch atom.kind {
        case .char(let c):
            let spaced = "+-=<>".contains(c) ? " \(c == "-" ? "−" : c) " : c
            let isLetter = c.count == 1 && c.first?.isLetter == true
            let font = Font.system(size: size, weight: .regular, design: .serif)
            Text(spaced).font(isLetter ? font.italic() : font).fixedSize()

        case .symbol(_, let disp, _):
            let spaced = ["≤", "≥", "≠", "±", "·", "×"].contains(disp) ? " \(disp) " : disp
            Text(spaced).font(.system(size: size, design: .serif)).fixedSize()

        case .fraction(let num, let den):
            VStack(spacing: max(2, size * 0.12)) {
                MathSlotView(slot: num, size: max(11, size * 0.84), store: store, onTapSlot: onTapSlot)
                    .padding(.horizontal, 3)
                Rectangle()
                    .fill(Color.primary.opacity(0.8))
                    .frame(height: max(1.2, size * 0.065))
                MathSlotView(slot: den, size: max(11, size * 0.84), store: store, onTapSlot: onTapSlot)
                    .padding(.horizontal, 3)
            }
            .fixedSize()
            .padding(.horizontal, 2)

        case .power(let exp):
            MathSlotView(slot: exp, size: max(10, size * 0.66), store: store, onTapSlot: onTapSlot)
                .offset(y: -size * 0.34)
                .padding(.trailing, 1)

        case .sub(let s):
            MathSlotView(slot: s, size: max(10, size * 0.66), store: store, onTapSlot: onTapSlot)
                .offset(y: size * 0.28)
                .padding(.trailing, 1)

        case .sqrt(let body):
            HStack(alignment: .center, spacing: 0) {
                Text("√").font(.system(size: size * 1.15, weight: .light, design: .serif))
                VStack(spacing: 1) {
                    Rectangle().fill(Color.primary.opacity(0.75)).frame(height: max(1, size * 0.06))
                    MathSlotView(slot: body, size: size * 0.94, store: store, onTapSlot: onTapSlot).padding(.horizontal, 2)
                }
            }
            .fixedSize()

        case .nthRoot(let idx, let body):
            HStack(alignment: .center, spacing: 0) {
                MathSlotView(slot: idx, size: max(9, size * 0.56), store: store, onTapSlot: onTapSlot)
                    .offset(x: 3, y: -size * 0.34)
                Text("√").font(.system(size: size * 1.15, weight: .light, design: .serif))
                VStack(spacing: 1) {
                    Rectangle().fill(Color.primary.opacity(0.75)).frame(height: max(1, size * 0.06))
                    MathSlotView(slot: body, size: size * 0.94, store: store, onTapSlot: onTapSlot).padding(.horizontal, 2)
                }
            }
            .fixedSize()

        case .abs(let body):
            HStack(spacing: 2) {
                Rectangle().fill(Color.primary.opacity(0.75)).frame(width: 1.5)
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
                Rectangle().fill(Color.primary.opacity(0.75)).frame(width: 1.5)
            }
            .fixedSize()

        case .parens(let body):
            HStack(spacing: 1) {
                Text("(").font(.system(size: size * 1.12, weight: .light, design: .serif))
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
                Text(")").font(.system(size: size * 1.12, weight: .light, design: .serif))
            }
            .fixedSize()

        case .funcCall(let name, _, let arg):
            HStack(spacing: 1) {
                Text(name).font(.system(size: size * 0.94, design: .serif))
                Text("(").font(.system(size: size * 1.08, weight: .light, design: .serif))
                MathSlotView(slot: arg, size: size, store: store, onTapSlot: onTapSlot)
                Text(")").font(.system(size: size * 1.08, weight: .light, design: .serif))
            }
            .fixedSize()

        case .logBase(let base, let arg):
            HStack(alignment: .center, spacing: 1) {
                Text("log").font(.system(size: size * 0.94, design: .serif))
                MathSlotView(slot: base, size: max(9.5, size * 0.62), store: store, onTapSlot: onTapSlot)
                    .offset(y: size * 0.28)
                Text("(").font(.system(size: size * 1.08, weight: .light, design: .serif))
                MathSlotView(slot: arg, size: size, store: store, onTapSlot: onTapSlot)
                Text(")").font(.system(size: size * 1.08, weight: .light, design: .serif))
            }
            .fixedSize()

        case .integral(let lower, let upper, let body, let diffVar):
            HStack(alignment: .center, spacing: 3) {
                Text("∫").font(.system(size: size * 1.55, weight: .light, design: .serif))
                if lower != nil || upper != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        if let upper { MathSlotView(slot: upper, size: max(9.5, size * 0.60), store: store, onTapSlot: onTapSlot) }
                        if let lower { MathSlotView(slot: lower, size: max(9.5, size * 0.60), store: store, onTapSlot: onTapSlot) }
                    }
                }
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
                HStack(spacing: 1) {
                    Text("d").font(.system(size: size, design: .serif).italic())
                    MathSlotView(slot: diffVar, size: size, store: store, onTapSlot: onTapSlot)
                }
            }
            .fixedSize()

        case .derivative(let v, let body, let at):
            HStack(alignment: .center, spacing: 2) {
                VStack(spacing: 1.5) {
                    Text("d").font(.system(size: max(10, size * 0.8), design: .serif).italic())
                    Rectangle().fill(Color.primary.opacity(0.8)).frame(height: 1.2)
                    HStack(spacing: 1) {
                        Text("d").font(.system(size: max(10, size * 0.8), design: .serif).italic())
                        MathSlotView(slot: v, size: max(10, size * 0.8), store: store, onTapSlot: onTapSlot)
                    }
                }
                .fixedSize()
                Text("(").font(.system(size: size * 1.1, weight: .light, design: .serif))
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
                Text(")").font(.system(size: size * 1.1, weight: .light, design: .serif))
                if let at {
                    Rectangle().fill(Color.primary.opacity(0.65)).frame(width: 1.5, height: size * 1.25)
                    HStack(spacing: 1) {
                        MathSlotView(slot: v, size: max(9.5, size * 0.65), store: store, onTapSlot: onTapSlot)
                        Text("=").font(.system(size: max(9.5, size * 0.65), design: .serif))
                        MathSlotView(slot: at, size: max(9.5, size * 0.65), store: store, onTapSlot: onTapSlot)
                    }
                    .offset(y: size * 0.28)
                }
            }
            .fixedSize()

        case .partial(let v, let body):
            HStack(alignment: .center, spacing: 2) {
                VStack(spacing: 1.5) {
                    Text("∂").font(.system(size: max(10, size * 0.8), design: .serif))
                    Rectangle().fill(Color.primary.opacity(0.8)).frame(height: 1.2)
                    HStack(spacing: 1) {
                        Text("∂").font(.system(size: max(10, size * 0.8), design: .serif))
                        MathSlotView(slot: v, size: max(10, size * 0.8), store: store, onTapSlot: onTapSlot)
                    }
                }
                .fixedSize()
                Text("(").font(.system(size: size * 1.1, weight: .light, design: .serif))
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
                Text(")").font(.system(size: size * 1.1, weight: .light, design: .serif))
            }
            .fixedSize()

        case .limit(let v, let target, let dir, let body):
            HStack(alignment: .center, spacing: 4) {
                VStack(spacing: 1) {
                    Text("lim").font(.system(size: size * 0.92, design: .serif))
                    HStack(spacing: 1) {
                        MathSlotView(slot: v, size: max(9, size * 0.58), store: store, onTapSlot: onTapSlot)
                        Text("→").font(.system(size: max(9, size * 0.58)))
                        MathSlotView(slot: target, size: max(9, size * 0.58), store: store, onTapSlot: onTapSlot)
                        if dir != .twoSided {
                            Text(dir.rawValue).font(.system(size: max(8, size * 0.5))).offset(y: -3)
                        }
                    }
                }
                .fixedSize()
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
            }
            .fixedSize()

        case .bigOp(let kind, let v, let from, let to, let body):
            HStack(alignment: .center, spacing: 4) {
                VStack(spacing: 1) {
                    MathSlotView(slot: to, size: max(9, size * 0.58), store: store, onTapSlot: onTapSlot)
                    Text(kind == .sum ? "∑" : "∏").font(.system(size: size * 1.25, weight: .light, design: .serif))
                    HStack(spacing: 1) {
                        MathSlotView(slot: v, size: max(9, size * 0.58), store: store, onTapSlot: onTapSlot)
                        Text("=").font(.system(size: max(9, size * 0.58)))
                        MathSlotView(slot: from, size: max(9, size * 0.58), store: store, onTapSlot: onTapSlot)
                    }
                }
                .fixedSize()
                MathSlotView(slot: body, size: size, store: store, onTapSlot: onTapSlot)
            }
            .fixedSize()

        case .matrix(let rows):
            HStack(spacing: 0) {
                CanvasMatrixBracket(left: true)
                VStack(spacing: 5) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            ForEach(row) { cell in
                                MathSlotView(slot: cell, size: max(11, size * 0.86), store: store, onTapSlot: onTapSlot)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                CanvasMatrixBracket(left: false)
            }
            .fixedSize()
        }
    }
}

private struct CanvasMatrixBracket: View {
    let left: Bool
    var body: some View {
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
    }
}
