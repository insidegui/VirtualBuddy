import AppKit

extension TimeWarp.Era {
    var frame: NSRect {
        switch self {
        case .present: NSRect(x: 0, y: 0, width: 410, height: 406)
        case .aqua: NSRect(x: 10, y: 31, width: 390, height: 374)
        case .platinum: NSRect(x: 20, y: 56, width: 370, height: 348)
        case .monochrome: NSRect(x: 30, y: 81, width: 350, height: 322)
        }
    }

    var artworkFrame: NSRect {
        let top: CGFloat
        let height: CGFloat
        switch self {
        case .present: (top, height) = (0, 277)
        case .aqua: (top, height) = (24, 211)
        case .platinum: (top, height) = (24, 192)
        case .monochrome: (top, height) = (21, 169)
        }
        return NSRect(x: 0, y: top, width: frame.width, height: height)
    }

    var name: String {
        switch self {
        case .present: "VirtualBuddy"
        case .aqua: "Aqua"
        case .platinum: "Platinum"
        case .monochrome: "One-bit Mac"
        }
    }

    @MainActor
    func font(size: CGFloat, bold: Bool = false) -> NSFont {
        let fallback = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let family: String
        switch self {
        case .present: return fallback
        case .aqua: family = "Lucida Grande"
        case .platinum: family = "Geneva"
        case .monochrome: family = "Monaco"
        }
        guard let font = NSFont(name: family, size: size) else { return fallback }
        return bold ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
    }
}

@MainActor
final class TimeWarpPane: NSView {
    let era: TimeWarp.Era
    let portal: TimeWarpButton
    let closeButton: TimeWarpButton
    private let repositoryButton: TimeWarpButton
    private let version: NSTextField
    private var game: DesktopDashView?

    var isCurrent = false {
        didSet {
            guard oldValue != isCurrent else { return }
            updateControls()
        }
    }

    override var isFlipped: Bool { true }

    init(era: TimeWarp.Era, bundle: Bundle) {
        self.era = era
        portal = TimeWarpButton(era: era, kind: .portal)
        closeButton = TimeWarpButton(era: era, kind: .close)
        repositoryButton = TimeWarpButton(era: era, kind: .repository)
        version = NSTextField(labelWithString: "Version \(bundle.vbShortVersionString)  (\(bundle.vbBuild))")

        super.init(frame: era.frame)

        wantsLayer = true
        layer?.cornerRadius = era == .aqua ? 12 : era == .platinum ? 3 : 0
        layer?.masksToBounds = true
        if era != .present {
            layer?.borderWidth = 1
            layer?.borderColor = (era == .aqua ? NSColor.warp(0x788ba6) : .black).cgColor
            addSubview(closeButton)
        }

        portal.frame = era.artworkFrame
        addSubview(portal)

        let title = NSTextField(labelWithString: "VirtualBuddy")
        title.textColor = era == .present ? .warp(0xf9f7ff) : .black
        switch era {
        case .present:
            title.font = .systemFont(ofSize: 32, weight: .bold)
        case .aqua:
            title.font = era.font(size: 25, bold: true)
        case .platinum:
            title.font = .boldSystemFont(ofSize: 24)
        case .monochrome:
            let wordmark = TimeWarpPixelImage(image: NSImage(resource: .timeWarpWordmark))
            wordmark.frame = NSRect(x: bounds.midX - 91, y: 192, width: 182, height: 26)
            wordmark.setAccessibilityLabel("VirtualBuddy")
            addSubview(wordmark)
        }
        let isHost = era == .present
        if era != .monochrome {
            addCentered(title, at: isHost ? 295 : era == .aqua ? 250 : 238)
        }

        version.font = era.font(size: 13)
        version.textColor = isHost ? .warp(0xd4cdec) : .black
        version.setAccessibilityLabel("Version \(bundle.vbShortVersionString), build \(bundle.vbBuild)")
        let versionY: CGFloat = switch era {
        case .present: 329
        case .aqua: 278
        case .platinum: 264
        case .monochrome: 233
        }
        addCentered(version, at: versionY)
        if bundle.vbBuildType == .betaDebug || bundle.vbBuildType == .betaRelease {
            addBetaBadge()
        }

        let copyright = NSTextField(labelWithString: bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "")
        copyright.font = era.font(size: era == .monochrome ? 11 : 11.5)
        copyright.textColor = isHost ? .warp(0xceccd6) : .black
        addCentered(copyright, at: isHost ? 370 : bounds.maxY - 26)

        repositoryButton.target = self
        repositoryButton.action = #selector(openRepository)
        addSubview(repositoryButton)
        if isHost {
            copyright.frame.origin.x += 41
            repositoryButton.frame = NSRect(x: copyright.frame.minX - 93, y: 354, width: 74, height: 32)
            let divider = NSView(frame: NSRect(x: copyright.frame.minX - 14, y: 362, width: 1, height: 16))
            divider.wantsLayer = true
            divider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.3).cgColor
            addSubview(divider)
        } else {
            repositoryButton.frame = NSRect(x: bounds.midX - 54, y: bounds.maxY - 72, width: 108, height: 34)
            closeButton.frame = NSRect(x: era == .aqua ? 5 : 2, y: 0, width: 22, height: era.artworkFrame.minY)
        }
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateControls() {
        closeButton.isEnabled = isCurrent
        portal.isEnabled = isCurrent && game == nil
        repositoryButton.isEnabled = isCurrent && game == nil
        version.isSelectable = isCurrent && game == nil
    }

    func setGame(_ game: DesktopDashView?) {
        self.game?.removeFromSuperview()
        self.game = game
        for view in subviews where view !== closeButton {
            view.isHidden = game != nil
        }
        if let game {
            let top = era.artworkFrame.minY
            game.frame = NSRect(x: 1, y: top, width: bounds.width - 2, height: bounds.height - top - 1)
            addSubview(game)
        }
        updateControls()
        needsDisplay = true
    }

    private func addBetaBadge() {
        let size = NSSize(width: 40, height: 15)
        let gap: CGFloat = 6
        version.frame.origin.x -= (size.width + gap) / 2
        let origin = NSPoint(x: version.frame.maxX + gap, y: round(version.frame.midY - size.height / 2))
        let badge = NSView(frame: NSRect(origin: origin, size: size))
        badge.wantsLayer = true
        badge.layer?.cornerRadius = era == .present || era == .aqua ? 5 : 0
        let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let label = NSTextField(labelWithString: "BETA")
        label.font = font
        label.alignment = .center
        let colors: (background: NSColor, text: NSColor) = switch era {
        case .present: (.warp(0x622514), .warp(0xffd990))
        case .aqua, .platinum: (.warp(0xffd55e), .black)
        case .monochrome: (.black, .white)
        }
        badge.layer?.backgroundColor = colors.background.cgColor
        label.textColor = colors.text
        label.sizeToFit()
        // The badge is unflipped. Center the capital letters, excluding the font's descenders.
        let baseline = round((size.height - font.capHeight) / 2)
        label.frame = NSRect(x: 0, y: baseline - label.lastBaselineOffsetFromBottom, width: size.width, height: label.frame.height)
        badge.addSubview(label)
        addSubview(badge)
    }

    private func addCentered(_ label: NSTextField, at y: CGFloat) {
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(x: round(bounds.midX - label.frame.midX), y: round(y - label.frame.midY)))
        addSubview(label)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isCurrent ? super.hitTest(point) : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        era.drawBackground(in: bounds, title: game == nil ? "About VirtualBuddy" : DesktopDash.title)
    }

    @objc private func openRepository() {
        NSWorkspace.shared.open(URL(string: "https://github.com/insidegui/VirtualBuddy")!)
    }
}

/// Preserve hard edges when scaling the one-bit wordmark and pointer on Retina displays.
final class TimeWarpPixelImage: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.imageInterpolation = .none
        image?.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

@MainActor
final class TimeWarpButton: NSButton {
    enum Kind { case portal, close, repository }

    let era: TimeWarp.Era
    private let kind: Kind
    private var tracking: NSTrackingArea?
    private var hovered = false {
        didSet {
            guard hovered != oldValue else { return }
            needsDisplay = true
            if kind == .portal { window?.invalidateCursorRects(for: self) }
        }
    }
    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled, kind == .portal, let window, window.isKeyWindow {
                // A new era can appear under a stationary pointer.
                hovered = containsIcon(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
            } else {
                hovered = false
            }
            window?.invalidateCursorRects(for: self)
        }
    }
    var cursorPressed = false {
        didSet { if cursorPressed != oldValue { needsDisplay = true } }
    }

    init(era: TimeWarp.Era, kind: Kind) {
        self.era = era
        self.kind = kind
        super.init(frame: .zero)
        isBordered = false
        title = ""
        switch kind {
        case .portal:
            setAccessibilityLabel(era == .monochrome ? "Let Buddy take you home" : "Travel to \(era.next.name)")
            setAccessibilityHelp("Option-click to explore one era at a time.")
            switch era {
            case .present: image = NSApp.applicationIconImage
            case .aqua: image = NSImage(resource: .timeWarpAqua)
            case .platinum: image = NSImage(resource: .timeWarpPlatinum)
            case .monochrome: image = NSImage(resource: .timeWarpMonochrome)
            }
        case .close:
            setAccessibilityLabel("Close \(era.name) guest")
        case .repository:
            setAccessibilityLabel("VirtualBuddy on GitHub")
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
        var rect = bounds
        if kind == .portal {
            options.insert(.mouseMoved)
            rect = era.iconRect(in: bounds)
        }
        let area = NSTrackingArea(rect: rect, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func containsIcon(at point: NSPoint) -> Bool {
        let rect = era.iconRect(in: bounds)
        guard let image, rect.contains(point) else { return false }
        if era == .platinum || era == .monochrome {
            let radius = rect.width * 0.2
            return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).contains(point)
        }
        // Ignore the transparent padding and rounded corners. Keep the resting footprint
        // even while enlarged, so the hover effect never widens its own trigger.
        let sample = NSRect(x: point.x, y: point.y, width: 1, height: 1)
        return image.hitTest(sample, withDestinationRect: rect, context: nil, hints: nil, flipped: isFlipped)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if kind == .portal {
            guard isEnabled, containsIcon(at: convert(point, from: superview)) else { return nil }
        }
        return super.hitTest(point)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = isEnabled && (kind != .portal || containsIcon(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseMoved(with event: NSEvent) {
        guard kind == .portal else { return super.mouseMoved(with: event) }
        hovered = isEnabled && containsIcon(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
    }

    override func resetCursorRects() {
        guard isEnabled else { return }
        switch kind {
        case .portal:
            // The rectangular cursor region is only active while over the icon silhouette.
            if hovered { addCursorRect(era.iconRect(in: bounds), cursor: .pointingHand) }
        case .repository: addCursorRect(bounds, cursor: .pointingHand)
        case .close: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = isHighlighted || cursorPressed
        switch kind {
        case .portal:
            guard let image else { return }
            let hover = hovered && isEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            era.drawPortal(image, in: bounds, hover: hover)
        case .close:
            era.drawCloseButton(in: bounds, pressed: highlighted, hovered: hovered)
        case .repository:
            era.drawRepositoryButton(in: bounds, pressed: highlighted, hovered: hovered)
        }
    }
}
