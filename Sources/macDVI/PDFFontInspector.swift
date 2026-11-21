import CoreGraphics
import Foundation

/// Finds fonts that a PDF only refers to by name. Without an embedded font
/// program the viewer has no glyphs to draw, so text set in those fonts can
/// render as nothing at all (manfnt in MANUAL.pdf is the classic case).
enum PDFFontInspector {
    /// Fonts referenced by the document that carry no embedded font program.
    static func nonEmbeddedFontNames(in url: URL) -> [String] {
        guard let document = CGPDFDocument(url as CFURL) else { return [] }
        let pageCount = max(document.numberOfPages, 1)
        var names: Set<String> = []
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
                    names.insert(displayName(for: font, fallback: String(cString: key)))
                    return true
                },
                nil
            )
        }
        return names.sorted()
    }

    /// Warning strings ready for the pane's warning bar.
    static func nonEmbeddedFontWarnings(in url: URL) -> [String] {
        nonEmbeddedFontNames(in: url).map { name in
            "Font '\(name)' is not embedded; text set in it cannot be displayed."
        }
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
