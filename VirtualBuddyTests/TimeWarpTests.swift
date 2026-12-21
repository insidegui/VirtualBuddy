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

    @MainActor
    @Test func hoverExcludesTransparentIconMarginsAndSurroundingArtwork() throws {
        for era in [TimeWarp.Era.present, .aqua] {
            let portal = TimeWarpButton(era: era, kind: .portal)
            portal.frame = era.artworkFrame
            let icon = try #require(era.iconRect(in: portal.bounds))
            #expect(portal.containsIcon(at: NSPoint(x: icon.midX, y: icon.midY)))
            #expect(!portal.containsIcon(at: NSPoint(x: icon.minX + 1, y: icon.minY + 1)))
            #expect(!portal.containsIcon(at: NSPoint(x: icon.midX, y: icon.minY + 1)))
            #expect(!portal.containsIcon(at: NSPoint(x: icon.maxX + 10, y: icon.midY)))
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
