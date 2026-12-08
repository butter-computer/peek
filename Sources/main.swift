import Cocoa
import ServiceManagement

// Peek: in Mission Control, cover every window with a blurred card showing the app's
// icon and name. Needs no permissions.
//
// How it works (macOS 26+/27, where Mission Control lives in WindowManager):
//  - Trigger: a private window-server event (1508) fires the instant Mission Control
//    starts opening. A 1px "sentinel" window that Mission Control hides once fully open
//    is the fallback, and our "fully open" signal.
//  - While Mission Control is up, CGWindowList reports each window's *thumbnail* rect and
//    SLSGetWindowBounds its real frame. Every display frame we rescan all windows (so
//    desktop switches inside Mission Control are picked up) and pin a card on each.
//  - A card shows only where it can sit exactly on its window: it fades in over the
//    second half of a swipe while following its window, is fully on once the window has
//    landed, and hides while the window slides (desktop switch, drag), moves faster than
//    we can follow, is partly off screen, or is covered by another window.
//  - Cards are `.stationary` windows, which Mission Control leaves untouched and on top.

let debugOn = ProcessInfo.processInfo.environment["PEEK_DEBUG"] != nil
func debug(_ s: @autoclosure () -> String) {
    if debugOn { fputs(String(format: "%.3f ", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000)) + s() + "\n", stderr) }
}
let traceOn = ProcessInfo.processInfo.environment["PEEK_TRACE"] != nil
let skipOwners: Set<String> = ["WindowManager", "Dock", "Window Server", "Peek"]

func cgToCocoa(_ r: CGRect) -> NSRect {
    let h = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
}

func rect(_ info: [String: Any]) -> CGRect {
    guard let b = info[kCGWindowBounds as String] as? NSDictionary,
          let r = CGRect(dictionaryRepresentation: b) else { return .zero }
    return r
}


func isShield(_ info: [String: Any]) -> Bool {
    let owner = info[kCGWindowOwnerName as String] as? String ?? ""
    let layer = info[kCGWindowLayer as String] as? Int ?? 0
    return (info[kCGWindowName as String] as? String) == "ExposeShieldWindow" || (owner == "WindowManager" && layer == 19)
}

// MARK: - Window server events (private SkyLight API)

typealias CGSNotifyProc = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?) -> Void
@_silgen_name("CGSRegisterNotifyProc")
func CGSRegisterNotifyProc(_ proc: CGSNotifyProc, _ type: UInt32, _ ctx: UnsafeMutableRawPointer?) -> Int32

@_silgen_name("SLSMainConnectionID") func SLSMainConnectionID() -> Int32
// A window's real frame. During Mission Control, CGWindowList reports the scaled
// thumbnail instead, so comparing the two tells us how far into the animation we are.
@_silgen_name("SLSGetWindowBounds")
func SLSGetWindowBounds(_ cid: Int32, _ wid: UInt32, _ rect: UnsafeMutablePointer<CGRect>) -> Int32

let missionControlEvent: CGSNotifyProc = { _, _, _, _ in
    if Thread.isMainThread {
        Peek.shared?.missionControlToggled()
    } else {
        DispatchQueue.main.async { Peek.shared?.missionControlToggled() }
    }
}

// MARK: - Trackpad (private MultitouchSupport)
// Only used to tell a swipe (fingers down: cards follow the windows) from a keyboard or
// click close (no fingers: cards go at once).

typealias MTDeviceRef = UnsafeMutableRawPointer
typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
@_silgen_name("MTDeviceCreateList") func MTDeviceCreateList() -> Unmanaged<CFArray>?
@_silgen_name("MTRegisterContactFrameCallback") func MTRegisterContactFrameCallback(_ d: MTDeviceRef, _ cb: MTContactCallback)
@_silgen_name("MTDeviceStart") func MTDeviceStart(_ d: MTDeviceRef, _ mode: Int32) -> Int32
@_silgen_name("MTDeviceStop") func MTDeviceStop(_ d: MTDeviceRef) -> Int32

/// Written on the multitouch thread, read on main.
nonisolated(unsafe) var rawFingerCount: Int32 = 0
nonisolated(unsafe) var fingerFrameAt: CFTimeInterval = 0
private var trackpads: [AnyObject] = []

/// Fingers touching a trackpad now. A trackpad reports frames continuously while touched,
/// so a count that hasn't been refreshed lately (device asleep, disconnected) is stale: 0.
var fingerCount: Int32 {
    CACurrentMediaTime() - fingerFrameAt < 0.3 ? rawFingerCount : 0
}

/// (Re)attach to every trackpad. Safe to call again after sleep or a trackpad reconnects.
func startTrackpadWatch() {
    for d in trackpads { _ = MTDeviceStop(Unmanaged.passUnretained(d).toOpaque()) }
    trackpads = []
    rawFingerCount = 0
    guard let list = MTDeviceCreateList()?.takeRetainedValue() as? [AnyObject] else { return }
    trackpads = list
    for d in list {
        let ref = Unmanaged.passUnretained(d).toOpaque()
        MTRegisterContactFrameCallback(ref, { _, _, n, _, _ in
            rawFingerCount = n
            fingerFrameAt = CACurrentMediaTime()
            return 0
        })
        _ = MTDeviceStart(ref, 0)
    }
}

// MARK: - Overlay

// Behind-window blur with our own radius. This is the same CABackdropLayer that
// NSVisualEffectView uses internally (which is locked to radius 30), built directly.
let blurRadius: CGFloat = 8

func makeBlurView() -> NSView {
    guard let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type,
          let filterClass = NSClassFromString("CAFilter") as? NSObject.Type else {
        let v = NSVisualEffectView()          // fallback: stock (heavier) blur
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }
    func filter(_ type: String, _ values: [String: Any]) -> NSObject? {
        let f = filterClass.perform(NSSelectorFromString("filterWithType:"), with: type)?.takeUnretainedValue() as? NSObject
        for (k, v) in values { f?.setValue(v, forKey: k) }
        return f
    }
    let backdrop = backdropClass.init()
    backdrop.setValue(true, forKey: "windowServerAware")    // sample what's behind the window
    backdrop.setValue(0.5, forKey: "scale")                 // blur at half res: cheap, still sharp enough
    backdrop.filters = [
        filter("gaussianBlur", ["inputRadius": blurRadius, "inputNormalizeEdges": true]),
        filter("colorSaturate", ["inputAmount": 1.5]),
    ].compactMap { $0 }
    let v = NSView()
    v.wantsLayer = true
    v.layer = backdrop
    return v
}

final class CardView: NSView {
    private let blur = makeBlurView()
    private let dim = NSView()
    private let content = NSView()          // icon + name, scaled slightly as it fades in
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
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
        blur.autoresizingMask = [.width, .height]
        addSubview(blur)

        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        dim.autoresizingMask = [.width, .height]
        addSubview(dim)

        content.wantsLayer = true
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        icon.imageScaling = .scaleProportionallyUpOrDown
        content.addSubview(icon)

        name.textColor = .white
        name.alignment = .center
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        name.shadow = shadow
        content.addSubview(name)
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
        icon.image = img
        name.stringValue = text
        lastSize = .zero
        needsLayout = true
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
        blur.frame = b
        dim.frame = b
        content.frame = b
        applyReveal()
        layer?.cornerRadius = max(min(14, max(6, min(b.width, b.height) * 0.028)), 26 * windowScale)

        let side = min(128, max(32, min(b.width * 0.12, b.height * 0.2)))
        let fontSize = (side * 0.52).rounded()
        if name.font?.pointSize != fontSize {
            name.font = .systemFont(ofSize: fontSize, weight: .semibold)
        }
        let textH = ceil(fontSize * 1.25)
        let gap = side * 0.22
        let total = side + gap + textH
        let top = b.midY + total / 2
        icon.frame = NSRect(x: b.midX - side / 2, y: top - side, width: side, height: side)
        name.frame = NSRect(x: b.minX + 12, y: top - side - gap - textH, width: b.width - 24, height: textH)
    }
}

/// One per screen: a transparent, click-through window covering the whole screen that is
/// never moved or resized. Cards are views inside it. (Moving a window while Mission Control
/// is open makes macOS animate it to its new place, so cards visibly slid in from wherever
/// they were. Moving a view inside a window that stays put is instant.)
final class Stage {
    let window: NSWindow
    let root: NSView
    let frame: NSRect

    init(screen: NSScreen) {
        frame = screen.frame
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true          // clicks go straight to Mission Control
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        window.contentView = root
        window.setFrame(frame, display: false)
    }
}

/// A card and where it currently sits (screen coordinates). Starts invisible.
final class Overlay {
    let card = CardView(frame: .zero)
    private(set) var frame: NSRect = .zero
    private(set) weak var stage: Stage?

    init() {
        card.layer?.opacity = 0
    }

    var alpha: CGFloat = 0 {
        didSet {
            guard alpha != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            card.layer?.opacity = Float(alpha)
            CATransaction.commit()
        }
    }

    /// Put the card on `f` (screen coordinates) and draw it there. Instant: no animation.
    func place(_ f: NSRect, on stage: Stage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if self.stage !== stage {
            card.removeFromSuperview()
            stage.root.addSubview(card)
            self.stage = stage
        }
        card.frame = f.offsetBy(dx: -stage.frame.minX, dy: -stage.frame.minY)
        card.layoutSubtreeIfNeeded()
        card.displayIfNeeded()
        CATransaction.commit()
        frame = f
    }
}

// MARK: - Controller

/// One snapshot of a window while Mission Control is up.
struct Sample {
    let thumb: CGRect       // where Mission Control is drawing it right now
    let real: CGRect        // its actual frame
    let pid: pid_t
    let owner: String
}

/// Snap to whole points without growing the rect (`integral` rounds outward).
func pixelRect(_ r: NSRect) -> NSRect {
    let x = r.minX.rounded(), y = r.minY.rounded()
    return NSRect(x: x, y: y, width: r.maxX.rounded() - x, height: r.maxY.rounded() - y)
}

func nearlyEqual(_ a: NSRect, _ b: NSRect) -> Bool {
    abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.maxX - b.maxX) <= 2 && abs(a.maxY - b.maxY) <= 2
}

/// Top edge of a Cocoa (bottom-left origin) rect in CG (top-left origin) coordinates.
func cocoaToCGY(_ r: NSRect) -> CGFloat {
    (NSScreen.screens.first?.frame.height ?? 0) - r.maxY
}

func smoothstep(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

/// Sum of edge differences between two rects: a simple "how far apart" measure.
func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
    abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
}

final class Card {
    let overlay: Overlay
    var real: CGRect
    var thumb: CGRect
    var prevThumb: CGRect
    var sampleTime: CFTimeInterval
    var prevSampleTime: CFTimeInterval = 0
    var alpha: CGFloat = 0
    var everTransformed = false
    var gone = false
    var overlapped = false
    var onScreen = true
    var speed: CGFloat = 3000       // px/s, smoothed. Unknown at first, so assume moving.
    var stillFrames = 0             // samples in a row without any movement
    var exactStill = 0              // samples in a row with the exact same rect
    var moveSpeed: CGFloat = 3000   // px/s at the last sample that actually moved
    var contentAlpha: CGFloat = 0   // icon + name, on top of the blur (alpha)
    var full = false                // showing icon and name, not just the blur
    var placed: CGRect? = nil       // frame the hidden card was put and drawn at
    var placedTick = 0
    var sliding = false             // moving without changing size: desktop slide or drag
    var receding = false            // heading out of Mission Control (back to its real frame)
    var lastProgress: CGFloat = -1
    var hasFinal = false            // lastProgress measured against a known final spot
    var lastShow = false

    init(overlay: Overlay, sample: Sample, time: CFTimeInterval) {
        self.overlay = overlay
        real = sample.real
        thumb = sample.thumb
        prevThumb = sample.thumb
        sampleTime = time
    }

    func record(_ newThumb: CGRect, at t: CFTimeInterval) {
        exactStill = newThumb == thumb ? exactStill + 1 : 0
        prevThumb = thumb
        prevSampleTime = sampleTime
        thumb = newThumb
        sampleTime = t
        let dt = CGFloat(t - prevSampleTime)
        guard dt > 0.002 else { return }
        let dSize = max(abs(thumb.width - prevThumb.width), abs(thumb.height - prevThumb.height))
        let dPos = max(abs(thumb.minX - prevThumb.minX), abs(thumb.minY - prevThumb.minY))
        let d = max(dSize, dPos)
        if d > 0.5 { moveSpeed = d / max(dt, 0.006) }
        // Sub-perceptual creep (the tail of an animation, 1-2 px) counts as still; a card
        // already showing tolerates a little more so it doesn't flicker.
        let stillLimit: CGFloat = alpha > 0.5 ? 4 : 2.5
        // The window server often repeats a moving window's position once. That's a missing
        // measurement, not the window slowing down, so it doesn't lower the speed.
        if d >= stillLimit || stillFrames >= 1 {
            speed = d / dt > speed ? d / dt : speed + (d / dt - speed) * 0.35
        }
        if d < stillLimit {
            stillFrames += 1
        } else {
            stillFrames = 0
            sliding = dSize < 0.5
        }
    }

    /// Landed: hasn't moved for a few samples. After a slide (desktop switch, drag) the
    /// window server sometimes repeats a position before the next jump, so wait longer.
    var landed: Bool { stillFrames >= (sliding ? 6 : 3) }

    /// How far Mission Control has taken this window, 0 (its real frame) to 1 (its spot
    /// in Mission Control). Uses where the window ended up last time when we know it.
    func progress(final: CGRect?) -> CGFloat {
        guard real.width > 0 else { return 0 }
        if let f = final {
            let total = distance(real, f)
            if total > 20 { return min(1, distance(real, thumb) / total) }
        }
        let shrink = 1 - thumb.width / real.width
        let moved = hypot(thumb.midX - real.midX, thumb.midY - real.midY)
        return min(1, max(shrink / 0.3, moved / 400))
    }
}

final class Peek: NSObject, NSApplicationDelegate {
    private var sentinel: NSWindow!
    private var statusItem: NSStatusItem!
    private var pool: [Overlay] = []
    private var stages: [Stage] = []
    private var cards: [CGWindowID: Card] = [:]
    /// Where each window sat once Mission Control was fully open, keyed by window and
    /// valid while the window's real frame is unchanged. Lets cards fade in in step
    /// with the swipe instead of guessing.
    private var finals: [CGWindowID: (real: CGRect, thumb: CGRect)] = [:]
    private var displayLink: CADisplayLink?
    private var iconCache: [pid_t: NSImage] = [:]
    private var showing = false
    private var fullyOpen = false   // Mission Control finished opening and isn't closing
    /// Mission Control is at rest: fingers off the trackpad (while they're on, the user is
    /// still moving the windows) and every window has stopped. Deliberately not the
    /// fully-open signal: it can switch on with Mission Control closed or mid-swipe.
    private var settled: Bool { fingerCount < 2 && allLanded }
    private var allLanded = false
    private var lastTick: CFTimeInterval = 0
    private var tickCount = 0
    private var groupWaitSince: CFTimeInterval = 0
    private var searchGeneration = 0
    private var queryQueue = DispatchQueue(label: "peek.track", qos: .userInteractive)
    private var queryGeneration = 0
    private var queryInFlight = false
    private var sessionStart: CFTimeInterval = 0
    private var stuckChecks = 0       // failed health checks in a row
    private var lastEventAt: CFTimeInterval = 0
    private var missedOpenings = 0    // times the watchdog found Mission Control open unnoticed
    private var queryStartedAt: CFTimeInterval = 0
    private var shieldMissingSince: CFTimeInterval = 0
    private var closingSince: CFTimeInterval = 0   // a close (no swipe) was confirmed then
    private var closeEventAt: CFTimeInterval = 0   // open/close event awaiting confirmation
    private var lastMotion: CFTimeInterval = 0     // last time any window was moving
    private let cid = SLSMainConnectionID()
    fileprivate static weak var shared: Peek?

    func applicationDidFinishLaunching(_ n: Notification) {
        Peek.shared = self
        // Run as the launchd agent's copy (restarted if it ever dies); see Keeper.swift.
        guard takeOverOrHandOff() else { exit(0) }
        startHangWatch()
        setupStatusItem()
        setupSentinel()
        // Private SkyLight event 1508: posted the instant Mission Control starts opening
        // or closing (macOS 26+). The sentinel below is the fallback.
        let reg = CGSRegisterNotifyProc(missionControlEvent, 1508, nil)
        debug("launched, ws register=\(reg)")
        prewarm()
        startTrackpadWatch()

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.iconCache[app.processIdentifier] = nil
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.placeSentinel()
            self.finals.removeAll()
            if self.showing { self.end() }
            self.buildStages()
            self.reset("screens changed")
        }
        // Sleep, lock, display sleep or a user switch can stop the display link or the
        // trackpad mid-session. Start clean afterwards.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                startTrackpadWatch()
                self?.reset(n.name.rawValue)
            }
        }
        // Self-check twice a second (one window-list read, ~2 ms): Peek must never miss
        // Mission Control or stay stuck, whatever went wrong.
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.watchdog() }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        let look = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.lookout() }
        look.tolerance = 0.02
        RunLoop.main.add(look, forMode: .common)
    }

    /// End any session and look again for Mission Control (it may be open right now).
    private func reset(_ why: String) {
        debug("reset: \(why)")
        if showing { end() } else { search(maxAttempts: 40) }
    }

    private func watchdog() {
        let now = CACurrentMediaTime()
        // A window-list read that never came back (window server stall) would freeze every
        // card. Drop it and read on a fresh queue; its late answer is ignored.
        if queryInFlight && now - queryStartedAt > 1 {
            debug("watchdog: window query hung")
            queryGeneration += 1
            queryQueue = DispatchQueue(label: "peek.track.\(queryGeneration)", qos: .userInteractive)
            queryInFlight = false
        }
        guard showing else { return }
        // Frames stopped arriving (display link stalled, screen went away): recover.
        if now - lastTick > 0.5 { unhealthy("no frames for \(String(format: "%.1f", now - lastTick)) s"); return }
        // Mission Control can't be open without its shield.
        if !shieldIsUp() { reset("shield gone"); return }
        // Open, everything still, fingers off, windows to label, yet no card showing:
        // something is wedged. Start the session over; restart Peek if that keeps failing.
        if cards.values.contains(where: { $0.alpha > 0 }) { stuckChecks = 0; return }
        let labelable = cards.values.contains { c in
            !c.gone && c.onScreen && !c.overlapped && c.landed && distance(c.real, c.thumb) > 8
        }
        if labelable && now - sessionStart > 1.5 && now - lastMotion > 1 && fingerCount < 2 {
            unhealthy("Mission Control open but no cards")
        }
    }

    /// Ten times a second while idle (~0.2 ms each): is Mission Control open without us
    /// knowing? The opening event sometimes never comes (often the first one after launch).
    private func lookout() {
        guard !showing, shieldIsUp() else { return }
        let missed = CACurrentMediaTime() - lastEventAt > 0.3   // not just racing the event
        debug("lookout: Mission Control open, missed=\(missed)")
        search(maxAttempts: 1)
        guard missed else { return }
        missedOpenings += 1
        // Missing several in a row means our event hook died: start fresh.
        if missedOpenings >= 3 { missedOpenings = 0; restartFresh("missed Mission Control opening 3 times") }
    }

    /// Something's wrong in a session: start it over, and restart Peek if that doesn't help.
    private func unhealthy(_ why: String) {
        stuckChecks += 1
        debug("watchdog: \(why) (\(stuckChecks))")
        if stuckChecks >= 3 { stuckChecks = 0; restartFresh(why) }
        reset(why)
    }

    // MARK: Triggers

    private func setupSentinel() {
        // A 1px invisible window. Mission Control hides it once fully open and shows it
        // again the moment it starts closing: our "fully open" signal.
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        w.isOpaque = false
        w.backgroundColor = NSColor(white: 0, alpha: 0.01)
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        sentinel = w
        placeSentinel()
        w.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                                               name: NSWindow.didChangeOcclusionStateNotification, object: w)
    }

    private func placeSentinel() {
        guard let s = NSScreen.screens.first else { return }
        sentinel?.setFrameOrigin(NSPoint(x: s.frame.minX, y: s.frame.minY))
    }

    @objc private func occlusionChanged() {
        fullyOpen = !sentinel.occlusionState.contains(.visible)
        debug("occlusion fullyOpen=\(fullyOpen)")
        if fullyOpen && !showing { search(maxAttempts: 3) }
    }

    fileprivate func missionControlToggled() {
        let now = CACurrentMediaTime()
        lastEventAt = now
        debug("ws event, showing=\(showing) fingers=\(fingerCount) sinceMotion=\(String(format: "%.2f", now - lastMotion))")
        if !showing { missedOpenings = 0; search(maxAttempts: 125); return }   // up to 1 s for the shield
        // A session whose frames stopped is stale: this event is a new opening.
        if now - lastTick > 0.3 { reset("stale session"); return }
        // Probably closing. With no swipe in progress (keyboard, hot corner, clicking a
        // window) the windows zoom away faster than a card can follow, and this event comes
        // 0-25 ms before they move, so drop the cards now. The same event also ends a
        // desktop switch (Mission Control then drops its shield for a moment, so the next
        // window-list check tells them apart) and can mean reopening (closing(_:)).
        closeEventAt = now
    }

    /// Mission Control is closing without a swipe, so this card should go now. Fingers on
    /// the trackpad mean the user is driving it, so the windows themselves decide then.
    /// After the event a still window is held hidden for 80 ms to see if it starts to
    /// leave: if it doesn't (end of a desktop switch) or comes back (reopening) the hint
    /// lets go.
    private func closing(_ card: Card) -> Bool {
        guard closingSince > 0, fingerCount < 2 else { return false }
        let age = CACurrentMediaTime() - closingSince
        guard age < 0.4 else { return false }
        if card.landed { return age < 0.08 }
        return card.receding
    }

    // MARK: Session

    private func shieldIsUp() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains(where: isShield)
    }

    /// Wait for Mission Control's shield window, then start tracking.
    private func search(maxAttempts: Int, attempt: Int = 0, generation: Int? = nil) {
        if generation == nil { searchGeneration += 1 }
        let gen = generation ?? searchGeneration
        guard gen == searchGeneration, !showing else { return }
        if shieldIsUp() {
            debug("shield up after \(attempt) retries")
            begin()
        } else if attempt + 1 < maxAttempts {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in
                self?.search(maxAttempts: maxAttempts, attempt: attempt + 1, generation: gen)
            }
        }
    }

    private func begin() {
        showing = true
        shieldMissingSince = 0
        closingSince = 0
        closeEventAt = 0
        allLanded = false
        lastTick = CACurrentMediaTime()
        sessionStart = lastTick
        if stages.isEmpty { buildStages() }
        for st in stages { st.window.orderFrontRegardless() }   // empty and clear until cards show
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let link = screen?.displayLink(target: self, selector: #selector(tick(_:))) {
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        query()
    }

    private func end() {
        debug("end")
        showing = false
        displayLink?.invalidate(); displayLink = nil
        for card in cards.values { recycle(card) }
        cards.removeAll()
        for st in stages { st.window.orderOut(nil) }
        // Swiping down and straight back up can reopen Mission Control while we were still
        // winding down, with its "opening" event already spent. Keep looking briefly.
        search(maxAttempts: 75)
    }

    private func recycle(_ card: Card) {
        card.overlay.alpha = 0
        pool.append(card.overlay)
    }

    private func buildStages() {
        for st in stages { st.window.orderOut(nil) }
        stages = NSScreen.screens.map { Stage(screen: $0) }
    }

    private func stage(for f: NSRect) -> Stage {
        if stages.isEmpty { buildStages() }
        let c = NSPoint(x: f.midX, y: f.midY)
        return stages.first { $0.frame.contains(c) } ?? stages[0]
    }

    // MARK: Per-frame work

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - lastTick))
        lastTick = now
        tickCount += 1
        query()
        // A window-list query normally answers in ~3 ms. When the window server stalls
        // it, a transition is starting and we can't see where windows are going.
        let stalled = queryInFlight && now - queryStartedAt > 0.016

        // Which cards may show this frame. Cards appear together: the first ones wait until
        // every window that will get a card is ready, so they fade in as one.
        var ready: [CGWindowID: Bool] = [:]
        var allReady = true, anyVisible = false, anyReady = false
        for (wid, card) in cards {
            var r = isReady(card)
            if stalled && !(card.landed && allLanded) { r = false }      // can't see; don't guess
            // Mission Control's shield is missing (closing, or recreated after a desktop
            // switch): nothing new appears until it's back.
            if shieldMissingSince != 0 && card.alpha == 0 { r = false }
            ready[wid] = r
            if card.full { anyVisible = true }
            if r { anyReady = true }
            // (Overlap counts as "not ready yet": windows cross each other on the way in.)
            if !r && !card.gone && card.onScreen && card.everTransformed && !closing(card) {
                allReady = false
            }
        }
        // Don't wait forever for a window that never gets ready (one left covered by
        // another, say): after 150 ms the ready ones go ahead.
        if anyReady && !allReady && !anyVisible {
            if groupWaitSince == 0 { groupWaitSince = now }
            if now - groupWaitSince > 0.15 { allReady = true }
        } else {
            groupWaitSince = 0
        }

        var dead: [CGWindowID] = []
        for (wid, card) in cards {
            let r = ready[wid] ?? false
            let full = r && (anyVisible || allReady)
            // While windows swipe in, the blur alone starts appearing on them a little before
            // they arrive; the icon and name come once they've arrived.
            let pre = full ? 0 : approachBlur(card, stalled: stalled)
            if debugOn && full != card.lastShow {
                card.lastShow = full
                debug("card \(wid) show=\(full) ready=\(r) all=\(allReady) pre=\(String(format: "%.2f", pre)) still=\(card.stillFrames) v=\(Int(card.moveSpeed)) recede=\(card.receding) sliding=\(card.sliding) overlap=\(card.overlapped) onScreen=\(card.onScreen) settled=\(settled) closing=\(closing(card))")
            }
            let o = card.overlay
            let leaving = !full && (pre == 0 || card.contentAlpha > 0)
            if leaving {
                card.full = false
                if card.alpha > 0 && !card.gone {
                    // Leaving (swipe down, closing, desktop switch): fade out, still following
                    // the window so it goes with it. 100 ms when the window moves slowly
                    // (a finger swipe); quicker the faster it moves, so it never trails.
                    follow(card, link)
                    let moving = card.stillFrames == 0 ? card.moveSpeed : 0
                    // Closing by keyboard or click zooms windows away at once: go quickly too.
                    let duration = closing(card) ? 0.035 : 0.1 / max(1, moving / 700)
                    card.alpha = max(0, card.alpha - CGFloat(dt) / duration)
                } else {
                    card.alpha = 0                      // window gone or covered: at once
                }
                if card.alpha == 0 { card.placed = nil; card.contentAlpha = 0 }
            } else {
                let firstFrame = card.placed == nil
                if firstFrame {
                    // Step 1, still invisible: put the card on the window and draw it there.
                    o.alpha = 0
                    o.card.contentAlpha = 0
                    o.card.windowScale = card.real.width > 0 ? card.thumb.width / card.real.width : 0.5
                }
                follow(card, link)
                if firstFrame {
                    CATransaction.flush()
                    card.placedTick = tickCount
                }
                // Step 2, from the next frame on.
                if tickCount > card.placedTick {
                    let step = CGFloat(dt) / 0.07
                    if full {
                        // Arrived: blur to full and icon + name in (70 ms), all cards in step.
                        card.full = true
                        card.alpha = min(1, card.alpha + step)
                        card.contentAlpha = min(1, card.contentAlpha + step)
                    } else {
                        // Swiping in: the blur tracks how far the window has come.
                        card.alpha = pre > card.alpha ? min(pre, card.alpha + step) : pre
                    }
                }
            }
            if card.gone && card.alpha == 0 { o.alpha = 0; dead.append(wid); continue }
            if traceOn { debug(String(format: "D %.4f %u %.1f %.1f %.1f %.1f %.3f", link.targetTimestamp, wid, o.frame.minX, cocoaToCGY(o.frame), o.frame.width, o.frame.height, card.alpha)) }
            o.card.contentAlpha = card.contentAlpha
            o.alpha = card.alpha
        }
        for wid in dead {
            if let c = cards.removeValue(forKey: wid) { recycle(c) }
        }
    }

    /// How much blur a window swiping into Mission Control gets: none for most of the trip,
    /// rising to full as it nears its spot. Fingers may still be down.
    private func approachBlur(_ card: Card, stalled: Bool) -> CGFloat {
        guard !closing(card), !card.gone, card.everTransformed, card.onScreen, !card.overlapped,
              !card.receding, !card.sliding else { return 0 }
        if shieldMissingSince != 0 || stalled { return card.alpha }   // can't see: hold
        // Without a known final spot progress is a rough guess that reads low, so ramp sooner.
        var b = card.hasFinal ? smoothstep(0.3, 0.8, card.lastProgress)
                              : smoothstep(0.2, 0.55, card.lastProgress)
        // Moving too fast to sit on the window (a keyboard open mid-flight): hold back.
        if card.stillFrames == 0 { b *= 1 - min(1, max(0, (card.moveSpeed - 3000) / 2000)) }
        return b
    }

    /// Put the card on its window for the frame being drawn. While the window moves, lead
    /// the last sample to when this frame is shown so the card sits on the window.
    private func follow(_ card: Card, _ link: CADisplayLink) {
        var g = card.thumb
        let sdt = card.sampleTime - card.prevSampleTime
        if card.stillFrames == 0, card.prevSampleTime > 0, sdt > 0.004, sdt < 0.04 {
            let lead = min(0.017, max(0, link.targetTimestamp - card.sampleTime))
            let k = min(1.5, CGFloat(lead / sdt))
            g = CGRect(x: g.minX + (g.minX - card.prevThumb.minX) * k,
                       y: g.minY + (g.minY - card.prevThumb.minY) * k,
                       width: g.width + (g.width - card.prevThumb.width) * k,
                       height: g.height + (g.height - card.prevThumb.height) * k)
        }
        let f = pixelRect(cgToCocoa(g))
        let o = card.overlay
        // Keep a card on the screen it's on while it leaves (sliding off an edge).
        let st = card.placed != nil ? (o.stage ?? stage(for: f)) : stage(for: f)
        if o.frame != f || o.stage !== st { o.place(f, on: st) }
        card.placed = f
    }

    /// Whether this window's card may show now: its window is at rest in Mission Control,
    /// or in the last slow stretch of arriving there (the card then follows it in).
    private func isReady(_ card: Card) -> Bool {
        guard !closing(card), !card.gone, card.everTransformed, card.onScreen, !card.overlapped else { return false }
        // Fingers on the trackpad: the user may be moving the windows, so nothing new appears.
        // A card already showing stays until its window actually moves.
        // (Only the blur follows a finger swipe in; icon and name wait for the fingers.)
        if fingerCount >= 2 && !card.full { return false }
        // A window resting at its own frame (as at the end of closing) isn't in Mission
        // Control any more.
        guard card.lastProgress > 0.15 else { return false }
        if card.landed && allLanded {
            // At rest. Before first showing, be sure it really stopped, not just paused for
            // a frame or two mid-animation (the window server sometimes repeats a position).
            return card.alpha > 0 || card.placed != nil || (card.exactStill >= 4 && card.stillFrames >= (card.sliding ? 6 : 4))
        }
        // Arriving: slowing into its spot (not leaving, not a desktop slide or drag).
        // The blur goes first, so icon and name only once it's mostly up.
        return !card.receding && !card.sliding && card.moveSpeed < 600 && card.alpha >= 0.6
    }

    private func final(for wid: CGWindowID, _ card: Card) -> CGRect? {
        guard let f = finals[wid], distance(f.real, card.real) < 2 else { return nil }
        return f.thumb
    }

    /// Snapshot every on-screen window off the main thread (the window server can take
    /// 10-25 ms to answer while Mission Control starts), then apply on the main thread.
    private func query() {
        guard showing, !queryInFlight else { return }
        queryInFlight = true
        queryStartedAt = CACurrentMediaTime()
        let known = Dictionary(uniqueKeysWithValues: cards.map { ($0.key, $0.value.real) })
        let me = getpid()
        let cid = self.cid
        let gen = queryGeneration
        queryQueue.async { [weak self] in
            let t0 = CACurrentMediaTime()
            var samples: [CGWindowID: Sample] = [:]
            var shieldUp = false
            if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
                for info in list {
                    if isShield(info) { shieldUp = true; continue }
                    guard (info[kCGWindowLayer as String] as? Int) == 0,
                          let wid = info[kCGWindowNumber as String] as? CGWindowID,
                          let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                          (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { continue }
                    let owner = info[kCGWindowOwnerName as String] as? String ?? ""
                    if skipOwners.contains(owner) { continue }
                    let thumb = rect(info)
                    guard thumb.width >= 40, thumb.height >= 30 else { continue }
                    var real = known[wid] ?? .zero
                    if real == .zero { _ = SLSGetWindowBounds(cid, wid, &real) }
                    guard real.width >= 60, real.height >= 40 else { continue }
                    samples[wid] = Sample(thumb: thumb, real: real, pid: pid, owner: owner)
                }
            }
            if traceOn { debug(String(format: "Q %.4f %.2f", t0, (CACurrentMediaTime() - t0) * 1000)) }
            DispatchQueue.main.async {
                guard let self, gen == self.queryGeneration else { return }
                self.queryInFlight = false
                guard self.showing else { return }
                self.apply(samples, shieldUp: shieldUp, at: t0)
            }
        }
    }

    private func apply(_ samples: [CGWindowID: Sample], shieldUp: Bool, at t: CFTimeInterval) {
        if closeEventAt > 0 && t > closeEventAt {
            if shieldUp { closingSince = closeEventAt }   // shield stayed: really closing
            closeEventAt = 0
        }
        // Mission Control briefly recreates its shield after a desktop switch. Only treat
        // a missing shield as "closed" once it has stayed gone for a moment.
        if !shieldUp {
            if shieldMissingSince == 0 { shieldMissingSince = t }
            if t - shieldMissingSince > 0.1 { end() }
            return
        }
        if shieldMissingSince != 0 { closingSince = 0 }   // it was a desktop switch
        shieldMissingSince = 0
        let screens = NSScreen.screens.map { s -> CGRect in
            let h = NSScreen.screens.first?.frame.height ?? 0
            return CGRect(x: s.frame.minX, y: h - s.frame.maxY, width: s.frame.width, height: s.frame.height)
        }

        for (wid, s) in samples {
            if traceOn { debug(String(format: "S %.4f %u %.1f %.1f %.1f %.1f", t, wid, s.thumb.minX, s.thumb.minY, s.thumb.width, s.thumb.height)) }
            let card: Card
            if let c = cards[wid] {
                card = c
                card.gone = false
                card.record(s.thumb, at: t)
            } else {
                // New window (Mission Control opening, or a desktop switched in): start
                // invisible, exactly on the window.
                let o = pool.popLast() ?? Overlay()
                let app = NSRunningApplication(processIdentifier: s.pid)
                o.alpha = 0                                // placed only once its window rests
                o.card.configure(icon: icon(for: s.pid, app: app), name: app?.localizedName ?? s.owner)
                card = Card(overlay: o, sample: s, time: t)
                cards[wid] = card
            }
            let fin = final(for: wid, card)
            card.hasFinal = fin != nil
            var p = card.progress(final: fin)
            // Big windows barely shrink in Mission Control, so the guess above stays low for
            // them. At rest with fingers off, a window away from its own frame is in place.
            if fin == nil && settled && card.landed && distance(card.real, card.thumb) > 8 { p = 1 }
            if p > 0.2 { card.everTransformed = true }
            if card.lastProgress >= 0 {
                if p < card.lastProgress - 0.003 { card.receding = true }
                else if p > card.lastProgress + 0.003 { card.receding = false }
            }
            card.lastProgress = p
            if !card.landed { lastMotion = t }
            // Only cards whose window is (almost) entirely on a screen: windows sliding in
            // or out with a desktop switch are not.
            let a = s.thumb.width * s.thumb.height
            card.onScreen = screens.contains { sc in
                let i = sc.intersection(s.thumb)
                return !i.isNull && i.width * i.height >= 0.97 * a
            }
            // Remember where Mission Control put the window once it's fully open and still.
            if settled && card.landed && card.everTransformed {
                finals[wid] = (card.real, card.thumb)
            }
        }
        for (wid, card) in cards where samples[wid] == nil {
            card.gone = true          // left the screen (desktop switch, closed, minimized)
        }
        // A window partly covered by another (dragged over it, mid-slide) would get a card
        // drawn on top of the window covering it: hide those.
        let live = cards.filter { !$0.value.gone }
        for (wid, card) in live {
            let a = card.thumb
            card.overlapped = live.contains { other in
                guard other.key != wid else { return false }
                let i = a.intersection(other.value.thumb)
                return !i.isNull && i.width * i.height > 0.01 * a.width * a.height
            }
        }
        let visible = live.values.filter { $0.onScreen }
        allLanded = !visible.isEmpty && visible.allSatisfy { $0.landed }
    }

    private func icon(for pid: pid_t, app: NSRunningApplication?) -> NSImage? {
        if let i = iconCache[pid] { return i }
        let i = app?.icon
        iconCache[pid] = i
        return i
    }

    // Create overlay windows, their backing stores and blur up front so the first
    // swipe after launch is as fast as every other one.
    private func prewarm() {
        buildStages()
        guard let st = stages.first else { return }
        st.window.orderFrontRegardless()
        for i in 0..<10 {
            let o = Overlay()
            o.card.configure(icon: NSApp.applicationIconImage, name: "Peek")
            o.place(NSRect(x: st.frame.minX + CGFloat(i) * 10, y: st.frame.minY, width: 400, height: 300), on: st)
            pool.append(o)
        }
        st.window.displayIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.showing else { return }
            for st in self.stages { st.window.orderOut(nil) }
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            iconCache[app.processIdentifier] = app.icon
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: "Peek")
        let menu = NSMenu()
        menu.addItem(withTitle: "Peek: swipe up to label windows", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        login.state = agentInstalled ? .on : .off
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Peek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func toggleLogin(_ item: NSMenuItem) {
        // On: launchd runs Peek from now on (at login, and again if it ever dies).
        // Off: not at the next login; this session carries on as it is.
        agentWanted = !agentInstalled
        if agentWanted {
            installAgent()
            if !launchedByLaunchd { launchctl("kickstart", "gui/\(getuid())/\(agentLabel)") }  // takes over
        } else {
            removeAgent()
        }
        item.state = agentInstalled ? .on : .off
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = Peek()
app.delegate = delegate
app.run()
