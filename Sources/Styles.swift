import Cocoa

// MARK: - Settings (menu bar)

enum CardStyle: String, CaseIterable {
    case clean, glass, pixel, sketch

    var title: String {
        switch self {
        case .clean: "Clean"
        case .glass: "Glass"
        case .pixel: "Pixelated"
        case .sketch: "Sketch"
        }
    }
}

/// What a card shows.
enum Show: String, CaseIterable {
    case both, icon, name
    var title: String {
        switch self {
        case .both: "Icon and Name"
        case .icon: "Icon Only"
        case .name: "Name Only"
        }
    }
}

enum Settings {
    static let changed = Notification.Name("PeekSettingsChanged")
    static let sizes: [(String, CGFloat)] = [("Small", 0.75), ("Medium", 1), ("Large", 1.3), ("Extra Large", 1.6)]
    static let blurs = [0, 25, 50, 75, 100]
    private static let d = UserDefaults.standard

    static var style: CardStyle {
        get {
            let raw = d.string(forKey: "style") ?? ""
            if raw == "iconOnly" || raw == "nameOnly" { return .clean }   // old setting, now Show
            return CardStyle(rawValue: raw) ?? .clean                      // also removed styles
        }
        set { d.set(newValue.rawValue, forKey: "style"); post() }
    }
    static var show: Show {
        get {
            if let s = Show(rawValue: d.string(forKey: "show") ?? "") { return s }
            switch d.string(forKey: "style") {                            // old setting
            case "iconOnly": return .icon
            case "nameOnly": return .name
            default: return .both
            }
        }
        set { d.set(newValue.rawValue, forKey: "show"); post() }
    }
    /// Icon and name size, times the normal size.
    static var size: CGFloat {
        get { d.object(forKey: "size") == nil ? 1 : CGFloat(d.double(forKey: "size")) }
        set { d.set(Double(newValue), forKey: "size"); post() }
    }
    /// Blur strength, 0-100 %. 25 % is the default (radius 8).
    static var blur: Int {
        get { d.object(forKey: "blur") == nil ? 25 : d.integer(forKey: "blur") }
        set { d.set(newValue, forKey: "blur"); post() }
    }
    static var blurRadius: CGFloat { CGFloat(blur) / 100 * 32 }
    private static func post() { NotificationCenter.default.post(name: changed, object: nil) }
}

// MARK: - Looks

/// Everything that makes one style look the way it does.
struct Look {
    enum Border { case none, solid(NSColor, CGFloat), dashed(NSColor, CGFloat) }

    var pixel = false                                    // pixel-art icon and pixel font
    var tint = NSColor.black.withAlphaComponent(0.32)   // over the blur
    var font: (CGFloat) -> NSFont = { .systemFont(ofSize: $0, weight: .semibold) }
    var fontScale: CGFloat = 0.52                        // of the icon's size
    var iconShadow = false
    var border = Border.none

    static func of(_ style: CardStyle) -> Look {
        var l = Look()
        switch style {
        case .clean:
            break
        case .glass:
            l.tint = NSColor.white.withAlphaComponent(0.08)
            l.border = .solid(NSColor.white.withAlphaComponent(0.45), 1.5)
            l.iconShadow = true
        case .pixel:
            l.pixel = true
        case .sketch:
            l.tint = NSColor.black.withAlphaComponent(0.38)
            l.font = { NSFont(name: "MarkerFelt-Wide", size: $0) ?? NSFont(name: "ChalkboardSE-Bold", size: $0) ?? .systemFont(ofSize: $0) }
            l.fontScale = 0.6
            l.border = .dashed(NSColor.white.withAlphaComponent(0.85), 2.5)
        }
        return l
    }
}

// MARK: - Pixel look

let pixelGrid = 32   // pixel icons are drawn on a 32x32 grid

/// The app icon squeezed onto a coarse grid with hard-edged alpha. Shown with nearest-
/// neighbour scaling it reads as pixel art.
func pixelIcon(_ img: NSImage) -> CGImage? {
    let g = pixelGrid
    guard let ctx = CGContext(data: nil, width: g, height: g, bitsPerComponent: 8, bytesPerRow: g * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: g, height: g))
    guard let data = ctx.data else { return nil }
    let px = data.bindMemory(to: UInt8.self, capacity: g * g * 4)
    for i in 0..<(g * g) {
        let a = Int(px[i * 4 + 3])
        if a < 110 { for c in 0..<4 { px[i * 4 + c] = 0 }; continue }   // hard edges
        for c in 0..<3 { px[i * 4 + c] = UInt8(min(255, Int(px[i * 4 + c]) * 255 / a)) }
        px[i * 4 + 3] = 255
    }
    return ctx.makeImage()
}

/// Text drawn at 10 px with all smoothing off in Monaco (a classic Mac bitmap-style font),
/// with a one-pixel dark drop shadow. Scaled up with nearest-neighbour it's a pixel font.
func pixelText(_ s: String) -> CGImage? {
    let font = NSFont(name: "Monaco", size: 10) ?? .monospacedSystemFont(ofSize: 10, weight: .regular)
    func line(_ color: NSColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
    }
    let fg = line(.white)
    var asc: CGFloat = 0, desc: CGFloat = 0
    let w = Int(ceil(CTLineGetTypographicBounds(fg, &asc, &desc, nil))) + 2
    let h = Int(ceil(asc + desc)) + 2
    guard w > 2, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setAllowsAntialiasing(false); ctx.setShouldAntialias(false)
    ctx.setAllowsFontSmoothing(false); ctx.setShouldSmoothFonts(false)
    ctx.setShouldSubpixelPositionFonts(false); ctx.setShouldSubpixelQuantizeFonts(false)
    ctx.textPosition = CGPoint(x: 1, y: ceil(desc)); CTLineDraw(line(NSColor(white: 0, alpha: 0.7)), ctx)
    ctx.textPosition = CGPoint(x: 0, y: ceil(desc) + 1); CTLineDraw(fg, ctx)
    return ctx.makeImage()
}

private var pixelIconCache: [ObjectIdentifier: CGImage] = [:]
private var pixelTextCache: [String: CGImage] = [:]

/// A layer-backed view showing a bitmap scaled up with hard pixel edges.
final class PixelView: NSView {
    var image: CGImage? { didSet { layer?.contents = image } }
    var imageSize: CGSize { image.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.magnificationFilter = .nearest
        layer?.minificationFilter = .nearest
        layer?.contentsGravity = .resize
    }
    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Card

final class CardView: NSView {
    private let blur = makeBlurView()
    private let dim = NSView()
    private let content = NSView()          // icon + name, scaled slightly as it fades in
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let pixIcon = PixelView()
    private let pixName = PixelView()
    private let dashes = CAShapeLayer()     // Sketch: the dashed outline
    private var appIcon: NSImage?
    private var nameText = ""
    private var look = Look.of(Settings.style)
    private var lastSize = NSSize.zero
    private var reveal: CGFloat = 1
    /// Thumbnail size / real window size, so the card's corners are at least as round as
    /// the window's own (macOS window corners are ~16-26 pt) and never poke outside it.
    var windowScale: CGFloat = 0.5 { didSet { if windowScale != oldValue { lastSize = .zero; needsLayout = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        blur.appearance = NSAppearance(named: .darkAqua)
        for v in [blur, dim, content] {
            v.wantsLayer = true
            v.autoresizingMask = [.width, .height]
            addSubview(v)
        }
        dashes.fillColor = nil
        layer?.addSublayer(dashes)

        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.wantsLayer = true
        name.alignment = .center
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        for v in [icon, name, pixIcon, pixName] { content.addSubview(v) }
        applyLook()
        NotificationCenter.default.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in
            self?.applySettings()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Opacity of the icon and name alone (the blur behind them is the card's own opacity).
    var contentAlpha: CGFloat = 1 {
        didSet {
            guard contentAlpha != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.layer?.opacity = Float(contentAlpha)
            CATransaction.commit()
        }
    }

    func configure(icon img: NSImage?, name text: String) {
        appIcon = img
        nameText = text
        applyLook()
    }

    /// Pick up a change made in the menu (style, show, size, blur), even mid-session.
    private func applySettings() {
        blur.layer?.filters = blurFilters(Settings.blurRadius)
        look = Look.of(Settings.style)
        applyLook()
    }

    /// Colours, icon, shadow and border for the current style and app.
    private func applyLook() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dim.layer?.backgroundColor = look.tint.cgColor
        icon.image = appIcon
        if look.pixel {
            if let img = appIcon {
                let k = ObjectIdentifier(img)
                if pixelIconCache[k] == nil { pixelIconCache[k] = pixelIcon(img) }
                pixIcon.image = pixelIconCache[k]
            } else {
                pixIcon.image = nil
            }
        }
        if let l = icon.layer {
            l.shadowColor = .black
            l.shadowOpacity = look.iconShadow ? 0.35 : 0
            l.shadowRadius = 10
            l.shadowOffset = CGSize(width: 0, height: -3)
        }
        // Border: solid on the card's own edge; dashed as a drawn outline.
        layer?.borderWidth = 0
        dashes.isHidden = true
        switch look.border {
        case .none: break
        case .solid(let c, let w): layer?.borderColor = c.cgColor; layer?.borderWidth = w
        case .dashed(let c, let w):
            dashes.isHidden = false
            dashes.strokeColor = c.cgColor
            dashes.lineWidth = w
            dashes.lineDashPattern = [NSNumber(value: Double(w * 4)), NSNumber(value: Double(w * 2.5))]
            dashes.lineCap = .round
        }
        lastSize = .zero
        needsLayout = true
    }

    private func setName(_ size: CGFloat) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakMode = .byTruncatingTail
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        name.attributedStringValue = NSAttributedString(string: nameText, attributes: [
            .font: look.font(size), .foregroundColor: NSColor.white, .paragraphStyle: p, .shadow: shadow,
        ])
    }

    /// 0...1 as the card fades in: the icon and name grow from 94% to full size.
    func setReveal(_ r: CGFloat) {
        let q = (r * 50).rounded() / 50
        guard q != reveal else { return }
        reveal = q
        applyReveal()
    }

    private func applyReveal() {
        let sc = 0.94 + 0.06 * reveal
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        var t = CATransform3DMakeTranslation(c.x, c.y, 0)
        t = CATransform3DScale(t, sc, sc, 1)
        t = CATransform3DTranslate(t, -c.x, -c.y, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.layer?.sublayerTransform = t
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        let b = bounds
        guard b.size != lastSize else { return }
        lastSize = b.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)   // follow the thumbnail exactly, no implicit tweening
        defer { CATransaction.commit() }
        for v in [blur, dim, content] { v.frame = b }
        applyReveal()
        let radius = max(min(14, max(6, min(b.width, b.height) * 0.028)), 26 * windowScale)
        layer?.cornerRadius = radius
        if !dashes.isHidden {
            let inset = dashes.lineWidth / 2 + 3
            dashes.frame = b
            dashes.path = CGPath(roundedRect: b.insetBy(dx: inset, dy: inset), cornerWidth: max(0, radius - 3),
                                 cornerHeight: max(0, radius - 3), transform: nil)
        }

        // Icon size: about an eighth of the card, times the size setting, never more
        // than fits.
        let k = Settings.size
        let side = min(128 * k, max(24, min(b.width * 0.12, b.height * 0.2) * k), min(b.width, b.height) * 0.45)
        for v in [icon, name, pixIcon, pixName] { v.isHidden = true }
        if look.pixel { layoutPixel(b, side: side, show: Settings.show) } else { layoutStack(b, side: side, show: Settings.show) }
    }

    /// Icon above the name, centred.
    private func layoutStack(_ b: NSRect, side: CGFloat, show: Show) {
        let showIcon = show != .name, showName = show != .icon
        let fontSize = (side * (showIcon ? look.fontScale : look.fontScale * 1.15)).rounded()
        setName(fontSize)
        let textH = ceil(fontSize * 1.3)
        let iconH = showIcon ? side : 0
        let gap = showIcon && showName ? side * 0.22 : 0
        let total = iconH + gap + (showName ? textH : 0)
        let top = b.midY + total / 2
        if showIcon {
            icon.isHidden = false
            icon.frame = NSRect(x: b.midX - side / 2, y: top - side, width: side, height: side)
        }
        if showName {
            name.isHidden = false
            name.frame = NSRect(x: b.minX + 12, y: top - iconH - gap - textH, width: b.width - 24, height: textH)
        }
    }

    /// Pixelated: icon on a 32x32 grid and a pixel font, one art pixel snapped to whole
    /// device pixels so the edges stay hard.
    private func layoutPixel(_ b: NSRect, side: CGFloat, show: Show) {
        let showIcon = show != .name, showName = show != .icon
        let scale = window?.backingScaleFactor ?? 2
        let px = max(1 / scale, (side / CGFloat(pixelGrid) * scale).rounded(.down) / scale)
        let iconSide = showIcon ? CGFloat(pixelGrid) * px : 0
        pixName.image = showName ? pixelNameImage(maxPixels: Int((b.width - 24) / px)) : nil
        let textSize = CGSize(width: pixName.imageSize.width * px, height: pixName.imageSize.height * px)
        let gap = showIcon && showName ? 3 * px : 0
        let total = iconSide + gap + textSize.height
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let top = snap(b.midY + total / 2)
        pixIcon.isHidden = !showIcon
        pixName.isHidden = !showName
        pixIcon.frame = NSRect(x: snap(b.midX - iconSide / 2), y: top - iconSide, width: iconSide, height: iconSide)
        pixName.frame = NSRect(x: snap(b.midX - textSize.width / 2), y: top - iconSide - gap - textSize.height,
                               width: textSize.width, height: textSize.height)
    }

    private func pixelNameImage(maxPixels: Int) -> CGImage? {
        // Monaco is monospaced (6 px a character at 10 px): shorten long names to fit.
        var text = nameText
        let maxChars = max(1, maxPixels / 6)
        if text.count > maxChars { text = String(text.prefix(max(1, maxChars - 1))) + "\u{2026}" }
        if let c = pixelTextCache[text] { return c }
        let img = pixelText(text)
        if pixelTextCache.count > 200 { pixelTextCache.removeAll() }
        pixelTextCache[text] = img
        return img
    }
}
