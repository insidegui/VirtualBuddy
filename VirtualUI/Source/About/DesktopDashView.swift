import AppKit
import Metal
import OSLog

/// Drawn by the About window's display link only while the one-bit guest is active.
@MainActor
final class DesktopDashView: NSView {
    private let metalLayer = CAMetalLayer()
    private var renderer: DesktopDashRenderer?
    private var preparation: Task<Void, Never>?
    private let audio = DesktopDashSound()
    private var game = DesktopDash()

    var onFailure: (() -> Void)?
    var phase: DesktopDash.Phase { game.phase }

    init(device: MTLDevice) {
        super.init(frame: .zero)
        layer = metalLayer
        wantsLayer = true
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(DesktopDash.title)
        setAccessibilityHelp("Press Space to jump over obstacles and collect disks. Close the one-bit window to return.")
        Task { [audio] in await audio?.prepare() }
        preparation = Task { [weak self] in
            do {
                let renderer = try await DesktopDashRenderer(device: device)
                guard let self, !Task.isCancelled else { return }
                self.renderer = renderer
                self.step(0)
            } catch {
                guard !Task.isCancelled else { return }
                let logger = Logger(subsystem: VirtualUIConstants.subsystemName, category: "TimeWarp")
                logger.error("Could not prepare Clarus Dash: \(error, privacy: .public)")
                self?.onFailure?()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func jump() {
        if phase != .running { setAccessibilityValue("Running") }
        if let sound = game.jump() { play(sound) }
    }

    private func play(_ sound: DesktopDash.Sound) {
        Task { [audio] in await audio?.play(sound) }
    }

    func stop() {
        preparation?.cancel()
        Task { [audio] in await audio?.stop() }
    }

    func step(_ delta: TimeInterval) {
        guard let renderer else { return }
        let size = convertToBacking(bounds).size
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
        guard let drawable = metalLayer.nextDrawable(),
              let buffer = renderer.commandQueue.makeCommandBuffer() else { return }

        if let sound = game.step(delta) {
            play(sound)
            if phase == .crashed {
                setAccessibilityValue("Game over. \(game.score) KB saved. Press Space to retry.")
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
        renderer.encode(game, into: drawable.texture, using: buffer)
        buffer.present(drawable)
        buffer.commit()
    }
}
