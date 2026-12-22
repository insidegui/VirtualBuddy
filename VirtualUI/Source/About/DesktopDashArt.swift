import Foundation
import Metal

/// A slice holds one sprite or one 5 × 7 character. The three ink values are
/// transparent, black, and white. All sprite edges stay on the same pixel grid.
enum DashTile: Int, CaseIterable {
    case black, white, clarus, gallop, tucked, leap, bomb, trash, sadMac, disk, sparkle, cloud, cup

    var padding: Int { self == .black || self == .white ? 0 : 1 }

    /// Sampled from reference Clarus artwork at its original pixel pitch.
    private static let body = """
    .....#....................
    ....#o#.##................
    ....#o##o#................
    ...#ooooo#................
    ..#oo#oo#...............#.
    .#oooooo#...............##
    #oooooooo#.............#o#
    .####ooooo##..........#oo#
    .....#oooooo##########ooo#
    .....#oooooo#######ooooo#.
    ......##ooooo######oooo#..
    ......###oooooo###ooooo#..
    ......###ooooooooooooo#...
    ......##oooooooooooooo#...
    ......#ooooooooooooooo#...
    ......#ooo########oooo#...
    """

    var artwork: String {
        switch self {
        case .black: "#"
        case .white: "o"
        case .clarus:
            Self.body + "\n" + """
            ......#oo#........#oooo#..
            ......#oo#.........#ooo#..
            ......#oo#..........#oo#..
            ......#oo#..........#oo#..
            .....#oo#..........#oo#...
            .....###...........###....
            """
        case .gallop:
            Self.body + "\n" + """
            .....#ooo#.........#ooo#..
            ....#ooo#...........#ooo#.
            ...#ooo#.............#ooo#
            ..#ooo#...............#oo#
            .#ooo#...............#oo#.
            .####................###..
            """
        case .tucked:
            Self.body + "\n" + """
            .......#oo#......#ooo#....
            ........#oo#....#ooo#.....
            .........#oo#..#ooo#......
            .........#oo#.#ooo#.......
            ........#oo#.#ooo#........
            ........###..####.........
            """
        case .leap:
            Self.body + "\n" + """
            .....#ooo#.........#ooo#..
            .#####oo#...........#ooo#.
            .#ooooo#.............#oo##
            ..#####...............#oo#
            .......................###
            """
        case .bomb: """
            ...........#..#
            ............##
            ..........##..#
            .......###.....
            ......#........
            .....####......
            ....######.....
            ...########....
            ..##oo######...
            .##oo########..
            .##o#########..
            .############..
            .############..
            ..##########...
            ...########....
            ....######.....
            """
        case .trash: """
            .....#####....
            .....#ooo#....
            .############.
            #oooooooooooo#
            ##############
            .#oooooooooo#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#o#o#oo#o#o#.
            .#oooooooooo#.
            ..##########..
            """
        case .sadMac: """
            .############.
            #oooooooooooo#
            #o##########o#
            #o#oooooooo#o#
            #o#oo#oo#oo#o#
            #o#oooooooo#o#
            #o#ooo##ooo#o#
            #o#oo#oo#oo#o#
            #o#oooooooo#o#
            #o##########o#
            #oooooooooooo#
            #oooooo####oo#
            #o#oooooooooo#
            ##############
            .#oooooooooo#.
            .############.
            """
        case .disk: """
            ###oooo##o#.
            ###oooo##o##
            ###oooo##o##
            ###ooooooo##
            ############
            ##oooooooo##
            ##o######o##
            ##oooooooo##
            ##o####ooo##
            ##oooooooo##
            ##oooooooo##
            ############
            """
        case .sparkle: """
            ...#...
            ...#...
            ..###..
            ###o###
            ..###..
            ...#...
            ...#...
            """
        case .cloud: """
            .......#####............
            .....##ooooo##..........
            ....#ooooooooo#.........
            ....#oooooooooo####.....
            ..##ooooooooooooooo#....
            .#oooooooooooooooooo##..
            #ooooooooooooooooooooo#.
            #oooooooooooooooooooooo#
            .######################.
            """
        case .cup: """
            ..#########..
            ###ooooooo###
            #o#ooooooo#o#
            #o#ooooooo#o#
            .##ooooooo##.
            ...#ooooo#...
            ....#ooo#....
            .....###.....
            ......#......
            ....#####....
            ...#######...
            """
        }
    }
}

struct DashAtlas {
    static let side = 32
    let texture: MTLTexture
    let sizes: [SIMD2<Int>]

    init(device: MTLDevice) throws {
        let tiles = DashTile.allCases.map { $0.artwork.split(separator: "\n") }
        sizes = tiles.map { SIMD2($0.map(\.count).max()!, $0.count) }
        let side = Self.side
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Uint, width: side, height: side, mipmapped: false)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = 128
        descriptor.usage = .shaderRead
        guard let atlas = device.makeTexture(descriptor: descriptor) else { throw CocoaError(.featureUnsupported) }
        texture = atlas

        func upload(_ pixels: [UInt8], slice: Int) {
            pixels.withUnsafeBytes { bytes in
                atlas.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, slice: slice,
                              withBytes: bytes.baseAddress!, bytesPerRow: side, bytesPerImage: bytes.count)
            }
        }

        for (index, rows) in tiles.enumerated() {
            var pixels = [UInt8](repeating: 0, count: side * side)
            let padding = DashTile.allCases[index].padding
            for (y, row) in rows.enumerated() {
                for (x, ink) in row.enumerated() where ink != "." {
                    // Knock out one pixel of scenery around each sprite so dark
                    // features stay distinct against the dithered hills.
                    let offset = (y + padding) * side + x + padding
                    if padding > 0 {
                        for neighbor in [offset - 1, offset + 1, offset - side, offset + side] where pixels[neighbor] == 0 {
                            pixels[neighbor] = 2
                        }
                    }
                    pixels[offset] = ink == "#" ? 1 : 2
                }
            }
            upload(pixels, slice: index)
        }

        for (letter, columns) in Self.font {
            var pixels = [UInt8](repeating: 0, count: side * side)
            for (x, column) in columns.enumerated() {
                for y in 0..<7 where column & (1 << y) != 0 {
                    pixels[y * side + x] = 1
                }
            }
            upload(pixels, slice: Int(letter.asciiValue!))
        }
    }

    /// Column masks, least significant bit at the top.
    static let font: [Character: [UInt8]] = [
        "0": [62, 81, 73, 69, 62], "1": [0, 66, 127, 64, 0], "2": [98, 81, 73, 73, 70],
        "3": [34, 65, 73, 73, 54], "4": [24, 20, 18, 127, 16], "5": [39, 69, 69, 69, 57],
        "6": [60, 74, 73, 73, 48], "7": [1, 113, 9, 5, 3], "8": [54, 73, 73, 73, 54],
        "9": [6, 73, 73, 41, 30], "A": [126, 9, 9, 9, 126], "B": [127, 73, 73, 73, 54],
        "C": [62, 65, 65, 65, 34], "D": [127, 65, 65, 34, 28], "E": [127, 73, 73, 73, 65],
        "F": [127, 9, 9, 9, 1], "G": [62, 65, 73, 73, 122], "H": [127, 8, 8, 8, 127],
        "I": [65, 65, 127, 65, 65], "J": [32, 64, 65, 63, 1], "K": [127, 8, 20, 34, 65],
        "L": [127, 64, 64, 64, 64], "M": [127, 2, 12, 2, 127], "N": [127, 4, 8, 16, 127],
        "O": [62, 65, 65, 65, 62], "P": [127, 9, 9, 9, 6], "Q": [62, 65, 81, 33, 94],
        "R": [127, 9, 25, 41, 70], "S": [38, 73, 73, 73, 50], "T": [1, 1, 127, 1, 1],
        "U": [63, 64, 64, 64, 63], "V": [15, 48, 64, 48, 15], "W": [127, 32, 24, 32, 127],
        "X": [99, 20, 8, 20, 99], "Y": [3, 4, 120, 4, 3], "Z": [97, 81, 73, 69, 67],
        "!": [0, 0, 95, 0, 0], "+": [8, 8, 62, 8, 8]
    ]
}
