import AppKit

enum GlodanceAppearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "시스템"
        case .light: return "라이트"
        case .dark: return "다크"
        }
    }
    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Native utility windows resolve their background on every appearance change.
class NativeWindowSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

enum ShutterTheme: String, CaseIterable {
    case hologram, pink, spring, sky, neon
    var title: String {
        switch self {
        case .hologram: return "홀로그램"
        case .pink: return "분홍색"
        case .spring: return "봄빛초록색"
        case .sky: return "하늘색"
        case .neon: return "네온"
        }
    }
}

extension Notification.Name {
    static let shutterThemeChanged = Notification.Name("ShutterThemeChanged")
}

/// Shared palette for the main window, statistics and floating toolbar.
/// Full-screen blocking covers deliberately do not use these surfaces.
enum HoloTheme {
    private(set) static var current: ShutterTheme = .hologram
    private(set) static var appearance: GlodanceAppearance = .system
    private static var allowsPersistence = false
    private static var colorCache: [String:NSColor] = [:]
    static let preferenceKey = "shutterAppearanceThemeV1"
    static let appearancePreferenceKey = "glodanceAppearanceModeV1"

    static func configure(safeMode: Bool) {
        allowsPersistence = !safeMode
        current = safeMode ? .hologram : ShutterTheme(rawValue: UserDefaults.standard.string(forKey: preferenceKey) ?? "") ?? .hologram
        appearance = safeMode ? .system : GlodanceAppearance(rawValue: UserDefaults.standard.string(forKey: appearancePreferenceKey) ?? "") ?? .system
        applyNativeAppearance()
    }

    static func setAppearance(_ mode: GlodanceAppearance, persist: Bool) {
        appearance = mode
        if persist && allowsPersistence { UserDefaults.standard.set(mode.rawValue, forKey: appearancePreferenceKey) }
        // AppKit propagates this only to this application's windows and controls.
        applyNativeAppearance()
        NotificationCenter.default.post(name: .shutterThemeChanged, object: nil)
    }

    static func setTheme(_ theme: ShutterTheme, persist: Bool) {
        current = theme
        if persist && allowsPersistence { UserDefaults.standard.set(theme.rawValue, forKey: preferenceKey) }
        applyNativeAppearance()
        NotificationCenter.default.post(name: .shutterThemeChanged, object: nil)
    }

    private static func applyNativeAppearance() {
        // Neon is designed on a dark canvas. Preserve the selected appearance
        // so leaving this theme restores the user's previous native controls.
        NSApp.appearance = current == .neon ? NSAppearance(named: .darkAqua) : appearance.nativeAppearance
    }

    private static func color(_ light: UInt32, _ dark: UInt32) -> NSColor {
        let key = "\(light)-\(dark)"
        if let cached = colorCache[key] { return cached }
        let result = NSColor(name: NSColor.Name("Shutter-" + key)) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        colorCache[key] = result
        return result
    }

    private static func choose(_ hologram: (UInt32,UInt32), _ pink: (UInt32,UInt32), _ spring: (UInt32,UInt32), _ sky: (UInt32,UInt32), _ neon: UInt32) -> NSColor {
        let pair: (UInt32,UInt32)
        switch current {
        case .hologram: pair = hologram
        case .pink: pair = pink
        case .spring: pair = spring
        case .sky: pair = sky
        case .neon: pair = (neon, neon)
        }
        return color(pair.0, pair.1)
    }

    static var ink: NSColor { choose((0x393346,0xf3eff9),(0x49333f,0xfaeaf3),(0x35472f,0xedf4e7),(0x304857,0xeaf3fc),0xedf0ff) }
    static var secondary: NSColor { choose((0x766b83,0xb9aec9),(0x846676,0xc7adbd),(0x6d7c63,0xb5c4a8),(0x687e8c,0xa9c1d3),0xafbbd7) }
    static var background: NSColor { choose((0xfaf9ff,0x292631),(0xfff9fc,0x30242b),(0xfbfdf6,0x282e24),(0xf7fcff,0x222c35),0x040e24) }
    static var panel: NSColor { choose((0xfcfbff,0x28262f),(0xfffcfd,0x2d252a),(0xfdfff9,0x272d25),(0xfbfdff,0x242b33),0x09172d) }
    static var line: NSColor { choose((0xddd9eb,0x4c415d),(0xf0d7e3,0x624252),(0xdce7cb,0x4d6041),(0xd5e8f4,0x3e5d70),0x24324b) }
    static var track: NSColor { choose((0xece9f6,0x40384e),(0xf8e4ee,0x4b3340),(0xe8f0dc,0x3b4832),(0xe1f0fa,0x314858),0x162740) }
    static var accent: NSColor { choose((0x9770b9,0xcbafe7),(0xd45e96,0xf1a3c9),(0x729c51,0xb0cd90),(0x4c99c4,0x96cbeb),0xff38a7) }
    static var onButton: NSColor { choose((0x4d385d,0x382144),(0x653348,0x4c213a),(0x3f5b31,0x2a4020),(0x2d5975,0x213f56),0xffd7ee) }
    static var secondaryAccent: NSColor { current == .neon ? color(0x33dcf6,0x33dcf6) : accent }
    static var valueAccent: NSColor { current == .neon ? color(0xf5e66c,0xf5e66c) : accent }
    static var statisticsAccent: NSColor { current == .neon ? color(0xaa91ed,0xaa91ed) : accent }
    static var buttonOutline: NSColor { current == .neon ? color(0x8b3b70,0x8b3b70) : line }
    static var dialTick: NSColor { current == .neon ? color(0x263a54,0x263a54) : line }
    static var dialMajorTick: NSColor { current == .neon ? color(0x55718e,0x55718e) : secondary }

    static var colors: [NSColor] {
        switch current {
        case .hologram: return tarotColors
        case .pink: return [color(0xec81ae,0xf1a4c5), color(0xde72a4,0xed97c1), color(0xf4accb,0xf6c6dd)]
        case .spring: return [color(0x8bbb67,0xb5d595), color(0x9ac978,0xbedb9c), color(0xc5db97,0xd4e4ae)]
        case .sky: return [color(0x75bce4,0x9fd2ee), color(0x8ac7e8,0xa9d9ef), color(0xb5def0,0xbfe7f5)]
        case .neon: return [accent,accent]
        }
    }
    static var buttonColors: [NSColor] {
        switch current {
        case .hologram: return tarotColors
        case .pink: return [color(0xf5c5d9,0xeeb2d0),color(0xf9dbe7,0xe8b8d3)]
        case .spring: return [color(0xd8eaba,0xc1dba2),color(0xe8f1ce,0xd0dfad)]
        case .sky: return [color(0xc7e5f8,0xaed4f1),color(0xd9f0fa,0xb9e0f0)]
        case .neon: return [color(0x391d38,0x391d38),color(0x391d38,0x391d38)]
        }
    }
    static var backgroundColors: [NSColor] {
        switch current {
        case .hologram: return [color(0xfff7fc,0x322833),color(0xf5f2ff,0x2e2a3b),color(0xf0fafb,0x26343a),color(0xfff5f9,0x342934)]
        case .pink: return [color(0xfffafb,0x31252c),color(0xfff3f8,0x352631)]
        case .spring: return [color(0xfffef7,0x2c3024),color(0xf3faec,0x263326)]
        case .sky: return [color(0xfafcff,0x282e38),color(0xeffaff,0x24333c)]
        case .neon: return [color(0x040e24,0x040e24),color(0x040e24,0x040e24)]
        }
    }
    // Tarot Table's original pastel material, shared by every holographic control.
    // The material stays pale in both appearances; only the surrounding UI adapts.
    static let tarotStops: [CGFloat] = [0, 0.27, 0.49, 0.70, 0.90, 1]
    private static let tarotRGB: [UInt32] = [0xefb6d6, 0xd7c4f2, 0xc1dcf2, 0xbde7df, 0xf3dbe7, 0xefb6d6]
    static let tarotColors: [NSColor] = tarotRGB.map { value in
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private static let tarotGradient = NSGradient(colors: tarotColors, atLocations: tarotStops, colorSpace: .sRGB)!
    private static let foilStops: [CGFloat] = [0, 0.30, 0.39, 0.44, 0.48, 0.53, 0.59, 0.66, 1]
    private static let foilColors: [NSColor] = [
        .clear, .clear,
        NSColor(srgbRed: 0xed / 255.0, green: 0xab / 255.0, blue: 0xd5 / 255.0, alpha: 0.11),
        NSColor(srgbRed: 0xbc / 255.0, green: 0xa4 / 255.0, blue: 0xf0 / 255.0, alpha: 0.19),
        NSColor.white.withAlphaComponent(0.70),
        NSColor(srgbRed: 0xb6 / 255.0, green: 0xec / 255.0, blue: 0xdf / 255.0, alpha: 0.22),
        NSColor(srgbRed: 0xb1 / 255.0, green: 0xd9 / 255.0, blue: 0xf5 / 255.0, alpha: 0.10),
        .clear, .clear
    ]
    private static let foilGradient = NSGradient(colors: foilColors, atLocations: foilStops, colorSpace: .sRGB)!

    /// Paint one material in a shared coordinate field, then reveal only the supplied shape.
    /// A caller with several bars uses their union or the same converted field for every mark.
    static func fillHologram(_ path: NSBezierPath, field: NSRect, phase: Double, animated: Bool = true) {
        guard field.width > 0, field.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let rise = min(field.height * 0.25, field.width * 0.18)
        tarotGradient.draw(from: NSPoint(x: field.minX, y: field.midY - rise), to: NSPoint(x: field.maxX, y: field.midY + rise), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        if animated {
            // The broad translucent sheet enters completely from the left and exits on
            // the right. Both ends of the loop are transparent, with no reverse sweep.
            let width = max(1, field.width * 3.4)
            let position = CGFloat(min(1, max(0, phase)))
            let centerX = field.minX - field.width * 0.72 + position * field.width * 2.56
            let skew = min(field.height * 0.65, field.width * 0.22)
            let start = NSPoint(x: centerX - width * 0.48, y: field.midY - skew)
            let end = NSPoint(x: start.x + width, y: field.midY + skew)
            foilGradient.draw(from: start, to: end, options: [])
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A cached conic material rotates beneath the unchanged remaining-time mask.
    /// Its repeated first/last pink color avoids a visible seam at twelve o'clock.
    static func fillHologramDial(in rect: NSRect, phase: Double) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: CGFloat(phase) * .pi * 2)
        context.interpolationQuality = .high
        context.draw(dialMaterial, in: NSRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
        context.restoreGState()
    }
    private static let dialMaterial: CGImage = {
        let size = 512
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let colors = tarotColors.map { $0.usingColorSpace(.sRGB)! }
        for y in 0..<size {
            for x in 0..<size {
                let angle = atan2(Double(y) - Double(size) / 2, Double(x) - Double(size) / 2) + .pi / 2
                let position = CGFloat((angle / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1))
                let index = min(colors.count - 2, max(0, (tarotStops.firstIndex(where: { $0 > position }) ?? (colors.count - 1)) - 1))
                let mix = (position - tarotStops[index]) / (tarotStops[index + 1] - tarotStops[index])
                let a = colors[index], b = colors[index + 1]
                let distance = min(abs(position - 0.48), 1 - abs(position - 0.48))
                let shine = pow(max(0, 1 - distance / 0.19), 2) * 0.70
                let channels = [a.redComponent + (b.redComponent - a.redComponent) * mix,
                                a.greenComponent + (b.greenComponent - a.greenComponent) * mix,
                                a.blueComponent + (b.blueComponent - a.blueComponent) * mix]
                let offset = (y * size + x) * 4
                for component in 0..<3 { pixels[offset + component] = UInt8(min(255, max(0, (channels[component] * (1 - shine) + shine) * 255)).rounded()) }
                pixels[offset + 3] = 255
            }
        }
        let data = Data(pixels) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }()
    static func fill(_ path: NSBezierPath, angle: CGFloat = 0) {
        if current == .hologram { fillHologram(path, field: path.bounds, phase: 0, animated: false) }
        else { gradient(colors, path: path, angle: angle) }
    }
    static func fillBackground(_ path: NSBezierPath) { gradient(backgroundColors, path: path, angle: -45) }
    static func fillButton(_ path: NSBezierPath) {
        if current == .hologram { fillHologram(path, field: path.bounds, phase: 0, animated: false) }
        else { gradient(buttonColors, path: path, angle: 0) }
    }
    private static func gradient(_ colors: [NSColor], path: NSBezierPath, angle: CGFloat) {
        let resolved = colors.map { $0.usingColorSpace(.sRGB) ?? $0 }
        if let gradient = NSGradient(colors: resolved) { gradient.draw(in: path, angle: angle) }
        else { colors[0].setFill(); path.fill() }
    }
}

final class ShutterSegmentedControl: NSSegmentedControl {
    enum NeonStyle { case standard, timer, statistics }
    var neonStyle: NeonStyle = .standard { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard segmentCount > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        if !isEnabled { NSGraphicsContext.current?.cgContext.setAlpha(0.55) }
        let track = bounds.insetBy(dx: 0.5, dy: 0.5)
        let neonTimer = HoloTheme.current == .neon && neonStyle == .timer
        let neonStatistics = HoloTheme.current == .neon && neonStyle == .statistics
        if neonTimer {
            HoloTheme.line.setFill()
            NSRect(x: track.minX, y: isFlipped ? track.maxY - 1 : track.minY, width: track.width, height: 1).fill()
        } else {
            HoloTheme.track.setFill()
            NSBezierPath(roundedRect: track, xRadius: 8, yRadius: 8).fill()
        }
        let segmentWidth = track.width / CGFloat(segmentCount)
        for index in 0..<segmentCount {
            let segment = NSRect(x: track.minX + CGFloat(index) * segmentWidth, y: track.minY, width: segmentWidth, height: track.height)
            let selected = isSelected(forSegment: index)
            if selected && neonTimer {
                HoloTheme.accent.setFill()
                NSRect(x: segment.minX + 20, y: isFlipped ? segment.maxY - 2 : segment.minY, width: max(1, segment.width - 40), height: 2).fill()
            } else if selected {
                let panel = NSBezierPath(roundedRect: segment.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
                (neonStatistics ? HoloTheme.statisticsAccent.withAlphaComponent(0.16) : HoloTheme.panel).setFill(); panel.fill()
                if !neonStatistics { HoloTheme.line.setStroke(); panel.lineWidth = 0.5; panel.stroke() }
            }
            let title = (label(forSegment: index) ?? "") as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: selected ? .medium : .regular),
                .foregroundColor: selected && neonTimer ? HoloTheme.accent : (selected && neonStatistics ? HoloTheme.statisticsAccent : (neonTimer || neonStatistics ? HoloTheme.secondary : HoloTheme.ink))
            ]
            let textSize = title.size(withAttributes: attributes)
            title.draw(at: NSPoint(x: segment.midX - textSize.width / 2, y: segment.midY - textSize.height / 2), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
