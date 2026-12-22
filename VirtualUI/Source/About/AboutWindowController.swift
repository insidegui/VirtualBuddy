import AppKit
import Metal
import VirtualCore

@MainActor
public final class AboutWindowController: NSWindowController, NSWindowDelegate {
    private static var presented: AboutWindowController?

    public static func show() {
        let controller = presented ?? AboutWindowController()
        presented = controller
        controller.showWindow(nil)
        controller.content.updatePlayback()
    }

    private let content = TimeWarpView()

    private init() {
        let window = TimeWarpWindow(contentRect: content.bounds, styleMask: [.titled, .closable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.title = "About VirtualBuddy"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isRestorable = false
        window.animationBehavior = .none
        window.contentView = content
        window.center()
        super.init(window: window)
        window.delegate = self

        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityChanged),
                                                         name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                         object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func accessibilityChanged() {
        content.reset()
    }

    public func windowDidChangeOcclusionState(_ notification: Notification) {
        content.updatePlayback()
    }

    public func windowDidChangeBackingProperties(_ notification: Notification) {
        content.updatePlayback()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        if content.timeline.phase == .playing { content.updatePlayback() }
    }

    public func windowDidResignKey(_ notification: Notification) {
        if content.timeline.phase == .playing { content.updatePlayback() }
    }

    public func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        content.stop()
        Self.presented = nil
    }

    public override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow: content.closeGuest()
        case .rightArrow: content.advance(manually: true)
        default: super.keyDown(with: event)
        }
    }
}

private final class TimeWarpWindow: NSWindow {
    // Intercept plain Space before a focused button can consume it. Leave system
    // shortcuts and Space in every other era to the normal responder chain.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == " ",
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let content = contentView as? TimeWarpView,
           content.timeline.canPlay || content.timeline.phase == .playing {
            if !event.isARepeat { content.handleSpace() }
            return
        }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        if let content = contentView as? TimeWarpView, content.timeline.phase == .playing {
            content.closeGuest()
        } else if let content = contentView as? TimeWarpView, content.timeline.era != .present || content.timeline.isAnimating {
            content.reset()
        } else {
            performClose(sender)
        }
    }
}

@MainActor
final class TimeWarpView: NSView {
    private let panes = TimeWarp.Era.allCases.map { TimeWarpPane(era: $0, bundle: .main) }
    private let wormhole = WormholeView(frame: TimeWarp.Era.present.frame)
    private let cursor = TimeWarpPixelImage(image: NSImage(resource: .timeWarpCursor))
    private var game: DesktopDashView? {
        didSet {
            oldValue?.stop()
            panes[TimeWarp.Era.monochrome.rawValue].setGame(game)
        }
    }
    private let build = Bundle.main.vbBuild
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var idleTime: TimeInterval = 0
    private var stopped = false
    private(set) var timeline = TimeWarp()

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: TimeWarp.Era.present.frame)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("About VirtualBuddy")
        for pane in panes {
            pane.portal.target = self
            pane.portal.action = #selector(travel)
            pane.closeButton.target = self
            pane.closeButton.action = #selector(closeGuest)
            addSubview(pane)
        }
        let host = panes[0]
        host.addSubview(wormhole, positioned: .below, relativeTo: host.portal)
        wormhole.onReady = { [weak self] in self?.updatePlayback() }

        cursor.setFrameSize(NSSize(width: 19.5, height: 30))
        addSubview(cursor)
        displayFrame()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Inactive panes are still drawn around the edges of the current guest.
    override func accessibilityChildren() -> [Any]? {
        panes[timeline.era.rawValue].accessibilityChildren()
    }

    @objc private func travel() {
        advance(manually: NSApp.currentEvent?.modifierFlags.contains(.option) == true)
    }

    func advance(manually: Bool) {
        guard game == nil else { return }
        timeline.advance(manually: manually, reduceMotion: reduceMotion)
        updatePlayback()
    }

    func handleSpace() {
        if let game {
            if game.phase != .running { lastTimestamp = nil }
            game.jump()
            configureClock()
        } else if timeline.canPlay, let device = MTLCreateSystemDefaultDevice() {
            let view = DesktopDashView(device: device)
            timeline.startGame()
            game = view
            view.onFailure = { [weak self] in self?.closeGuest() }
            updatePlayback()
        }
    }

    @objc func closeGuest() {
        if game != nil {
            game = nil
            timeline.finishGame(reduceMotion: reduceMotion)
        } else {
            timeline.closeGuest(reduceMotion: reduceMotion)
        }
        updatePlayback()
    }

    func reset() {
        if game != nil { game = nil }
        timeline = TimeWarp()
        updatePlayback()
    }

    func stop() {
        stopped = true
        game?.stop()
        displayLink?.invalidate()
        displayLink = nil
    }

    func updatePlayback() {
        guard !stopped else { return }
        let visible = window?.occlusionState.contains(.visible) == true
        lastTimestamp = nil
        guard visible else {
            displayLink?.isPaused = true
            return
        }
        displayFrame()
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        configureClock()
    }

    private func configureClock() {
        if let game {
            let waiting = game.phase == .ready
            displayLink?.isPaused = window?.isKeyWindow != true || game.phase == .crashed || (waiting && reduceMotion)
            let rate: Float = waiting ? 15 : 60
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: min(24, rate), maximum: rate, preferred: rate)
            return
        }
        let idle = timeline.phase == .idle
        displayLink?.isPaused = reduceMotion || (idle && (timeline.era != .present || !wormhole.isReady))
        let rate: Float = timeline.isAnimating ? 60 : 30
        displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: rate, preferred: rate)
    }

    @objc private func step(_ link: CADisplayLink) {
        let delta = max(0, link.timestamp - (lastTimestamp ?? link.timestamp))
        lastTimestamp = link.timestamp
        if let game {
            game.step(delta)
            if game.phase == .crashed { configureClock() }
            return
        }
        let phase = timeline.phase
        if timeline.era == .present { idleTime += delta }
        timeline.tick(delta)
        if phase != timeline.phase { configureClock() }

        if phase == .idle && timeline.phase == .idle {
            wormhole.render(time: idleTime, dive: 0, homecoming: 1, build: build)
        } else if phase != .lingering || timeline.phase != .lingering {
            displayFrame()
        }
    }

    private func displayFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let current = panes[timeline.era.rawValue]
        let entering = timeline.phase == .entering
        let closing = timeline.phase == .closing
        let returning = timeline.phase == .homecoming
        let arrival = entering ? smooth((timeline.elapsed - TimeWarp.guestRevealDelay) / 0.6) : 1
        let departure = closing ? smooth(timeline.progress) : 0
        let welcome = returning && wormhole.isReady ? smooth((timeline.progress - 0.65) / 0.35) : 1
        let dive = entering ? smooth(timeline.elapsed / 0.79) : 0

        for pane in panes {
            let active = pane === current
            pane.isHidden = pane.era.rawValue > timeline.era.rawValue
            pane.isCurrent = active && (timeline.canNavigate || game != nil)
            pane.closeButton.cursorPressed = false

            let scale = active ? 0.035 + 0.965 * arrival - 0.925 * departure : 1
            let alpha = active ? min(1, arrival * 5) * (1 - departure) : 1
            transform(pane, scale: scale, alpha: alpha, pivot: 0.36)

            let leaving = entering && pane.era == timeline.era.previous
            let shrink = leaving ? smooth((dive - 0.1) / 0.48) : 0
            let zoom = 1 + 0.09 * sin(dive * .pi * 2) - shrink
            let iconScale = leaving ? max(0.01, zoom) : pane.era == .present ? max(0.01, welcome) : 1
            let iconAlpha = pane.era == .present && returning ? welcome : 1 - shrink
            transform(pane.portal, scale: iconScale, alpha: iconAlpha)
        }

        if timeline.era == .present || timeline.era == .aqua {
            let hidingHost = timeline.era == .aqua && closing && timeline.guidedReturn
            if hidingHost && wormhole.isReady { panes[0].portal.alphaValue = 0 }
            wormhole.render(time: idleTime, dive: dive,
                            homecoming: hidingHost ? 0 : returning ? timeline.progress : 1, build: build)
        }
        game?.step(0)
        positionCursor(on: current)
    }

    /// Scale a layer-backed AppKit view about a point without changing its layout or hit frame.
    private func transform(_ view: NSView, scale: CGFloat, alpha: CGFloat, pivot: CGFloat = 0.5) {
        view.alphaValue = alpha
        guard let layer = view.layer else { return }
        let dx = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let dy = (pivot - layer.anchorPoint.y) * layer.bounds.height
        layer.setAffineTransform(CGAffineTransform(translationX: dx * (1 - scale), y: dy * (1 - scale))
            .scaledBy(x: scale, y: scale))
    }

    private func positionCursor(on pane: TimeWarpPane) {
        let pointing = timeline.phase == .pointing
        cursor.isHidden = !timeline.guidedReturn || (!pointing && timeline.phase != .closing)
        guard !cursor.isHidden else { return }

        func closePoint(_ pane: TimeWarpPane) -> NSPoint {
            NSPoint(x: pane.frame.minX + pane.closeButton.frame.midX - 2,
                    y: pane.frame.minY + pane.closeButton.frame.midY - 2)
        }

        let movement = timeline.duration - 0.154
        let t = pointing ? min(1, timeline.elapsed / movement) : 1
        let target = closePoint(pane)
        let origin: NSPoint
        let progress: CGFloat
        if pane.era == .monochrome {
            let center = pane.era.artworkFrame
            let poke = smooth(t / 0.42)
            origin = NSPoint(x: pane.frame.midX + 45 * poke,
                             y: pane.frame.minY + center.midY - 13 + 34 * poke + 12 * sin(poke * .pi))
            progress = smooth((t - 0.56) / 0.44)
            cursor.alphaValue = min(1, t * 6)
        } else {
            origin = closePoint(panes[pane.era.next.rawValue])
            progress = smooth(t)
            cursor.alphaValue = 1
        }
        cursor.setFrameOrigin(NSPoint(x: origin.x + (target.x - origin.x) * progress,
                                      y: origin.y + (target.y - origin.y) * progress))
        pane.closeButton.cursorPressed = pointing && t == 1
    }

    private func smooth(_ value: CGFloat) -> CGFloat {
        let x = min(1, max(0, value))
        return x * x * (3 - 2 * x)
    }
}
