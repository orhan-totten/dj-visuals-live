import CoreGraphics
import CoreText
import Foundation

/// TrueType and OpenType font files in the library. CPU only.
public enum FontFile {
    public static let extensions: Set<String> = ["ttf", "otf", "ttc", "otc"]

    /// PostScript names of the faces in a font file, without installing it.
    public static func faces(at url: URL) -> [String] {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        return descriptors.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
    }

    /// A display name for the file's first face, such as "Bebas Neue Regular".
    public static func displayName(at url: URL) -> String? {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        guard let first = descriptors.first else { return nil }
        return CTFontDescriptorCopyAttribute(first, kCTFontDisplayNameAttribute) as? String
    }

    /// "Aa" in the file's first face, white on dark, for the library tile.
    static func thumbnail(at url: URL, size: Int = 256) throws -> CGImage {
        let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] ?? []
        guard let descriptor = descriptors.first else {
            throw AssetError.invalidMedia("\(url.lastPathComponent) has no font Core Text can read.")
        }
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ImagePixels.colorSpace, bitmapInfo: ImagePixels.bitmapInfo) else {
            throw AssetError.invalidMedia("Font thumbnail could not be allocated.")
        }
        context.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let font = CTFontCreateWithFontDescriptor(descriptor, CGFloat(size) * 0.5, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Aa", attributes: attributes))
        let bounds = CTLineGetImageBounds(line, context)
        guard bounds.width > 0 else { throw AssetError.invalidMedia("\(url.lastPathComponent) has no letters to show.") }
        context.textPosition = CGPoint(x: (CGFloat(size) - bounds.width) / 2 - bounds.minX,
                                       y: (CGFloat(size) - bounds.height) / 2 - bounds.minY)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { throw AssetError.invalidMedia("Font thumbnail failed.") }
        return image
    }
}
