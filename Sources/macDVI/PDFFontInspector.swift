import CoreGraphics
import CoreText
import Foundation

struct PDFNonEmbeddedFont: Equatable, Hashable {
    let name: String
    let subtype: String
}

/// Finds fonts that a PDF only refers to by name. Without an embedded font
/// program the viewer has no glyphs to draw, so text set in those fonts can
/// render as nothing at all (manfnt in MANUAL.pdf is the classic case).
enum PDFFontInspector {
    /// The 14 standard PDF fonts that CoreGraphics / PDFKit supplies natively.
    static let standardBase14Fonts: Set<String> = [
        "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
        "Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
        "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
        "Symbol", "ZapfDingbats"
    ]

    /// Non-embedded fonts referenced by the document, along with their PDF font subtype.
    static func nonEmbeddedFonts(in url: URL) -> [PDFNonEmbeddedFont] {
        guard let document = CGPDFDocument(url as CFURL) else { return [] }
        let pageCount = max(document.numberOfPages, 1)
        var fonts: Set<PDFNonEmbeddedFont> = []
        for pageNumber in 1...pageCount {
            guard let page = document.page(at: pageNumber),
                  let pageDictionary = page.dictionary,
                  let fontDictionary = fontDictionary(in: pageDictionary) else { continue }
            CGPDFDictionaryApplyBlock(
                fontDictionary,
                { key, object, _ in
                    guard let font = dictionary(from: object), !isType3(font), !isEmbedded(font) else {
                        return true
                    }
                    let name = displayName(for: font, fallback: String(cString: key))
                    let fontSubtype = subtype(of: font)
                    fonts.insert(PDFNonEmbeddedFont(name: name, subtype: fontSubtype))
                    return true
                },
                nil
            )
        }
        return fonts.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.subtype < $1.subtype
        }
    }

    /// Fonts referenced by the document that carry no embedded font program.
    static func nonEmbeddedFontNames(in url: URL) -> [String] {
        Array(Set(nonEmbeddedFonts(in: url).map(\.name))).sorted()
    }

    static func warningMessage(for fontName: String) -> String {
        "Font '\(fontName)' is not embedded; text set in it cannot be displayed."
    }

    /// Warning strings ready for the pane's warning bar, excluding fonts that
    /// PDFKit already renders natively (PDF Base-14 and installed system fonts).
    static func nonEmbeddedFontWarnings(in url: URL) -> [String] {
        let missingNames = Set(
            nonEmbeddedFonts(in: url)
                .filter { !isNativelyAvailableInPDFKit($0) }
                .map(\.name)
        )
        return missingNames.sorted().map(warningMessage(for:))
    }

    /// Returns true if PDFKit/CoreGraphics can already render this non-embedded font
    /// using built-in Base-14 support or an installed macOS system font.
    static func isNativelyAvailableInPDFKit(_ font: PDFNonEmbeddedFont) -> Bool {
        if standardBase14Fonts.contains(font.name) {
            return true
        }
        // CoreGraphics resolves installed system TrueType/OpenType fonts natively,
        // but does not bind non-Base-14 /Subtype /Type1 references to system fonts.
        guard font.subtype != "Type1", font.subtype != "MMType1" else {
            return false
        }
        return resolveSystemFontURL(named: font.name) != nil
    }

    /// Looks up an installed macOS system font file matching a PDF BaseFont name.
    static func resolveSystemFontURL(named fontName: String) -> URL? {
        guard !fontName.isEmpty else { return nil }

        let psDescriptor = CTFontDescriptorCreateWithAttributes(
            [kCTFontNameAttribute: fontName as CFString] as CFDictionary
        )
        if let matches = CTFontDescriptorCreateMatchingFontDescriptors(psDescriptor, nil) as? [CTFontDescriptor],
           let first = matches.first,
           let url = CTFontDescriptorCopyAttribute(first, kCTFontURLAttribute) as? URL,
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        let targetLower = fontName.lowercased()
        for attr in [kCTFontDisplayNameAttribute, kCTFontFamilyNameAttribute] {
            let descriptor = CTFontDescriptorCreateWithAttributes([attr: fontName as CFString] as CFDictionary)
            guard let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, nil) as? [CTFontDescriptor] else {
                continue
            }
            for match in matches {
                let psName = (CTFontDescriptorCopyAttribute(match, kCTFontNameAttribute) as? String)?.lowercased()
                let dispName = (CTFontDescriptorCopyAttribute(match, kCTFontDisplayNameAttribute) as? String)?.lowercased()
                let famName = (CTFontDescriptorCopyAttribute(match, kCTFontFamilyNameAttribute) as? String)?.lowercased()
                if psName == targetLower || dispName == targetLower || famName == targetLower,
                   let url = CTFontDescriptorCopyAttribute(match, kCTFontURLAttribute) as? URL,
                   FileManager.default.fileExists(atPath: url.path) {
                    return url
                }
            }
        }

        return nil
    }

    // MARK: - PDF dictionary walking

    private static func fontDictionary(in pageDictionary: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        guard let resources = dictionary("Resources", in: pageDictionary, followingParents: true) else {
            return nil
        }
        return dictionary("Font", in: resources, followingParents: false)
    }

    private static func dictionary(
        _ key: String,
        in node: CGPDFDictionaryRef,
        followingParents: Bool
    ) -> CGPDFDictionaryRef? {
        var current: CGPDFDictionaryRef? = node
        while let node = current {
            var value: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(node, key, &value), let value {
                return value
            }
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(node, key, &object), let object, let resolved = dictionary(from: object) {
                return resolved
            }
            guard followingParents else { return nil }
            current = dictionary("Parent", in: node, followingParents: false)
        }
        return nil
    }

    private static func dictionary(from object: CGPDFObjectRef) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(object, .dictionary, &value) else { return nil }
        return value
    }

    private static func subtype(of font: CGPDFDictionaryRef) -> String {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "Subtype", &name), let name else { return "" }
        return String(cString: name)
    }

    private static func isType3(_ font: CGPDFDictionaryRef) -> Bool {
        // Type 3 fonts carry their glyphs as procedures in the file itself.
        subtype(of: font) == "Type3"
    }

    private static func isEmbedded(_ font: CGPDFDictionaryRef) -> Bool {
        // Type 0 fonts keep the descriptor on their descendant font.
        let source: CGPDFDictionaryRef?
        if subtype(of: font) == "Type0" {
            source = firstDescendantFont(of: font)
        } else {
            source = font
        }
        guard let source,
              let descriptor = dictionary("FontDescriptor", in: source, followingParents: false) else {
            return false
        }
        for key in ["FontFile", "FontFile2", "FontFile3"] {
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(descriptor, key, &object), object != nil {
                return true
            }
        }
        return false
    }

    private static func firstDescendantFont(of font: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(font, "DescendantFonts", &object), let object else { return nil }
        var array: CGPDFArrayRef?
        guard CGPDFObjectGetValue(object, .array, &array), let array,
              CGPDFArrayGetCount(array) > 0 else { return nil }
        var entry: CGPDFObjectRef?
        guard CGPDFArrayGetObject(array, 0, &entry), let entry else { return nil }
        return dictionary(from: entry)
    }

    private static func displayName(for font: CGPDFDictionaryRef, fallback: String) -> String {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &name), let name else { return fallback }
        let baseFont = String(cString: name)
        // Strip the six-letter subset prefix ("ABCDEF+Arial").
        if let plus = baseFont.firstIndex(of: "+"),
           baseFont.distance(from: baseFont.startIndex, to: plus) == 6,
           baseFont[..<plus].allSatisfy({ $0.isLetter }) {
            return String(baseFont[baseFont.index(after: plus)...])
        }
        return baseFont
    }
}
