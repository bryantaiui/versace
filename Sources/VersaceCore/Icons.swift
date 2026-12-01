import AppKit

// MARK: - The "Sculpted Arch V" glyph (shared by the menu bar icon and the app icon)

enum SculptedArch {
    /// The exact normalized [0…1] outline. `p(x, y) = (ox + x·s, oy + y·s)` inside the glyph box (y points up).
    static let points: [(move: Bool, to: (CGFloat, CGFloat), c1: (CGFloat, CGFloat), c2: (CGFloat, CGFloat))] = [
        (true,  (0.14, 0.80), (0, 0), (0, 0)),
        (false, (0.32, 0.80), (0.19, 0.83), (0.28, 0.83)),
        (false, (0.50, 0.34), (0.39, 0.60), (0.45, 0.44)),
        (false, (0.68, 0.80), (0.55, 0.44), (0.61, 0.60)),
        (false, (0.86, 0.80), (0.72, 0.83), (0.81, 0.83)),
        (false, (0.57, 0.16), (0.79, 0.50), (0.66, 0.23)),
        (false, (0.43, 0.16), (0.53, 0.12), (0.47, 0.12)),
        (false, (0.14, 0.80), (0.34, 0.23), (0.21, 0.50)),
    ]

    static func path(origin o: NSPoint, size s: CGFloat) -> NSBezierPath {
        func p(_ t: (CGFloat, CGFloat)) -> NSPoint { NSPoint(x: o.x + t.0 * s, y: o.y + t.1 * s) }
        let path = NSBezierPath()
        for seg in points {
            if seg.move { path.move(to: p(seg.to)) }
            else { path.curve(to: p(seg.to), controlPoint1: p(seg.c1), controlPoint2: p(seg.c2)) }
        }
        path.close()
        return path
    }
}

// MARK: - Menu bar icon

enum MenuBarIconState: Equatable {
    case resting(hasItems: Bool)
    case downloading
    case dropHover
    case flash
    case micMuted
}

enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)
    /// macOS menu bar glyphs sit in roughly a 15 pt box inside the 18 pt slot.
    static let glyphBox: CGFloat = 15

    /// What the icon should show right now. Transient feedback (hover/flash) wins, then the mic-mute safety indicator,
    /// then a download in progress, then the resting glyph (with a dot when the Shelf has items).
    static func state(dropHover: Bool, flash: Bool, downloading: Bool, micMuted: Bool, hasItems: Bool) -> MenuBarIconState {
        if dropHover { return .dropHover }
        if flash { return .flash }
        if micMuted { return .micMuted }
        if downloading { return .downloading }
        return .resting(hasItems: hasItems)
    }

    static func symbolName(for s: MenuBarIconState) -> String? {
        switch s {
        case .resting: nil
        case .downloading: "arrow.down.circle"
        case .dropHover: "tray.and.arrow.down.fill"
        case .flash: "checkmark.circle.fill"
        case .micMuted: "mic.slash.fill"
        }
    }

    static var glyphOrigin: NSPoint { NSPoint(x: (size.width - glyphBox) / 2, y: (size.height - glyphBox) / 2) }

    /// A crisp 18×18 pt template image (alpha only: macOS tints it for light/dark menu bars and the pressed state).
    static func image(for state: MenuBarIconState) -> NSImage {
        let img: NSImage
        if let name = symbolName(for: state),
           let sym = NSImage(systemSymbolName: name, accessibilityDescription: "Versace")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)) {
            img = sym
        } else {
            let hasItems: Bool = { if case .resting(let h) = state { return h }; return false }()
            img = NSImage(size: size, flipped: false) { _ in
                NSColor.black.setFill()
                SculptedArch.path(origin: glyphOrigin, size: glyphBox).fill()
                if hasItems {
                    // A small corner dot, with a clear gap cut around it so it reads cleanly against the arch.
                    let c = NSPoint(x: 14.6, y: 14.6)
                    NSGraphicsContext.current?.compositingOperation = .destinationOut
                    NSBezierPath(ovalIn: NSRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)).fill()
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                    NSBezierPath(ovalIn: NSRect(x: c.x - 2.3, y: c.y - 2.3, width: 4.6, height: 4.6)).fill()
                }
                return true
            }
        }
        img.isTemplate = true
        img.accessibilityDescription = "Versace"
        return img
    }

    /// Rasterize at `scale`× for tests and previews (alpha channel is the shape).
    static func bitmap(_ image: NSImage, scale: Int) -> NSBitmapImageRep? {
        let w = Int(size.width) * scale, h = Int(size.height) * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}

// MARK: - App icon (dark obsidian squircle with the white emblem)

enum AppIconArt {
    /// The macOS icon grid: the squircle fills 824 of 1024 units, leaving room for the shadow.
    static let canvas: CGFloat = 1024
    static let body: CGFloat = 824

    static func draw(pixels: Int) {
        let s = CGFloat(pixels) / canvas
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.saveGState()
        ctx.scaleBy(x: s, y: s)
        let inset = (canvas - body) / 2
        let rect = NSRect(x: inset, y: inset, width: body, height: body)
        let squircle = NSBezierPath(roundedRect: rect, xRadius: body * 0.2237, yRadius: body * 0.2237)

        // Soft drop shadow under the tile.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        NSColor(calibratedWhite: 0.07, alpha: 1).setFill()
        squircle.fill()
        ctx.restoreGState()

        // Obsidian body: deep near-black with a faint cool lift at the top.
        NSGraphicsContext.saveGraphicsState()
        squircle.addClip()
        NSGradient(colors: [NSColor(calibratedRed: 0.135, green: 0.145, blue: 0.175, alpha: 1),
                            NSColor(calibratedRed: 0.045, green: 0.050, blue: 0.065, alpha: 1)])!
            .draw(in: rect, angle: -90)
        // Gentle top sheen.
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.07), NSColor.white.withAlphaComponent(0)])!
            .draw(in: NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2), angle: -90)
        NSGraphicsContext.restoreGraphicsState()

        // Hairline edge.
        NSColor.white.withAlphaComponent(0.10).setStroke()
        squircle.lineWidth = 2
        squircle.stroke()

        // The emblem: white Sculpted Arch V, optically centred.
        let box = body * 0.62
        let origin = NSPoint(x: rect.midX - box / 2, y: rect.midY - box / 2 - body * 0.005)
        let glyph = SculptedArch.path(origin: origin, size: box)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        NSColor.white.setFill()
        glyph.fill()
        ctx.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        glyph.addClip()
        NSGradient(colors: [NSColor.white, NSColor(calibratedWhite: 0.80, alpha: 1)])!
            .draw(in: glyph.bounds, angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    static func png(pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        draw(pixels: pixels)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// Writes a complete `.iconset` folder (feed it to `iconutil -c icns`).
    @discardableResult
    static func writeIconset(to dir: URL) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let entries: [(String, Int)] = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                                        ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
                                        ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
        for (name, px) in entries {
            guard let d = png(pixels: px), (try? d.write(to: dir.appendingPathComponent(name + ".png"))) != nil else { return false }
        }
        return true
    }
}
