import SwiftUI

enum Metrics {
    static let popoverW: CGFloat = 540
    static let popoverH: CGFloat = 430
    static let tabBarH: CGFloat = 46
    static let pad: CGFloat = 14
    static let headerH: CGFloat = 30
    static let cardW: CGFloat = 124
    static let cardH: CGFloat = 120
    static let cardRadius: CGFloat = 14
}

/// Colour tokens that follow the system appearance (the popover is native vibrancy, not a black pill).
enum Ink {
    static let primary = Color.primary
    static let secondary = Color.secondary
    static let tertiary = Color.primary.opacity(0.38)
    static let hairline = Color.primary.opacity(0.07)
    static let card = Color.primary.opacity(0.06)
    static let red = Color(red: 1.0, green: 0.38, blue: 0.36)
    static let cyan = Color(red: 0.20, green: 0.72, blue: 0.96)
}

func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
    .system(size: size, weight: weight, design: .rounded)
}

extension View {
    /// The one card surface: a light wash with a barely-there edge, so it sits softly on the panel's glass.
    func cardSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        return background(shape.fill(Ink.card)).overlay(shape.strokeBorder(Ink.hairline, lineWidth: 0.5))
    }
}

/// Small count / status capsule.
struct Chip: View {
    let text: String
    var fg: Color = Ink.secondary
    var bg: Color = Color.primary.opacity(0.10)
    var body: some View {
        Text(text).font(rounded(10.5)).monospacedDigit().foregroundStyle(fg)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 7).frame(height: 16)
            .background(bg, in: Capsule())
    }
}
