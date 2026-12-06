import CoreText
import CryptoKit
import Foundation
import PDFKit

struct PDFFontResolutionResult {
    let pdfURL: URL
    let resolvedSystemFonts: [String]
    let resolvedTeXLiveFonts: [String]
    let unresolvedFonts: [String]

    var warnings: [String] {
        unresolvedFonts.map(PDFFontInspector.warningMessage(for:))
    }
}

/// Resolves non-embedded fonts referenced by a PDF using macOS system fonts
/// (Base-14 + CoreText) and TeX Live fonts (via `pdftex.map`/`psfonts.map` and
/// `TeXFileLocator`).
///
/// - Standard Base-14 and installed system TrueType/OpenType fonts render
///   natively in PDFKit without rewriting the PDF.
/// - TeX Live `.otf`/`.ttf` fonts are registered in-process via CoreText so
///   PDFKit can render TrueType/Type0 references directly.
/// - TeX Live Type 1 (`.pfb`/`.pfa`) fonts—and non-Base-14 `/Subtype /Type1`
///   references to system or TeX Live fonts—are embedded into a temporary PDF
///   via Ghostscript with a generated `Fontmap.GS`, because CoreGraphics will
///   not load external Type 1 font programs for PDFs.
enum PDFFontResolver {
    private static let lock = NSLock()
    private static var registeredFontURLs: Set<URL> = []
    private static var postScriptMapIndex: [String: FontMapEntry]?
    private static let embeddingTimeout: TimeInterval = 60

    static func resolveAndPrepare(pdfURL: URL, isEncrypted: Bool = false) -> PDFFontResolutionResult {
        let nonEmbedded = PDFFontInspector.nonEmbeddedFonts(in: pdfURL)
        guard !nonEmbedded.isEmpty else {
            return PDFFontResolutionResult(
                pdfURL: pdfURL,
                resolvedSystemFonts: [],
                resolvedTeXLiveFonts: [],
                unresolvedFonts: []
            )
        }

        // Group subtypes by font name so each unique font is resolved once.
        var subtypesByName: [String: Set<String>] = [:]
        for font in nonEmbedded {
            subtypesByName[font.name, default: []].insert(font.subtype)
        }
        let sortedNames = subtypesByName.keys.sorted()

        let docDir = pdfURL.deletingLastPathComponent()

        // First pass: check Base-14 and macOS system fonts, and gather candidate
        // TeX filenames to prefetch in a single kpsewhich call if needed.
        var systemResolved: Set<String> = []
        var texResolved: Set<String> = []
        var unresolved: Set<String> = []
        var fontsToEmbed: [String: URL] = [:]
        var embedOriginIsTeX: [String: Bool] = [:]
        var namesNeedingTeXLookup: [String] = []

        for name in sortedNames {
            let subtypes = subtypesByName[name] ?? []
            if PDFFontInspector.standardBase14Fonts.contains(name) {
                systemResolved.insert(name)
                continue
            }

            if let sysURL = resolveSystemFontURL(named: name) {
                let needsType1Embedding = subtypes.contains("Type1") || subtypes.contains("MMType1")
                if needsType1Embedding {
                    fontsToEmbed[name] = sysURL
                    embedOriginIsTeX[name] = false
                } else {
                    systemResolved.insert(name)
                }
                continue
            }

            namesNeedingTeXLookup.append(name)
        }

        if !namesNeedingTeXLookup.isEmpty {
            prefetchTeXCandidates(for: namesNeedingTeXLookup)
        }

        for name in namesNeedingTeXLookup {
            let subtypes = subtypesByName[name] ?? []
            guard let texURL = resolveTeXLiveFontURL(named: name, documentDirectory: docDir) else {
                unresolved.insert(name)
                continue
            }

            let ext = texURL.pathExtension.lowercased()
            let needsType1Embedding = subtypes.contains("Type1") || subtypes.contains("MMType1")

            if ext == "otf" || ext == "ttf" {
                let registered = registerProcessFont(at: texURL)
                if needsType1Embedding {
                    fontsToEmbed[name] = texURL
                    embedOriginIsTeX[name] = true
                } else if registered {
                    texResolved.insert(name)
                } else {
                    fontsToEmbed[name] = texURL
                    embedOriginIsTeX[name] = true
                }
            } else {
                // Type 1 (.pfb / .pfa): CoreGraphics cannot load external PFBs for PDFs.
                fontsToEmbed[name] = texURL
                embedOriginIsTeX[name] = true
            }
        }

        var outputPDFURL = pdfURL
        if !fontsToEmbed.isEmpty {
            if !isEncrypted,
               let embeddedURL = cachedOrEmbeddedPDF(inputURL: pdfURL, fontFilesByName: fontsToEmbed) {
                outputPDFURL = embeddedURL
                for name in fontsToEmbed.keys {
                    if embedOriginIsTeX[name] == true {
                        texResolved.insert(name)
                    } else {
                        systemResolved.insert(name)
                    }
                }
            } else {
                for name in fontsToEmbed.keys {
                    unresolved.insert(name)
                }
            }
        }

        return PDFFontResolutionResult(
            pdfURL: outputPDFURL,
            resolvedSystemFonts: systemResolved.sorted(),
            resolvedTeXLiveFonts: texResolved.sorted(),
            unresolvedFonts: unresolved.sorted()
        )
    }

    // MARK: - System font lookup (CoreText)

    static func resolveSystemFontURL(named fontName: String) -> URL? {
        PDFFontInspector.resolveSystemFontURL(named: fontName)
    }

    // MARK: - TeX Live font lookup

    static func resolveTeXLiveFontURL(named fontName: String, documentDirectory: URL? = nil) -> URL? {
        guard !fontName.isEmpty else { return nil }

        // 1. Local font files next to the PDF.
        if let docDir = documentDirectory {
            for candidate in directCandidateFileNames(for: fontName) {
                let localURL = docDir.appendingPathComponent(candidate)
                if FileManager.default.fileExists(atPath: localURL.path) {
                    return localURL
                }
            }
        }

        // 2. Direct OpenType/TrueType lookup in TeX Live trees / ls-R / kpsewhich
        //    (preferred over Type 1 PFBs when available so TrueType/Type0 PDFs can
        //    use CoreText registration directly without Ghostscript).
        for candidate in directCandidateFileNames(for: fontName, extensions: ["otf", "ttf"]) {
            if let path = TeXFileLocator.findFile(named: candidate),
               FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        // 3. TeX font maps (pdftex.map / psfonts.map) by TeX name or PostScript name.
        if let mapEntry = mapEntry(for: fontName),
           let path = TeXFileLocator.findFile(named: mapEntry.fileName),
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }

        // 4. Direct Type 1 (.pfb / .pfa) lookup in TeX Live trees / ls-R / kpsewhich.
        for candidate in directCandidateFileNames(for: fontName, extensions: ["pfb", "pfa"]) {
            if let path = TeXFileLocator.findFile(named: candidate),
               FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }

        return nil
    }

    private static func prefetchTeXCandidates(for fontNames: [String]) {
        var candidates: [String] = []
        var seen: Set<String> = []
        for name in fontNames {
            if let entry = mapEntry(for: name), seen.insert(entry.fileName).inserted {
                candidates.append(entry.fileName)
            }
            for candidate in directCandidateFileNames(for: name) {
                if seen.insert(candidate).inserted {
                    candidates.append(candidate)
                }
            }
        }
        if !candidates.isEmpty {
            TeXFileLocator.prefetchFiles(named: candidates)
        }
    }

    private static func directCandidateFileNames(
        for fontName: String,
        extensions: [String] = ["otf", "ttf", "pfb", "pfa"]
    ) -> [String] {
        var results: [String] = []
        var seen: Set<String> = []
        let variants = fontName == fontName.lowercased() ? [fontName] : [fontName, fontName.lowercased()]
        for variant in variants {
            for ext in extensions {
                let candidate = "\(variant).\(ext)"
                if seen.insert(candidate).inserted {
                    results.append(candidate)
                }
            }
        }
        return results
    }

    private static func mapEntry(for fontName: String) -> FontMapEntry? {
        let lower = fontName.lowercased()
        let entries = OutlineFontProvider.sharedMapEntries()
        if let direct = entries[lower] {
            return direct
        }

        lock.lock()
        if postScriptMapIndex == nil {
            var reverse: [String: FontMapEntry] = [:]
            for (_, entry) in entries {
                let psLower = entry.postScriptName.lowercased()
                if reverse[psLower] == nil {
                    reverse[psLower] = entry
                }
            }
            postScriptMapIndex = reverse
        }
        let found = postScriptMapIndex?[lower]
        lock.unlock()
        return found
    }

    // MARK: - CoreText in-process registration

    @discardableResult
    static func registerProcessFont(at url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        lock.lock()
        if registeredFontURLs.contains(standardized) {
            lock.unlock()
            return true
        }
        lock.unlock()

        var error: Unmanaged<CFError>?
        let success = CTFontManagerRegisterFontsForURL(standardized as CFURL, .process, &error)
        if success {
            lock.lock()
            registeredFontURLs.insert(standardized)
            lock.unlock()
            return true
        }

        // CoreText returns kCTFontManagerErrorAlreadyRegistered (105) if already registered.
        if let cfError = error?.takeRetainedValue(),
           CFErrorGetCode(cfError) == CTFontManagerError.alreadyRegistered.rawValue {
            lock.lock()
            registeredFontURLs.insert(standardized)
            lock.unlock()
            return true
        }

        return false
    }

    // MARK: - Embedding cache

    /// Ghostscript re-emits the whole document, which costs about a second for a
    /// few hundred pages. The output depends only on the input bytes, the font
    /// programs being embedded, and the converter itself, so it is kept on disk
    /// and reused across launches: reopening an unchanged file (or reloading a
    /// sibling pane) is a cache hit, while an edited document is a miss.
    private static let embeddingCacheMaxAge: TimeInterval = 30 * 24 * 60 * 60

    private static func cachedOrEmbeddedPDF(inputURL: URL, fontFilesByName: [String: URL]) -> URL? {
        let cachedURL = embeddingCacheURL(for: inputURL, fontFilesByName: fontFilesByName)
        if let cachedURL, isUsableCachedPDF(at: cachedURL) {
            touchCacheEntry(at: cachedURL)
            return cachedURL
        }

        guard let embeddedURL = embedFontsWithGhostscript(
            inputURL: inputURL,
            fontFilesByName: fontFilesByName
        ) else {
            return nil
        }

        guard let cachedURL else { return embeddedURL }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(
                at: cachedURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            // Another pane may have produced the same entry concurrently; either
            // copy is equivalent, so replace rather than fail.
            if fileManager.fileExists(atPath: cachedURL.path) {
                try? fileManager.removeItem(at: cachedURL)
            }
            try fileManager.moveItem(at: embeddedURL, to: cachedURL)
            try? fileManager.removeItem(at: embeddedURL.deletingLastPathComponent())
            pruneEmbeddingCache(keeping: cachedURL.deletingLastPathComponent())
            return cachedURL
        } catch {
            return embeddedURL
        }
    }

    private static func embeddingCacheDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return caches
            .appendingPathComponent("macDVI", isDirectory: true)
            .appendingPathComponent("EmbeddedFonts", isDirectory: true)
    }

    private static func embeddingCacheURL(for inputURL: URL, fontFilesByName: [String: URL]) -> URL? {
        guard let directory = embeddingCacheDirectory() else { return nil }
        return directory
            .appendingPathComponent(embeddingCacheKey(inputURL: inputURL, fontFilesByName: fontFilesByName), isDirectory: true)
            .appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("pdf")
    }

    private static func embeddingCacheKey(inputURL: URL, fontFilesByName: [String: URL]) -> String {
        var components = ["v1", fileIdentity(of: inputURL), ghostscriptIdentity()]
        for (name, url) in fontFilesByName.sorted(by: { $0.key < $1.key }) {
            components.append("\(name)|\(fileIdentity(of: url))")
        }
        let digest = SHA256.hash(data: Data(components.joined(separator: "\n").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func fileIdentity(of url: URL) -> String {
        let path = url.standardizedFileURL.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else {
            return path
        }
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(path)|\(size.intValue)|\(Int(modified))"
    }

    private static func ghostscriptIdentity() -> String {
        guard let ghostscript = PostScriptToPDFConverter.findGhostscript() else {
            return "no-ghostscript"
        }
        return fileIdentity(of: URL(fileURLWithPath: ghostscript))
    }

    private static func isUsableCachedPDF(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let document = PDFDocument(url: url) else {
            return false
        }
        return document.pageCount > 0
    }

    private static func touchCacheEntry(at url: URL) {
        let now = Date()
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes(
            [.modificationDate: now],
            ofItemAtPath: url.deletingLastPathComponent().path
        )
    }

    private static func pruneEmbeddingCache(keeping directory: URL) {
        let fileManager = FileManager.default
        guard let root = embeddingCacheDirectory(),
              let entries = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey]
              ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-embeddingCacheMaxAge)
        let keep = directory.standardizedFileURL.path
        for entry in entries where entry.standardizedFileURL.path != keep {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    // MARK: - Ghostscript font embedding

    static func embedFontsWithGhostscript(
        inputURL: URL,
        fontFilesByName: [String: URL]
    ) -> URL? {
        guard !fontFilesByName.isEmpty,
              let gsPath = PostScriptToPDFConverter.findGhostscript() else {
            return nil
        }

        var fontmapLines: [String] = []
        var permittedDirectories: Set<String> = []
        for (psName, fontURL) in fontFilesByName.sorted(by: { $0.key < $1.key }) {
            // Skip names with whitespace or PostScript delimiters that could corrupt Fontmap.GS.
            guard !psName.isEmpty,
                  psName.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                  !psName.contains("("), !psName.contains(")"), !psName.contains("/") else {
                continue
            }
            let escapedPath = escapePostScriptString(fontURL.path)
            fontmapLines.append("/\(psName) (\(escapedPath)) ;")
            permittedDirectories.insert(fontURL.deletingLastPathComponent().path)
        }

        guard !fontmapLines.isEmpty else { return nil }

        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("macDVI-pdffonts-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        let fontmapURL = tempDir.appendingPathComponent("Fontmap.GS")
        let outputURL = tempDir
            .appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("pdf")

        do {
            let fontmapContent = fontmapLines.joined(separator: "\n") + "\n"
            try fontmapContent.write(to: fontmapURL, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        var arguments = [
            "-dSAFER",
            "-dBATCH",
            "-dNOPAUSE",
            "-sDEVICE=pdfwrite",
            "-dEmbedAllFonts=true"
        ]
        for dir in permittedDirectories.sorted() {
            let suffix = dir.hasSuffix("/") ? dir : dir + "/"
            arguments.append("--permit-file-read=\(suffix)")
        }
        arguments.append("-I\(tempDir.path)")
        arguments.append("-sOutputFile=\(outputURL.path)")
        arguments.append(inputURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: gsPath)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let completion = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            completion.signal()
        }

        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        if completion.wait(timeout: .now() + embeddingTimeout) == .timedOut {
            process.terminate()
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        guard process.terminationStatus == 0,
              let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue > 0,
              let renderedDoc = PDFDocument(url: outputURL),
              renderedDoc.pageCount > 0 else {
            try? FileManager.default.removeItem(at: tempDir)
            return nil
        }

        return outputURL
    }

    private static func escapePostScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
    }
}
