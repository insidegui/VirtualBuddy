import AppKit
import Metal
import Testing
@testable import VirtualUI

struct TimeWarpTests {
    @Test func automaticTripVisitsEveryEraAndClosesFromWithin() {
        var trip = TimeWarp()
        trip.advance(manually: false, reduceMotion: false)
        for era in [TimeWarp.Era.aqua, .platinum, .monochrome] {
            #expect(trip.era == era)
            #expect(trip.phase == .entering)
            trip.tick(trip.duration)
            #expect(trip.phase == .lingering)
            trip.tick(trip.duration)
        }

        for era in [TimeWarp.Era.monochrome, .platinum, .aqua] {
            #expect(trip.era == era)
            #expect(trip.phase == .pointing)
            trip.tick(trip.duration)
            #expect(trip.phase == .closing)
            trip.tick(trip.duration)
        }
        #expect(trip.phase == .homecoming)
        trip.tick(trip.duration)
        #expect(trip.era == .present)
        #expect(trip.phase == .idle)
    }

    @Test func manualTripWaitsAndCanReturnOneLevel() {
        var trip = TimeWarp()
        trip.advance(manually: true, reduceMotion: false)
        trip.tick(20)
        #expect(trip.era == .aqua)
        trip.advance(manually: false, reduceMotion: false)
        trip.tick(20)
        #expect(trip.era == .platinum)
        trip.closeGuest(reduceMotion: false)
        trip.tick(20)
        #expect(trip.era == .aqua)
        #expect(trip.phase == .idle)
    }

    @Test func reducedMotionUsesStillFramesWithoutLosingAnyEra() {
        var trip = TimeWarp()
        for era in [TimeWarp.Era.aqua, .platinum, .monochrome, .present] {
            trip.advance(manually: false, reduceMotion: true)
            trip.tick(60)
            #expect(trip.era == era)
            #expect(trip.phase == .idle)
        }
    }

    @Test func closingDuringAutomaticPlaybackCancelsTheTrip() {
        var trip = TimeWarp()
        trip.advance(manually: false, reduceMotion: false)
        trip.tick(4.5)
        #expect(trip.era == .platinum)
        #expect(trip.phase == .lingering)
        trip.closeGuest(reduceMotion: false)
        trip.tick(20)
        #expect(trip.era == .aqua)
        #expect(trip.phase == .idle)
    }

    @Test func gameInterruptsTheVisibleOneBitGuestAndRestartsTheGuidedReturn() {
        var trip = TimeWarp()
        trip.advance(manually: false, reduceMotion: false)
        for _ in 0..<2 {
            trip.tick(trip.duration)
            trip.startGame()
            #expect(trip.phase == .lingering)
            trip.tick(trip.duration)
        }
        #expect(trip.era == .monochrome)
        #expect(!trip.canPlay)
        trip.tick(0.5)
        for phase in [TimeWarp.Phase.entering, .lingering, .pointing, .closing] {
            #expect(trip.phase == phase)
            var interrupted = trip
            interrupted.startGame()
            interrupted.tick(60)
            #expect(interrupted.phase == .playing)
            #expect(!interrupted.canNavigate)
            interrupted.finishGame(reduceMotion: false)
            #expect(interrupted.phase == .pointing)
            #expect(interrupted.guidedReturn)
            interrupted.tick(interrupted.duration)
            #expect(interrupted.phase == .closing)
            interrupted.tick(12)
            #expect(interrupted.phase == .idle)
            #expect(interrupted.era == .present)
            trip.tick(trip.duration - trip.elapsed)
        }
    }

    @Test func reducedMotionCanPlayAndExitWithoutAnimating() {
        var trip = TimeWarp()
        for _ in 0..<3 { trip.advance(manually: true, reduceMotion: true) }
        trip.startGame()
        #expect(trip.phase == .playing)
        trip.finishGame(reduceMotion: true)
        #expect(trip.phase == .idle)
        #expect(trip.era == .present)
    }

    @MainActor
    @Test func clickAndHoverTargetsMatchTheIconInEveryEra() {
        for era in TimeWarp.Era.allCases {
            let pane = TimeWarpPane(era: era, bundle: .main)
            pane.isCurrent = true
            let portal = pane.portal
            let icon = era.iconRect(in: portal.bounds)
            let center = NSPoint(x: icon.midX, y: icon.midY)
            #expect(portal.containsIcon(at: center))
            #expect(portal.hitTest(portal.convert(center, to: pane)) === portal)
            var misses = [NSPoint(x: icon.minX + 1, y: icon.minY + 1),
                          NSPoint(x: icon.maxX + 10, y: icon.midY)]
            if era == .present || era == .aqua {
                misses.append(NSPoint(x: icon.midX, y: icon.minY + 1))
            }
            for point in misses {
                #expect(!portal.containsIcon(at: point))
                #expect(portal.hitTest(portal.convert(point, to: pane)) == nil)
            }
            pane.isCurrent = false
            #expect(portal.hitTest(portal.convert(center, to: pane)) == nil)
        }
    }

    @Test func metalWormholeAnimatesAndMorphsSeamlessly() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let renderer = try await WormholeRenderer(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 410, height: 406, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        let texture = try #require(device.makeTexture(descriptor: descriptor))

        func frame(at time: Float, homecoming: Float = 1) async throws -> [UInt32] {
            let buffer = try #require(renderer.commandQueue.makeCommandBuffer())
            renderer.encode(frame: SIMD4(time, 0, homecoming, 454), into: texture, using: buffer)
            buffer.commit()
            await buffer.completed()
            #expect(buffer.status == .completed)
            var pixels = Array(repeating: UInt32.zero, count: texture.width * texture.height)
            texture.getBytes(&pixels, bytesPerRow: texture.width * 4,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            return pixels
        }

        let initial = try await frame(at: 0)
        let later = try await frame(at: 3)
        let start = try await frame(at: 0, homecoming: 0)
        let face = try await frame(at: 0, homecoming: 0.42)
        // With the idle clock held still, both ends of the morph must match exactly.
        #expect(initial.elementsEqual(start))
        #expect(zip(initial, face).lazy.filter { $0 != $1 }.count > 1_000)
        #expect(zip(initial, later).lazy.filter { $0 != $1 }.count > 1_000)
    }
}
