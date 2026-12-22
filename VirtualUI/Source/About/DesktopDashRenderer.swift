import Foundation
import Metal

struct DesktopDashRenderer {
    let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let atlas: DashAtlas

    init(device: MTLDevice) async throws {
        guard let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        commandQueue = queue
        let library = try device.makeDefaultLibrary(bundle: .virtualUI)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = DesktopDash.title
        descriptor.vertexFunction = library.makeFunction(name: "dashVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "dashFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try await device.makeRenderPipelineState(descriptor: descriptor)
        atlas = try DashAtlas(device: device)
    }

    func encode(_ game: DesktopDash, into texture: MTLTexture, using buffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = texture
        color.loadAction = .dontCare
        color.storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        var scene = DashScene(sizes: atlas.sizes)
        scene.draw(game)
        var uniforms = SIMD4(Float(DesktopDash.width), Float(DesktopDash.height), Float(game.distance), Float(DesktopDash.ground))
        let size = MemoryLayout.size(ofValue: uniforms)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: size, index: 1)
        encoder.setFragmentBytes(&uniforms, length: size, index: 1)
        let night = game.phase == .crashed ? game.night.rounded() : game.night
        var sunset = Float(DesktopDash.width) * Float(1 - night)
        encoder.setFragmentBytes(&sunset, length: MemoryLayout<Float>.size, index: 2)
        encoder.setFragmentTexture(atlas.texture, index: 0)
        scene.quads.withUnsafeBytes { bytes in
            encoder.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.quads.count)
    }
}

/// One instanced draw, back to front. Each quad occupies 16 bytes, matching DesktopDash::Quad.
private struct DashScene {
    struct Quad {
        let destination: SIMD4<Int16>
        let sprite: SIMD4<Int16>

        init(x: Int, y: Int, width: Int, height: Int, tile: Int, columns: Int = 1, rows: Int = 1, wag: Int = 0) {
            destination = SIMD4(Int16(x), Int16(y), Int16(width), Int16(height))
            sprite = SIMD4(Int16(tile), Int16(columns), Int16(rows), Int16(wag))
        }
    }

    let sizes: [SIMD2<Int>]
    var quads = [Quad]()
    private let middle = DesktopDash.width / 2

    mutating func draw(_ game: DesktopDash) {
        let floor = DesktopDash.ground
        let width = DesktopDash.width
        let height = DesktopDash.height
        quads.reserveCapacity(96)
        quads.append(Quad(x: 0, y: 0, width: width, height: height, tile: -1, columns: width, rows: height))

        for i in 0..<3 {
            let drift = Int(game.time * 6 + game.distance * 0.06)
            let x = (i * 143 + 100 + 430 - drift % 430) % 430 - 42
            stamp(.cloud, x: x, y: [124, 145, 108][i], scale: i == 1 ? 1 : 2)
        }

        stamp(.disk, x: 13, y: 9)
        text(String(format: "%05d KB", min(game.score, 99_999)), x: 34, y: 8)
        stamp(.cup, x: 254, y: 9)
        text(String(format: "%05d", min(game.best, 99_999)), x: 278, y: 8)

        let twinkle = Int(game.time * 4) % 2
        for obstacle in game.obstacles {
            let x = Int(obstacle.x.rounded())
            let tile: DashTile = switch obstacle.hazard {
            case .bomb: .bomb
            case .sadMac: .sadMac
            case .trash: .trash
            }
            let size = sizes[tile.rawValue]
            stamp(tile, x: x - size.x, y: floor - size.y * 2, scale: 2)
            if obstacle.hazard == .bomb && twinkle == 1 {
                stamp(.sparkle, x: x + 8, y: floor - 35)
            }
            if obstacle.hasDisk && game.phase != .crashed {
                let y = floor - 109 + Int(3 * sin(game.time * 5))
                stamp(.disk, x: x - 12, y: y, scale: 2)
                stamp(.sparkle, x: x + 13, y: y - 5 + twinkle * 7)
            }
        }

        let x = DesktopDash.playerX
        let airborne = game.elevation > 0
        let poseIndex = Int(game.distance / 12) % 4
        let pose: DashTile = if airborne {
            .leap
        } else if game.phase == .running {
            [.clarus, .gallop, .clarus, .tucked][poseIndex]
        } else {
            .clarus
        }
        let feet = floor - Int(game.elevation.rounded())
        if airborne {
            let halfWidth = 18 - Int(game.elevation / 9)
            for dx in stride(from: -halfWidth, to: halfWidth, by: 4) {
                box(x: x + dx, y: floor - 2, width: 2, height: 2)
            }
        } else if game.phase == .running {
            for i in 0..<3 {
                let offset = (Int(game.distance / 2) + 9 * i) % 26
                box(x: x - 22 - offset, y: floor - offset / 3 - i * 2, width: 4 - i, height: 2)
            }
        }
        stamp(pose, x: x - 26, y: feet - sizes[pose.rawValue].y * 2, scale: 2, flip: true, wag: twinkle)
        if let pickup = game.pickupTime, game.time - pickup < 0.5 {
            let rise = Int((game.time - pickup) * 54)
            text("+\(DesktopDash.diskBonus)", x: x - 23, y: 76 - rise)
            stamp(.sparkle, x: x + 26, y: 85 - rise)
        }

        switch game.phase {
        case .ready:
            text("MOOF!", x: middle - 81, y: 57, scale: 6)
            stamp(.sparkle, x: 45, y: 69, scale: 2)
            stamp(.sparkle, x: 289, y: 69, scale: 2)
            stamp(.sparkle, x: 72, y: 51 + twinkle * 3)
            stamp(.sparkle, x: 267, y: 94 - twinkle * 3)
        case .running:
            break
        case .crashed:
            // A miniature System error box, complete with an offset ink shadow.
            panel(x: 44, y: 52, width: 260, height: 84)
            stamp(.sadMac, x: 64, y: 77, scale: 2)
            text("DISK ERROR!", x: 112, y: 70)
            text("\(min(game.score, 99_999)) KB SAVED", x: 112, y: 102)
            stamp(.sparkle, x: x - 22, y: feet - 57)
            stamp(.sparkle, x: x - 7, y: feet - 63, scale: 2)
        }

        panel(x: 78, y: 263, width: 84, height: 27)
        text("SPACE", x: 91, y: 270)
        text(game.phase == .crashed ? "TO RETRY" : "TO JUMP", x: 178, y: 270)
    }

    private mutating func stamp(_ tile: DashTile, x: Int, y: Int, scale: Int = 1, flip: Bool = false, wag: Int = 0) {
        let padding = tile.padding
        let size = sizes[tile.rawValue] &+ SIMD2(repeating: 2 * padding)
        quads.append(Quad(x: x - padding * scale, y: y - padding * scale,
                          width: size.x * scale, height: size.y * scale, tile: tile.rawValue,
                          columns: flip ? -size.x : size.x, rows: size.y, wag: wag))
    }

    private mutating func box(x: Int, y: Int, width: Int, height: Int, fill: DashTile = .black) {
        quads.append(Quad(x: x, y: y, width: width, height: height, tile: fill.rawValue))
    }

    private mutating func panel(x: Int, y: Int, width: Int, height: Int) {
        box(x: x + 3, y: y + 3, width: width, height: height)
        box(x: x, y: y, width: width, height: height)
        box(x: x + 2, y: y + 2, width: width - 4, height: height - 4, fill: .white)
    }

    private mutating func text(_ string: String, x: Int, y: Int, scale: Int = 2) {
        for (i, letter) in string.enumerated() where DashAtlas.font[letter] != nil {
            quads.append(Quad(x: x + i * 6 * scale, y: y, width: 5 * scale, height: 7 * scale,
                              tile: Int(letter.asciiValue!), columns: 5, rows: 7))
        }
    }
}
