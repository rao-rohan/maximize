import AppKit
import SnapCore

extension Look {
    /// The liquid looks are Apple's own material, which came with macOS 26.
    static var available: [Look] {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { return Look.allCases }
        #endif
        return [.frosted, .paper, .solid]
    }
    var usable: Look { Look.available.contains(self) ? self : .frosted }
    var name: String {
        switch self {
        case .liquid: String(localized: "Liquid")
        case .clear: String(localized: "Clear")
        case .frosted: String(localized: "Frosted")
        case .smoke: String(localized: "Smoke")
        case .paper: String(localized: "Paper")
        case .solid: String(localized: "Solid")
        }
    }
    func titleFont(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        guard self == .paper, let serif = font.fontDescriptor.withDesign(.serif) else { return font }
        return NSFont(descriptor: serif, size: size) ?? font
    }
}

/// A rounded surface made of the chosen look. Put subviews in `content`.
@MainActor
final class GlassView: NSView {
    let content = NSView()
    private var setRadius: (CGFloat) -> Void = { _ in }
    var radius: CGFloat { didSet { if radius != oldValue { setRadius(radius) } } }

    init(look: Look, radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        let look = look.usable
        switch look {
        case .smoke: appearance = NSAppearance(named: .darkAqua)
        case .paper: appearance = NSAppearance(named: .aqua)
        default: break
        }
        let surface = makeSurface(look)
        surface.autoresizingMask = [.width, .height]
        surface.frame = bounds
        addSubview(surface)
        setRadius(radius)
    }

    required init?(coder: NSCoder) { nil }

    private func makeSurface(_ look: Look) -> NSView {
        content.autoresizingMask = [.width, .height]
        #if compiler(>=6.2)
        if #available(macOS 26, *), [.liquid, .clear, .smoke].contains(look) {
            let glass = NSGlassEffectView()
            glass.style = look == .clear ? .clear : .regular
            if look == .smoke { glass.tintColor = NSColor(white: 0.05, alpha: 0.55) }
            glass.contentView = content
            setRadius = { [weak glass] in glass?.cornerRadius = $0 }
            return glass
        }
        #endif
        // A shadow separates these from what is behind; the system glass brings its own.
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -5)
        let surface: NSView
        if look == .frosted {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            surface = effect
        } else {
            surface = Fill(look == .paper ? NSColor(srgbRed: 0.98, green: 0.96, blue: 0.91, alpha: 1) : .windowBackgroundColor)
        }
        surface.wantsLayer = true
        surface.addSubview(content)
        content.frame = surface.bounds
        setRadius = { [weak self, weak surface] r in
            surface?.layer?.cornerRadius = r
            surface?.layer?.cornerCurve = .continuous
            surface?.layer?.masksToBounds = true
            surface?.layer?.borderWidth = 0.5
            surface?.layer?.borderColor = NSColor(white: 0.5, alpha: 0.35).cgColor
            (surface as? NSVisualEffectView)?.maskImage = Self.mask(r)
            self?.needsLayout = true
        }
        return surface
    }

    override func layout() {
        super.layout()
        if layer?.shadowOpacity ?? 0 > 0 {
            let r = min(radius, bounds.width / 2, bounds.height / 2)
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        }
    }

    /// Behind-window blur ignores layer corners, so it needs a stretchable mask.
    private static func mask(_ r: CGFloat) -> NSImage {
        let side = 2 * r + 1
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }

    private final class Fill: NSView {
        private let color: NSColor
        init(_ color: NSColor) { self.color = color; super.init(frame: .zero); wantsLayer = true }
        required init?(coder: NSCoder) { nil }
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = color.cgColor }
    }
}
