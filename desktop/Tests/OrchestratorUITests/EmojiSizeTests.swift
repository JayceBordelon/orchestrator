import XCTest
import AppKit
import CoreText
@testable import SwiftTerm

/// An emoji is as large in the Metal terminal as CoreGraphics draws it. Apple Color
/// Emoji is drawn smaller at twice the size than twice as large at its size, and the
/// atlas drew color glyphs from the font scaled up (a known fault, Dec 2).
final class EmojiSizeTests: XCTestCase {
    private func ink(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, alphaAt: Int) -> CGSize {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height { for x in 0..<width where pixels[(y * width + x) * 4 + alphaAt] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        return maxX < 0 ? .zero : CGSize(width: maxX - minX + 1, height: maxY - minY + 1)
    }

    func testAnEmojiIsAsLargeInMetalAsCoreGraphicsDrawsIt() throws {
        let base = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "😀", attributes: [.font: base]))
        let run = try XCTUnwrap((CTLineGetGlyphRuns(line) as? [CTRun])?.first)
        let font = try XCTUnwrap((CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName]) as! CTFont
        var glyph = CGGlyph(0)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 1), &glyph)
        for scale in [2.0, 3.0] as [CGFloat] {
            // As the CoreGraphics path draws it: the font at its size, the context scaled.
            let side = 200
            let context = try XCTUnwrap(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            var at = CGPoint(x: 10, y: 10), g = glyph
            CTFontDrawGlyphs(font, &g, &at, 1, context)
            let drawn = ink(context.data!.assumingMemoryBound(to: UInt8.self), width: side, height: side, alphaAt: 3)
            // As the Metal atlas draws it.
            let scaled = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * scale, nil, nil)
            let bitmap = try XCTUnwrap(MetalTerminalRenderer.rasterize(CoreTextGlyphRasterizer(), font: font, scale: scale, glyph: glyph, scaled: scaled))
            let atlas = bitmap.pixels.withUnsafeBufferPointer { ink($0.baseAddress!, width: bitmap.width, height: bitmap.height, alphaAt: 3) }
            XCTAssertTrue(bitmap.isColor)
            XCTAssertEqual(atlas.height, drawn.height, accuracy: 2, "scale \(scale): atlas \(atlas), drawn \(drawn)")
            XCTAssertEqual(atlas.width, drawn.width, accuracy: 2, "scale \(scale): atlas \(atlas), drawn \(drawn)")
        }
    }
}

