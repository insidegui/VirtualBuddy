import Metal
import Testing
@testable import VirtualUI

struct DesktopDashTests {
    @Test func onlyTapsJustBeforeTouchdownQueueAnotherJump() {
        var early = DesktopDash()
        early.jump()
        var late = early
        early.step(0.03)
        early.jump()
        for _ in 0..<7 {
            early.step(0.1)
            late.step(0.1)
        }
        late.jump()
        #expect(early.step(0.1) == nil)
        #expect(early.elevation == 0)
        #expect(late.step(0.1) == .jump)
        #expect(late.elevation > 0)
    }

    @Test func spaceJumpsOnceAndATimedLeapSavesTheDisk() {
        var game = DesktopDash()
        game.step(20)
        #expect(game.phase == .ready)
        #expect(game.distance == 0)
        #expect(game.jump() == .jump)
        for _ in 0..<24 { game.step(1.0 / 60) }
        #expect(game.elevation > 80)
        #expect(game.jump() == nil)
        for _ in 0..<45 { game.step(1.0 / 60) }
        #expect(game.elevation == 0)
        #expect(game.jump() == .jump)
        var cues: [DesktopDash.Sound] = []
        for _ in 0..<52 {
            if let cue = game.step(1.0 / 60) { cues.append(cue) }
        }
        #expect(cues == [.disk])
        #expect(game.phase == .running)
        #expect(game.disks == 1)
        #expect(game.score >= DesktopDash.diskBonus)
    }

    @Test func crashFreezesPlayAndRetryKeepsTheRecord() {
        var game = DesktopDash()
        game.jump()
        for _ in 0..<120 { game.step(1.0 / 60) }
        #expect(game.phase == .crashed)
        let score = game.score
        #expect(score > 0)
        game.step(10)
        #expect(game.score == score)
        #expect(game.jump() == .jump)
        #expect(game.phase == .running)
        #expect(game.score == 0)
        #expect(game.best == score)
    }

    @Test func aTimedJumpClearsEveryObstacleThroughNightfallAndTopSpeed() {
        var game = DesktopDash()
        game.jump()
        var sawNight = false
        var jumpsAtTopSpeed = 0
        for _ in 0..<(90 * 60) {
            if game.phase == .crashed { break }
            let takeoff = game.speed * DesktopDash.jumpDuration / 2
            if game.elevation == 0, game.obstacles.contains(where: {
                (0..<takeoff).contains($0.x - Double(DesktopDash.playerX))
            }) {
                game.jump()
                if game.speed == 246 { jumpsAtTopSpeed += 1 }
            }
            game.step(1.0 / 60)
            sawNight = sawNight || game.night == 1
        }
        #expect(game.phase == .running)
        #expect(sawNight)
        #expect(jumpsAtTopSpeed > 30)
    }

    @Test func effectsHaveHeadroomAndSilentEndpoints() {
        for cue in DesktopDash.Sound.allCases {
            let samples = DesktopDashSound.samples(for: cue, rate: 44_100)
            #expect(samples.first == 0)
            #expect(samples.last == 0)
            #expect(samples.contains { abs($0) > 0.05 })
            #expect(samples.allSatisfy { abs($0) < 0.15 })
        }
    }

    @Test func metalDrawsOneBitArtAndMovesClarusAboveTheGround() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try await DesktopDashRenderer(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
            width: DesktopDash.width, height: DesktopDash.height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        func draw(_ game: DesktopDash) async throws -> [UInt32] {
            let buffer = try #require(renderer.commandQueue.makeCommandBuffer())
            renderer.encode(game, into: texture, using: buffer)
            buffer.commit()
            await buffer.completed()
            #expect(buffer.status == .completed)
            var pixels = [UInt32](repeating: 0, count: texture.width * texture.height)
            texture.getBytes(&pixels, bytesPerRow: texture.width * 4,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            return pixels
        }

        var game = DesktopDash()
        let ready = try await draw(game)
        #expect(Set(ready) == [0xff000000, 0xffffffff])
        game.jump()
        for _ in 0..<24 { game.step(1.0 / 60) }
        let jump = try await draw(game)
        let top = DesktopDash.ground - 82 - 42
        func ink(_ pixels: [UInt32]) -> Int {
            (top..<(top + 42)).reduce(0) { result, row in
                let start = row * DesktopDash.width + DesktopDash.playerX - 26
                return result + pixels[start..<(start + 52)].filter { $0 == 0xff000000 }.count
            }
        }
        #expect(ink(jump) > ink(ready) + 180)
    }
}
