import AppKit
import Compression
import CoreGraphics
import Foundation

/// A sanitized SVG document plus the metadata needed for sizing, search, and display.
struct SVGDocument {
    let url: URL
    let sanitizedSVG: String
    let intrinsicSize: CGSize
    let viewBox: CGRect?
    let extractedText: String
    let warnings: [String]

    var htmlPage: String {
        WebDocumentHTML.svgPage(svg: sanitizedSVG, size: intrinsicSize)
    }
}

enum SVGLoadError: LocalizedError {
    case notFound(String)
    case malformed(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "Could not open SVG: file does not exist at \(path)."
        case .malformed(let reason):
            return "Could not open SVG: \(reason)"
        case .empty:
            return "Could not open SVG: the document is empty."
        }
    }
}

enum SVGDocumentLoader {
    static func isSVG(url: URL) -> Bool {
        if SupportedDocumentTypes.isSVGExtension(url) {
            return true
        }
        // Content sniffing so extensionless or mis-named files still open.
        guard let handle = try? FileHandle(forReadingFrom: url),
              let prefixData = try? handle.read(upToCount: 4096),
              !prefixData.isEmpty else {
            return false
        }
        try? handle.close()

        if prefixData.starts(with: [0x1F, 0x8B]) {
            guard let inflated = try? GzipDecoder.gunzip(prefixData, limit: 8192) else { return false }
            return String(decoding: inflated, as: UTF8.self).lowercased().contains("<svg")
        }
        return String(decoding: prefixData, as: UTF8.self).lowercased().contains("<svg")
    }

    static func load(url: URL) throws -> SVGDocument {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SVGLoadError.notFound(url.path)
        }
        var data = try Data(contentsOf: url)
        if data.starts(with: [0x1F, 0x8B]) {
            data = try GzipDecoder.gunzip(data)
        }
        guard !data.isEmpty else { throw SVGLoadError.empty }

        let raw = String(decoding: data, as: UTF8.self)
        let probe = SVGXMLProbe()
        try probe.parse(data: data)

        var warnings: [String] = []
        let (sanitized, sanitizeWarnings) = sanitize(raw)
        warnings.append(contentsOf: sanitizeWarnings)

        let size = resolveSize(probe: probe, warnings: &warnings)
        let text = probe.textFragments.joined(separator: "\n")

        if probe.viewBox == nil && probe.widthAttribute == nil && probe.heightAttribute == nil {
            warnings.append("The SVG has no width, height, or viewBox; showing it on an A4-sized sheet.")
        }

        return SVGDocument(
            url: url,
            sanitizedSVG: sanitized,
            intrinsicSize: size,
            viewBox: probe.viewBox,
            extractedText: text,
            warnings: warnings
        )
    }

    // MARK: - Sizing

    private static func resolveSize(probe: SVGXMLProbe, warnings: inout [String]) -> CGSize {
        let viewBoxSize = probe.viewBox.map { CGSize(width: abs($0.width), height: abs($0.height)) }
        let hasUsableViewBox = (viewBoxSize?.width ?? 0) > 0 && (viewBoxSize?.height ?? 0) > 0

        let width = parseLength(probe.widthAttribute)
        let height = parseLength(probe.heightAttribute)

        switch (width, height) {
        case let (w?, h?) where w > 0 && h > 0:
            return CGSize(width: w, height: h)
        case let (w?, nil) where w > 0 && hasUsableViewBox:
            let aspect = viewBoxSize!.height / max(viewBoxSize!.width, 0.0001)
            return CGSize(width: w, height: w * aspect)
        case let (nil, h?) where h > 0 && hasUsableViewBox:
            let aspect = viewBoxSize!.width / max(viewBoxSize!.height, 0.0001)
            return CGSize(width: h * aspect, height: h)
        default:
            if hasUsableViewBox {
                return viewBoxSize!
            }
            return CGSize(width: 612, height: 792)
        }
    }

    /// Converts a CSS length in absolute units to points (1px = 1pt here, matching
    /// how the DVI, PostScript, and PDF renderers treat their page boxes).
    static func parseLength(_ raw: String?) -> CGFloat? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else {
            return nil
        }
        if value.hasSuffix("%") { return nil }

        let units: [(suffix: String, scale: CGFloat)] = [
            ("px", 1),
            ("pt", 96.0 / 72.0),
            ("pc", 16),
            ("in", 96),
            ("cm", 96.0 / 2.54),
            ("mm", 96.0 / 25.4),
            ("q", 96.0 / 101.6),
            ("em", 16),
            ("ex", 8)
        ]
        var scale: CGFloat = 1
        for unit in units where value.hasSuffix(unit.suffix) {
            value = String(value.dropLast(unit.suffix.count))
            scale = unit.scale
            break
        }
        guard let number = Double(value.trimmingCharacters(in: .whitespaces)), number.isFinite else {
            return nil
        }
        return CGFloat(number) * scale
    }

    // MARK: - Sanitizing

    /// Removes active content as defense in depth; the web view additionally
    /// disables content JavaScript and applies a strict CSP.
    static func sanitize(_ svg: String) -> (String, [String]) {
        var warnings: [String] = []
        var output = svg

        let scriptPattern = "(?is)<script\\b[^>]*>.*?</script\\s*>|<script\\b[^>]*?/>"
        if output.range(of: scriptPattern, options: .regularExpression) != nil {
            output = output.replacingOccurrences(of: scriptPattern, with: "", options: .regularExpression)
            warnings.append("Removed <script> content from the SVG.")
        }

        let handlerPattern = "(?i)\\s+on[a-z0-9_-]+\\s*=\\s*(\"[^\"]*\"|'[^']*')"
        if output.range(of: handlerPattern, options: .regularExpression) != nil {
            output = output.replacingOccurrences(of: handlerPattern, with: "", options: .regularExpression)
            warnings.append("Removed inline event handler attribute(s) from the SVG.")
        }

        let javascriptPattern = "(?i)javascript\\s*:"
        if output.range(of: javascriptPattern, options: .regularExpression) != nil {
            output = output.replacingOccurrences(of: javascriptPattern, with: "blocked:", options: .regularExpression)
            warnings.append("Removed javascript: URL(s) from the SVG.")
        }

        return (output, warnings)
    }

    // MARK: - HTML

    static func htmlPage(for document: SVGDocument) -> String {
        document.htmlPage
    }
}

// MARK: - XML probing

private final class SVGXMLProbe: NSObject, XMLParserDelegate {
    private(set) var rootIsSVG = false
    private(set) var viewBox: CGRect?
    private(set) var widthAttribute: String?
    private(set) var heightAttribute: String?
    private(set) var textFragments: [String] = []

    private var sawRoot = false
    private var textDepth = 0
    private var currentText = ""
    private var parseError: String?

    func parse(data: Data) throws {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = self
        guard parser.parse() else {
            let reason = parseError ?? parser.parserError?.localizedDescription ?? "the XML is malformed."
            throw SVGLoadError.malformed(reason)
        }
        guard rootIsSVG else {
            throw SVGLoadError.malformed("the root element is not <svg>.")
        }
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = localName(elementName)
        if !sawRoot {
            sawRoot = true
            rootIsSVG = name == "svg"
            if rootIsSVG {
                widthAttribute = attributeDict["width"]
                heightAttribute = attributeDict["height"]
                viewBox = Self.parseViewBox(attributeDict["viewBox"])
            }
            return
        }

        if name == "text" {
            textDepth += 1
            currentText = ""
        } else if name == "tspan" && textDepth == 0 {
            textDepth += 1
            currentText = ""
        } else if name == "tspan" && textDepth > 0 {
            if !currentText.isEmpty && !currentText.hasSuffix(" ") {
                currentText += " "
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard textDepth > 0 else { return }
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = localName(elementName)
        guard name == "text" || name == "tspan" else { return }
        textDepth = max(textDepth - 1, 0)
        if textDepth == 0 {
            let trimmed = currentText
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                textFragments.append(trimmed)
            }
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        self.parseError = parseError.localizedDescription
    }

    private func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    private static func parseViewBox(_ raw: String?) -> CGRect? {
        guard let raw else { return nil }
        let parts = raw
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" })
            .compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        return CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
    }
}

// MARK: - Gzip

enum GzipError: LocalizedError {
    case invalidHeader
    case inflateFailed

    var errorDescription: String? {
        switch self {
        case .invalidHeader: return "The .svgz file does not have a valid gzip header."
        case .inflateFailed: return "The .svgz file could not be decompressed."
        }
    }
}

/// Minimal gzip reader for `.svgz`. Uses the raw DEFLATE stream inside the gzip
/// container so no external `gunzip` process is required.
enum GzipDecoder {
    static func gunzip(_ data: Data, limit: Int? = nil) throws -> Data {
        guard data.count > 18,
              data[data.startIndex] == 0x1F,
              data[data.startIndex + 1] == 0x8B,
              data[data.startIndex + 2] == 0x08 else {
            throw GzipError.invalidHeader
        }

        var offset = data.startIndex + 10
        let flags = data[data.startIndex + 3]

        if flags & 0x04 != 0 { // FEXTRA
            guard offset + 1 < data.endIndex else { throw GzipError.invalidHeader }
            let extraLength = Int(data[offset]) | (Int(data[offset + 1]) << 8)
            offset += 2 + extraLength
        }
        if flags & 0x08 != 0 { // FNAME
            while offset < data.endIndex, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0 { // FCOMMENT
            while offset < data.endIndex, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { // FHCRC
            offset += 2
        }
        guard offset < data.endIndex else { throw GzipError.invalidHeader }

        // The trailing 8 bytes are the CRC32 and ISIZE; the inflater stops at the
        // end of the DEFLATE stream and ignores them.
        let deflated = data.subdata(in: offset..<data.endIndex)
        return try inflate(deflated, limit: limit)
    }

    static func inflate(_ data: Data, limit: Int? = nil) throws -> Data {
        var capacity = max(min(data.count * 6, limit ?? Int.max), 4096)
        while capacity <= (limit ?? Int.max) {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination -> Int in
                data.withUnsafeBytes { source -> Int in
                    guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                          let sourceBase = source.bindMemory(to: UInt8.self).baseAddress,
                          source.count > 0 else {
                        return 0
                    }
                    return compression_decode_buffer(
                        destinationBase,
                        capacity,
                        sourceBase,
                        source.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if written > 0 && written < capacity {
                output.removeSubrange(written..<capacity)
                return output
            }
            if let limit, capacity >= limit {
                break
            }
            capacity *= 4
        }
        throw GzipError.inflateFailed
    }
}
