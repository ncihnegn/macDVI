import CoreGraphics
import CoreText
import Foundation

enum OutlineFontKind {
    case type1
    case openType
}

final class OutlineFont {
    let kind: OutlineFontKind
    let postScriptName: String
    let unitsPerEm: Double

    private let cgFont: CGFont
    private let ctFont: CTFont
    private var pathCache: [PathCacheKey: CGPath] = [:]
    private var missingGlyphs: Set<PathCacheKey> = []

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let provider = CGDataProvider(data: data as CFData) else {
            throw DVIError.malformed("could not create data provider for font at \(url.path)")
        }
        guard let cg = CGFont(provider) else {
            throw DVIError.malformed("could not load font at \(url.path)")
        }

        cgFont = cg
        unitsPerEm = cg.unitsPerEm > 0 ? Double(cg.unitsPerEm) : 1000
        postScriptName = (cg.postScriptName as String?) ?? url.deletingPathExtension().lastPathComponent
        ctFont = CTFontCreateWithGraphicsFont(cg, CGFloat(unitsPerEm), nil, nil)

        let ext = url.pathExtension.lowercased()
        kind = (ext == "pfb" || ext == "pfa") ? .type1 : .openType
    }

    init(postScriptName: String) throws {
        var matchedDescriptor: CTFontDescriptor?
        for attrName in [kCTFontNameAttribute, kCTFontFamilyNameAttribute, kCTFontDisplayNameAttribute] {
            let attributes: [CFString: Any] = [
                attrName: postScriptName as CFString
            ]
            let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
            if let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, nil) as? [CTFontDescriptor],
               let first = matches.first {
                matchedDescriptor = first
                break
            }
        }

        guard let descriptor = matchedDescriptor else {
            throw DVIError.malformed("Native font '\(postScriptName)' not found")
        }

        let ct = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)
        ctFont = ct
        let cg = CTFontCopyGraphicsFont(ct, nil)
        cgFont = cg
        unitsPerEm = cg.unitsPerEm > 0 ? Double(cg.unitsPerEm) : Double(CTFontGetUnitsPerEm(ct))
        self.postScriptName = (CTFontCopyPostScriptName(ct) as String?) ?? postScriptName
        kind = .openType
    }

    func path(forGlyphID glyphID: CGGlyph) -> CGPath? {
        let key = PathCacheKey.glyphID(glyphID)
        if let cached = pathCache[key] { return cached }
        if missingGlyphs.contains(key) { return nil }

        guard glyphID != 0 else {
            missingGlyphs.insert(key)
            return nil
        }
        guard let path = CTFontCreatePathForGlyph(ctFont, glyphID, nil) else {
            missingGlyphs.insert(key)
            return nil
        }
        pathCache[key] = path
        return path
    }

    func path(forGlyphNamed name: String) -> CGPath? {
        let key = PathCacheKey.name(name)
        if let cached = pathCache[key] { return cached }
        if missingGlyphs.contains(key) { return nil }

        let glyph = cgFont.getGlyphWithGlyphName(name: name as CFString)
        guard glyph != 0 || name == ".notdef" else {
            missingGlyphs.insert(key)
            return nil
        }
        guard let path = CTFontCreatePathForGlyph(ctFont, glyph, nil) else {
            missingGlyphs.insert(key)
            return nil
        }
        pathCache[key] = path
        return path
    }

    func path(forUnicode scalar: UInt32) -> CGPath? {
        let key = PathCacheKey.unicode(scalar)
        if let cached = pathCache[key] { return cached }
        if missingGlyphs.contains(key) { return nil }

        guard let unicode = UnicodeScalar(scalar) else {
            missingGlyphs.insert(key)
            return nil
        }
        let utf16 = Array(String(unicode).utf16)
        var glyphs = Array<CGGlyph>(repeating: 0, count: utf16.count)
        let mapped = utf16.withUnsafeBufferPointer { buf in
            CTFontGetGlyphsForCharacters(ctFont, buf.baseAddress!, &glyphs, utf16.count)
        }
        guard mapped, let glyph = glyphs.first, glyph != 0 else {
            missingGlyphs.insert(key)
            return nil
        }
        guard let path = CTFontCreatePathForGlyph(ctFont, glyph, nil) else {
            missingGlyphs.insert(key)
            return nil
        }
        pathCache[key] = path
        return path
    }

    private enum PathCacheKey: Hashable {
        case name(String)
        case unicode(UInt32)
        case glyphID(CGGlyph)
    }
}

final class OutlineFontProvider {
    private var cache: [String: OutlineFont] = [:]
    private var missingFonts: Set<String> = []
    private var mapEntries: [String: FontMapEntry]?
    private let searchDirectories: [URL]

    init(documentURL: URL) {
        searchDirectories = [
            documentURL.deletingLastPathComponent(),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        ]
    }

    func font(for definition: DVIFontDefinition) -> OutlineFont? {
        let key = definition.texName.lowercased()
        if let cached = cache[key] {
            return cached
        }
        if missingFonts.contains(key) {
            return nil
        }

        if let url = fontURL(for: definition),
           let font = try? OutlineFont(url: url) {
            cache[key] = font
            return font
        }

        if definition.isNative {
            // Try loading by PostScript or Family name via CoreText
            let cleanName = URL(fileURLWithPath: definition.name)
                .deletingPathExtension()
                .lastPathComponent
            if !cleanName.isEmpty, let font = try? OutlineFont(postScriptName: cleanName) {
                cache[key] = font
                return font
            }
        }

        missingFonts.insert(key)
        return nil
    }

    private func fontURL(for definition: DVIFontDefinition) -> URL? {
        if let url = recordedFilePath(for: definition.name) {
            return url
        }

        for url in localCandidateURLs(for: definition) where FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        if let mapEntry = mapEntry(for: definition.name),
           let url = locatedURL(fileName: mapEntry.fileName) {
            return url
        }

        for fileName in directFileNames(for: definition) {
            if let url = locatedURL(fileName: fileName) {
                return url
            }
        }
        return nil
    }

    /// XeTeX records the resolved font file as the native font name, commonly an
    /// absolute path such as `/usr/local/texlive/2026/.../lmroman10-regular.otf`.
    /// Such a name is a literal file, not a TeX name to shroud or extend.
    private func recordedFilePath(for name: String) -> URL? {
        guard name.contains("/") else { return nil }
        var candidates = [name]
        if URL(fileURLWithPath: name).pathExtension.isEmpty {
            candidates += ["\(name).otf", "\(name).ttf", "\(name).pfb", "\(name).pfa"]
        }
        for candidate in candidates where FileManager.default.isReadableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    private func localCandidateURLs(for definition: DVIFontDefinition) -> [URL] {
        var urls: [URL] = []
        let fileNames = directFileNames(for: definition)

        if !definition.area.isEmpty {
            let areaURL = URL(fileURLWithPath: definition.area, isDirectory: true)
            if areaURL.path.hasPrefix("/") {
                for fileName in fileNames {
                    urls.append(areaURL.appendingPathComponent(fileName))
                }
            }

            for directory in searchDirectories {
                for fileName in fileNames {
                    urls.append(directory.appendingPathComponent(definition.area).appendingPathComponent(fileName))
                }
            }
        }

        for directory in searchDirectories {
            for fileName in fileNames {
                urls.append(directory.appendingPathComponent(fileName))
            }
        }
        return urls
    }

    private func directFileNames(for definition: DVIFontDefinition) -> [String] {
        let names = definition.area.isEmpty
            ? [definition.name]
            : [definition.area + definition.name, definition.name]
        return names.flatMap { name in
            ["\(name).otf", "\(name).ttf", "\(name).pfb", "\(name).pfa"]
        }
    }

    private func locatedURL(fileName: String) -> URL? {
        if fileName.hasPrefix("/"), FileManager.default.fileExists(atPath: fileName) {
            return URL(fileURLWithPath: fileName)
        }
        if let path = TeXFileLocator.findFile(named: fileName) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func mapEntry(for fontName: String) -> FontMapEntry? {
        if mapEntries == nil {
            mapEntries = FontMapLoader.loadEntries()
        }
        return mapEntries?[fontName.lowercased()]
    }

    /// Slant and horizontal scaling requested by this font's dvips map entry
    /// (`<value> SlantFont` / `<value> ExtendFont`). fontinst's oblique metrics
    /// (`*o8r`) reuse the upright outlines and rely on this to look italic.
    func mapTransform(for definition: DVIFontDefinition?) -> (slant: CGFloat, extend: CGFloat) {
        guard let definition else { return (0, 1) }
        var entry = mapEntry(for: definition.name)
        if entry == nil, !definition.texName.isEmpty, definition.texName != definition.name {
            entry = mapEntry(for: definition.texName)
        }
        guard let entry else { return (0, 1) }
        return (CGFloat(entry.slant ?? 0), CGFloat(entry.extend ?? 1))
    }

    static func sharedMapEntries() -> [String: FontMapEntry] {
        FontMapLoader.loadEntries()
    }
}

struct FontMapEntry {
    let postScriptName: String
    let fileName: String
    /// dvips `SlantFont` factor, e.g. fontinst's synthesized obliques.
    var slant: Double? = nil
    /// dvips `ExtendFont` factor.
    var extend: Double? = nil
}

private enum FontMapLoader {
    private static var cachedEntries: [String: FontMapEntry]?
    private static let lock = NSLock()

    static func loadEntries() -> [String: FontMapEntry] {
        lock.lock()
        if let cachedEntries {
            lock.unlock()
            return cachedEntries
        }
        lock.unlock()

        var entries: [String: FontMapEntry] = [:]
        for mapName in ["pdftex.map", "psfonts.map"] {
            guard let path = TeXFileLocator.findFile(named: mapName),
                  let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                continue
            }
            for line in text.components(separatedBy: .newlines) {
                guard let entry = parseLine(line) else { continue }
                entries[entry.key] = entry.value
            }
        }

        lock.lock()
        cachedEntries = entries
        lock.unlock()
        return entries
    }

    private static func parseLine(_ line: String) -> (key: String, value: FontMapEntry)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("%"), !trimmed.hasPrefix("#") else {
            return nil
        }

        let tokens = tokenize(trimmed)
        guard tokens.count >= 2 else {
            return nil
        }
        guard let fileToken = tokens.first(where: { token in
            let lowercased = token.lowercased()
            return lowercased.contains(".pfb")
                || lowercased.contains(".pfa")
                || lowercased.contains(".otf")
                || lowercased.contains(".ttf")
        }) else {
            return nil
        }

        let fileName = fileToken
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>[]"))

        let slant = optionValue(named: "slantfont", in: tokens)
        let extend = optionValue(named: "extendfont", in: tokens)

        return (
            key: tokens[0].lowercased(),
            value: FontMapEntry(postScriptName: tokens[1], fileName: fileName, slant: slant, extend: extend)
        )
    }

    /// Value preceding `option` inside the quoted transformation options.
    /// For `ierko8r ... " .228 SlantFont TeXBase1Encoding ReEncodeFont "`
    /// that is the factor `0.228`.
    private static func optionValue(named option: String, in tokens: [String]) -> Double? {
        for token in tokens.dropFirst(2) {
            let words = token.split(whereSeparator: { $0.isWhitespace })
            for (index, word) in words.enumerated() where word.lowercased() == option {
                guard index > 0, let value = Double(words[index - 1]) else { continue }
                return value
            }
        }
        return nil
    }

    private static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuote = false

        for character in line {
            if character == "\"" {
                inQuote.toggle()
                continue
            }
            if character.isWhitespace, !inQuote {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}

typealias Type1Font = OutlineFont
typealias Type1FontProvider = OutlineFontProvider
