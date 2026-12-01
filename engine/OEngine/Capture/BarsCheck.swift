// OEngine — Spec 4 §16, Colour: "Known pixel values (video range black and
// white, 50% grey, saturated primaries) ... back through each sink encode to
// the expected code values", here on the capture rig: a bars still through
// the whole chain (the PNG's decode, the channel and stack passes, the v210
// encode, the card and its input) against the engine's CPU reference (Area 7).

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The bars still of the spike fixtures (`stills/bars.png`): eight 100% bars
/// (white, yellow, cyan, green, magenta, red, blue, black) over the top two
/// thirds, and a strip of black, 18% grey, 50% grey and white (linear light)
/// below. One definition draws the PNG and says what the capture should read.
public enum BarsFixture {
    /// An sRGB colour in eight bits a component, as the PNG holds it.
    public struct Color: Equatable, Sendable {
        public var r: UInt8
        public var g: UInt8
        public var b: UInt8
    }

    public static let bars: [Color] = [
        Color(r: 255, g: 255, b: 255), Color(r: 255, g: 255, b: 0), Color(r: 0, g: 255, b: 255), Color(r: 0, g: 255, b: 0),
        Color(r: 255, g: 0, b: 255), Color(r: 255, g: 0, b: 0), Color(r: 0, g: 0, b: 255), Color(r: 0, g: 0, b: 0),
    ]
    /// Black, 18% and 50% grey in linear light (sRGB 118 and 188), white.
    public static let strip: [Color] = [Color(r: 0, g: 0, b: 0), Color(r: 118, g: 118, b: 118), Color(r: 188, g: 188, b: 188), Color(r: 255, g: 255, b: 255)]
    /// The bars take this part of the height from the top.
    public static let barsHeight = 2.0 / 3.0
    public static let width = 1920
    public static let height = 1080

    /// A point the capture reads, as a part of the picture's width and height, and the color there.
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var color: Color
    }

    /// The middle of every bar and of every patch of the strip, far from the edges.
    public static let points: [Point] = {
        var out: [Point] = []
        for (index, color) in bars.enumerated() {
            out.append(Point(x: (Double(index) + 0.5) / Double(bars.count), y: barsHeight / 2, color: color))
        }
        for (index, color) in strip.enumerated() {
            out.append(Point(x: (Double(index) + 0.5) / Double(strip.count), y: barsHeight + (1 - barsHeight) / 2, color: color))
        }
        return out
    }()

    /// Spec 4 §10 — the v210 codes (Y', Cb, Cr) the encode writes for a color
    /// of the still, from the CPU reference: the eight-bit sRGB value decoded to
    /// linear light, as the still source does, then encoded for the sink.
    public static func expected(_ color: Color, limited: Bool = true) -> EncodedPixel {
        func linear(_ v: UInt8) -> Float { ColorMath.srgbDecode(Float(v) / 255) }
        return ColorMath.encodeV210(LinearPixel(r: linear(color.r), g: linear(color.g), b: linear(color.b), a: 1), limited: limited)
    }

    /// Writes the still: an sRGB PNG without alpha, `width` by `height`.
    public static func write(to url: URL, width: Int = BarsFixture.width, height: Int = BarsFixture.height) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else {
            throw FixtureMedia.WriteError.cannotMakeBuffer
        }
        // Pixel by pixel, so no edge is antialiased and every value is exactly the definition's.
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let split = Int((Double(height) * barsHeight).rounded())
        for y in 0..<height {
            let row = y < split ? bars : strip
            for x in 0..<width {
                let color = row[min(row.count - 1, x * row.count / width)]
                let at = (y * width + x) * 4
                pixels[at] = color.r
                pixels[at + 1] = color.g
                pixels[at + 2] = color.b
                pixels[at + 3] = 255
            }
        }
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw FixtureMedia.WriteError.failed("png destination")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FixtureMedia.WriteError.failed("png write") }
    }
}

/// Spec 4 §16, Colour — what one captured frame says about the bars.
public enum BarsReading: Equatable, Sendable {
    /// The frame isn't the bars: some point is further than `recognize` codes from them.
    case notBars
    /// The frame is the bars; the largest difference from the expected codes, in codes.
    case bars(worst: Int)

    /// Codes within which a frame is taken for the bars at all.
    public static let recognize = 40
    /// Codes within which the bars are right: half-float stills and the GPU's rounding leave a code or two.
    public static let tolerance = 2

    /// Reads the bars points of a v210 frame (Spec 4 §10: six pixels in four
    /// words, Y' of each pixel, Cb and Cr of each pair).
    public static func read(_ words: UnsafePointer<UInt32>, rowWords: Int, width: Int, height: Int, limited: Bool = true) -> BarsReading {
        var worst = 0
        for point in BarsFixture.points {
            let x = min(width - 1, Int(point.x * Double(width)) & ~1)   // a pair's first pixel, so its chroma is its own
            let y = min(height - 1, Int(point.y * Double(height)))
            let codes = V210.codes(words, rowWords: rowWords, x: x, y: y)
            let want = BarsFixture.expected(point.color, limited: limited)
            worst = max(worst, abs(codes.c0 - want.c0), abs(codes.c1 - want.c1), abs(codes.c2 - want.c2))
            if worst > recognize { return .notBars }
        }
        return .bars(worst: worst)
    }
}

/// Spec 4 §10 — reading v210: "six pixels ... per four 32-bit words".
public enum V210 {
    /// Y' of pixel `x` and the Cb and Cr of its pair, in row `y`.
    public static func codes(_ words: UnsafePointer<UInt32>, rowWords: Int, x: Int, y: Int) -> EncodedPixel {
        let group = words + y * rowWords + (x / 6) * 4
        let w0 = group[0], w1 = group[1], w2 = group[2], w3 = group[3]
        func c(_ word: UInt32, _ index: Int) -> Int { Int((word >> UInt32(10 * index)) & 0x3FF) }
        let ys = [c(w0, 1), c(w1, 0), c(w1, 2), c(w2, 1), c(w3, 0), c(w3, 2)]
        let cbs = [c(w0, 0), c(w1, 1), c(w2, 2)]
        let crs = [c(w0, 2), c(w2, 0), c(w3, 1)]
        let i = x % 6
        return EncodedPixel(c0: ys[i], c1: cbs[i / 2], c2: crs[i / 2], alpha: 0)
    }
}
