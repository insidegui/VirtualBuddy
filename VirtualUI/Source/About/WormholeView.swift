import AppKit
import Metal
import OSLog
import QuartzCore

/// The host window and the time travel sequence share one display link.
@MainActor
final class WormholeView: NSView {
    private let metalLayer = CAMetalLayer()
    private var renderer: WormholeRenderer?
    private var preparation: Task<Void, Never>?

    var onReady: (() -> Void)?
    var isReady: Bool { renderer != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = metalLayer
        wantsLayer = true
        isHidden = true

        guard let device = MTLCreateSystemDefaultDevice() else { return }
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preparation = Task { [weak self] in
            do {
                let renderer = try await WormholeRenderer(device: device)
                guard !Task.isCancelled, let self else { return }
                self.renderer = renderer
                self.onReady?()
            } catch {
                let logger = Logger(subsystem: VirtualUIConstants.subsystemName, category: "TimeWarp")
                logger.error("Could not prepare the wormhole: \(error, privacy: .public)")
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        preparation?.cancel()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func render(time: TimeInterval, dive: CGFloat, homecoming: CGFloat, build: Int) {
        guard let renderer else { return }

        let size = convertToBacking(bounds).size
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }
        guard let drawable = metalLayer.nextDrawable(),
              let commandBuffer = renderer.commandQueue.makeCommandBuffer() else { return }

        let frame = SIMD4(Float(time), Float(dive), Float(homecoming), Float(max(1, build)))
        renderer.encode(frame: frame, into: drawable.texture, using: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        isHidden = false
    }
}

struct WormholeRenderer {
    let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice) async throws {
        guard let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        commandQueue = queue

        let library = try device.makeDefaultLibrary(bundle: .virtualUI)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "VirtualBuddy Wormhole"
        descriptor.vertexFunction = library.makeFunction(name: "timeWarpVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "timeWarpFragment")

        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.destinationRGBBlendFactor = .one
        color.destinationAlphaBlendFactor = .one
        pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
    }

    func encode(frame: SIMD4<Float>, into texture: MTLTexture, using commandBuffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.loadAction = .clear
        color.clearColor = MTLClearColorMake(0, 0, 0, 0)
        color.storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        encoder.setRenderPipelineState(pipeline)
        var uniforms = frame
        encoder.setVertexBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 0)
        // Sky, ellipses, orbital arcs, background stars, and one spark per build.
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: 1 + 173 + 5 + 198 + Int(frame.w))
    }
}
