import CoreGraphics
import CoreText
import Foundation
import Metal

/// How a line of text is drawn into its coverage atlas.
public struct TextStyle: Hashable, Sendable {
    /// A PostScript or family name. Unknown names fall back to the system font.
    public var fontName: String
    /// Draws only the letter outlines instead of filling them.
    public var outline: Bool

    public init(fontName: String = TextStyle.defaultFont, outline: Bool = false) {
        self.fontName = fontName
        self.outline = outline
    }

    public static let defaultFont = "Helvetica-Bold"
}

/// One line of text drawn once with Core Text into an 8-bit coverage bitmap (white on black),
/// with a box per visible glyph so each letter can be moved on its own at render time.
/// CPU only; build it off the render queue.
public struct TextRaster: Sendable {
    public struct Glyph: Equatable, Sendable {
        /// Pixel box in the bitmap, origin top left.
        public var x: Float
        public var y: Float
        public var width: Float
        public var height: Float
        /// Position of the letter in the line, counting only visible glyphs.
        public var index: Int
    }

    public let width: Int
    public let height: Int
    public let pixels: [UInt8]
    public let glyphs: [Glyph]
    public let line: String
    public let style: TextStyle

    /// Font size in pixels for the atlas. Big enough to stay sharp at 4K when the line fills the height.
    public static let fontPixels: CGFloat = 180
    public static let maximumWidth = 8192
    /// Lines longer than this are cut; a show caption is never this long.
    public static let maximumCharacters = 160

    public static func make(line raw: String, style: TextStyle, fontPixels: CGFloat = fontPixels) -> TextRaster {
        let line = String(raw.prefix(maximumCharacters))
        var size = fontPixels
        // Shrink very long lines until they fit the widest texture we make.
        for _ in 0..<4 {
            let raster = draw(line, style: style, size: size)
            if raster.width <= maximumWidth { return raster }
            size *= CGFloat(maximumWidth) / CGFloat(raster.width) * 0.98
        }
        return draw(line, style: style, size: size)
    }

    public static func font(named name: String, size: CGFloat) -> CTFont {
        CTFontCreateWithName(name as CFString, size, nil)
    }

    private static func draw(_ line: String, style: TextStyle, size: CGFloat) -> TextRaster {
        let font = font(named: style.fontName, size: size)
        let stroke = style.outline ? max(2, size * 0.035) : 0
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        if style.outline {
            // A positive stroke width in percent of the font size strokes without filling.
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = stroke / size * 100
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = CGColor(gray: 1, alpha: 1)
        }
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CTLineGetTypographicBounds(typeset, &ascent, &descent, &leading)
        let ink = CTLineGetImageBounds(typeset, nil)
        let pad = ceil(size * 0.08 + stroke)
        // Room for swashes and italics that reach past the advance.
        let left = max(0, -floor(ink.minX))
        let right = max(0, ceil(ink.maxX) - ceil(advance))
        let width = max(1, Int(ceil(advance + left + right + pad * 2)))
        let height = max(1, Int(ceil(ascent + descent + pad * 2)))
        var pixels = [UInt8](repeating: 0, count: width * height)
        let origin = CGPoint(x: pad + left, y: pad + descent)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.setAllowsFontSmoothing(false)
            context.setShouldSmoothFonts(false)
            context.setFillColor(gray: 1, alpha: 1)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.textPosition = origin
            CTLineDraw(typeset, context)
        }

        var glyphs: [Glyph] = []
        let runs = CTLineGetGlyphRuns(typeset) as? [CTRun] ?? []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String]
                .map { $0 as! CTFont } ?? font
            var ids = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var bounds = [CGRect](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            CTFontGetBoundingRectsForGlyphs(runFont, .horizontal, ids, &bounds, count)
            for i in 0..<count where bounds[i].width > 0.5 && bounds[i].height > 0.5 {
                let grow = stroke + 2
                let minX = origin.x + positions[i].x + bounds[i].minX - grow
                let maxX = origin.x + positions[i].x + bounds[i].maxX + grow
                let minY = origin.y + positions[i].y + bounds[i].minY - grow
                let maxY = origin.y + positions[i].y + bounds[i].maxY + grow
                let x0 = max(0, minX), x1 = min(CGFloat(width), maxX)
                // Bitmap rows run top down; Core Text's y runs bottom up.
                let y0 = max(0, CGFloat(height) - maxY), y1 = min(CGFloat(height), CGFloat(height) - minY)
                guard x1 > x0, y1 > y0 else { continue }
                glyphs.append(Glyph(x: Float(x0), y: Float(y0), width: Float(x1 - x0), height: Float(y1 - y0),
                                    index: 0))
            }
        }
        glyphs.sort { $0.x + $0.width / 2 < $1.x + $1.width / 2 }
        for i in glyphs.indices { glyphs[i].index = i }
        return TextRaster(width: width, height: height, pixels: pixels, glyphs: glyphs, line: line, style: style)
    }

    /// An r8 coverage texture of the bitmap.
    public func texture(device: any MTLDevice) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        pixels.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: width)
        }
        texture.label = "Text · \(line.prefix(24))"
        return texture
    }
}

/// Font families and faces this Mac can draw, for the font browser.
public enum TextFonts {
    public struct Face: Hashable, Sendable {
        public let postScriptName: String
        public let styleName: String
    }

    public static func families() -> [String] {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func faces(in family: String) -> [Face] {
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
        let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, nil) as? [CTFontDescriptor] ?? []
        var seen = Set<String>()
        return matches.compactMap { match -> Face? in
            guard let name = CTFontDescriptorCopyAttribute(match, kCTFontNameAttribute) as? String,
                  seen.insert(name).inserted else { return nil }
            let style = CTFontDescriptorCopyAttribute(match, kCTFontStyleNameAttribute) as? String ?? name
            return Face(postScriptName: name, styleName: style)
        }
        .sorted { weight($0.postScriptName) < weight($1.postScriptName) }
    }

    public static func family(of postScriptName: String) -> String {
        CTFontCopyFamilyName(TextRaster.font(named: postScriptName, size: 12)) as String
    }

    public static func styleName(of postScriptName: String) -> String {
        let font = TextRaster.font(named: postScriptName, size: 12)
        return CTFontCopyName(font, kCTFontStyleNameKey) as String? ?? postScriptName
    }

    /// The face a family opens with: its regular weight, else its first.
    public static func defaultFace(in family: String) -> String? {
        let faces = faces(in: family)
        return (faces.first { ["Regular", "Roman", "Medium", "Book"].contains($0.styleName) } ?? faces.first)?
            .postScriptName
    }

    private static func weight(_ postScriptName: String) -> Double {
        let traits = CTFontCopyTraits(TextRaster.font(named: postScriptName, size: 12)) as NSDictionary
        let weight = (traits[kCTFontWeightTrait as String] as? NSNumber)?.doubleValue ?? 0
        let slant = (traits[kCTFontSlantTrait as String] as? NSNumber)?.doubleValue ?? 0
        return weight * 10 + (slant != 0 ? 0.5 : 0)
    }

    /// Makes the fonts in a file drawable by this app (not other apps). Returns their PostScript names.
    @discardableResult
    public static func register(_ url: URL) -> [String] {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        let names = descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
        let alreadyAvailable = names.allSatisfy { name in
            (CTFontCopyPostScriptName(font(name)) as String) == name
        }
        if !alreadyAvailable { CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) }
        return names
    }

    private static func font(_ name: String) -> CTFont { TextRaster.font(named: name, size: 12) }
}
