import AppKit
import CoreGraphics
import CPostScript
import Foundation

enum PreviewDocumentRenderer {
    static let defaultPageSize = ThumbnailPageRenderer.defaultPageSize
    private static let maxPreviewRasterDimension: CGFloat = 1800

    static func quickPageSize(for url: URL) -> CGSize {
        let ext = url.pathExtension.lowercased()
        guard ext == "ps" || ext == "eps" else {
            return defaultPageSize
        }

        guard let handle = try? FileHandle(forReadingFrom: url),
              let prefixData = try? handle.read(upToCount: 16_384),
              !prefixData.isEmpty else {
            return defaultPageSize
        }
        try? handle.close()

        let header = String(decoding: prefixData, as: UTF8.self)
        var boundingBoxSize: CGSize?

        for rawLine in header.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let pageSize = parsePageSizeDirective(line) {
                return pageSize
            }
            if boundingBoxSize == nil, let bbox = parseBoundingBoxDirective(line) {
                boundingBoxSize = bbox
            }
        }

        return boundingBoxSize ?? defaultPageSize
    }

    static func renderPDFData(
        for url: URL,
        maxPages: Int? = nil,
        timeBudget: TimeInterval = 12.0
    ) throws -> Data {
        TeXFileLocator.allowSubprocessLookup = false

        if NativePostScriptRenderer.isPostScript(url: url) {
            return try renderPostScriptPDFData(for: url, maxPages: maxPages, timeBudget: timeBudget)
        }
        return try renderDVIPDFData(for: url, maxPages: maxPages, timeBudget: timeBudget)
    }

    private static func renderPostScriptPDFData(
        for url: URL,
        maxPages: Int?,
        timeBudget: TimeInterval
    ) throws -> Data {
        let data = try Data(contentsOf: url)
        return try data.withUnsafeBytes { rawBuffer -> Data in
            guard let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  let handle = ps_document_open(baseAddress, rawBuffer.count) else {
                throw DVIError.malformed("Could not open PostScript document.")
            }
            defer { ps_document_free(handle) }

            let totalPages = Int(ps_document_page_count(handle))
            guard totalPages > 0 else {
                throw DVIError.malformed("No renderable pages found in PostScript document.")
            }

            let pageLimit = max(min(totalPages, maxPages ?? 50), 1)
            let initialPageSize = postScriptPageSize(handle: handle, pageIndex: 0)
            let (pdfData, pdfContext) = try makePDFContext(initialSize: initialPageSize)

            let startTime = Date()
            for pageIndex in 0..<pageLimit {
                if pageIndex > 0 && Date().timeIntervalSince(startTime) > timeBudget {
                    break
                }

                try autoreleasepool {
                    let pageSize = postScriptPageSize(handle: handle, pageIndex: pageIndex)
                    let rawWidth = pageSize.width * 2.0
                    let rawHeight = pageSize.height * 2.0
                    let clampScale = min(1.0, maxPreviewRasterDimension / max(rawWidth, rawHeight, 1.0))
                    let pixelWidth = max(UInt32(ceil(rawWidth * clampScale)), 1)
                    let pixelHeight = max(UInt32(ceil(rawHeight * clampScale)), 1)

                    guard let cgImage = ThumbnailPageRenderer.renderPostScriptPage(
                        handle: handle,
                        pageIndex: pageIndex,
                        pixelWidth: pixelWidth,
                        pixelHeight: pixelHeight
                    ) else {
                        if pageIndex == 0 {
                            throw DVIError.malformed("Could not render page 1 of PostScript document.")
                        }
                        return
                    }

                    var pageBox = CGRect(origin: .zero, size: pageSize)
                    let boxData = withUnsafeBytes(of: &pageBox) { Data($0) }
                    let pageInfo = [kCGPDFContextMediaBox as String: boxData] as CFDictionary

                    pdfContext.beginPDFPage(pageInfo)
                    pdfContext.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    pdfContext.fill(pageBox)
                    pdfContext.draw(cgImage, in: pageBox)
                    pdfContext.endPDFPage()
                }
            }

            pdfContext.closePDF()
            return pdfData as Data
        }
    }

    private static func renderDVIPDFData(
        for url: URL,
        maxPages: Int?,
        timeBudget: TimeInterval
    ) throws -> Data {
        let pageLimit = max(maxPages ?? 100, 1)
        let document = try DVIParser(url: url).parse(maxPages: pageLimit)
        guard let firstPage = document.pages.first else {
            throw DVIError.malformed("No pages found in DVI document.")
        }

        let initialSize = validPageSize(firstPage.mediaBox)
        let (pdfData, pdfContext) = try makePDFContext(initialSize: initialSize)

        let type1FontProvider = OutlineFontProvider(documentURL: url)
        let pkFontProvider = PKFontProvider(documentURL: url)
        let gfFontProvider = GFFontProvider(documentURL: url)
        var fallbackFontCache: [ThumbnailPageRenderer.FallbackFontKey: NSFont] = [:]

        let startTime = Date()
        for (index, page) in document.pages.prefix(pageLimit).enumerated() {
            if index > 0 && Date().timeIntervalSince(startTime) > timeBudget {
                break
            }

            autoreleasepool {
                let pageSize = validPageSize(page.mediaBox)
                var pageBox = CGRect(origin: .zero, size: pageSize)
                let boxData = withUnsafeBytes(of: &pageBox) { Data($0) }
                let pageInfo = [kCGPDFContextMediaBox as String: boxData] as CFDictionary

                pdfContext.beginPDFPage(pageInfo)
                _ = ThumbnailPageRenderer.drawDVIPage(
                    page,
                    document: document,
                    pageSize: pageSize,
                    contextSize: pageSize,
                    scale: 2.0,
                    context: pdfContext,
                    type1FontProvider: type1FontProvider,
                    pkFontProvider: pkFontProvider,
                    gfFontProvider: gfFontProvider,
                    fallbackFontCache: &fallbackFontCache
                )
                pdfContext.endPDFPage()
            }
        }

        pdfContext.closePDF()
        return pdfData as Data
    }

    private static func makePDFContext(initialSize: CGSize) throws -> (NSMutableData, CGContext) {
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            throw DVIError.malformed("Could not create PDF data consumer.")
        }
        var mediaBox = CGRect(origin: .zero, size: initialSize)
        guard let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw DVIError.malformed("Could not create PDF graphics context.")
        }
        return (pdfData, pdfContext)
    }

    private static func postScriptPageSize(handle: OpaquePointer, pageIndex: Int) -> CGSize {
        var width: Double = defaultPageSize.width
        var height: Double = defaultPageSize.height
        if ps_document_get_page_size(handle, pageIndex, &width, &height) == 0,
           width > 0, height > 0 {
            return CGSize(width: width, height: height)
        }
        return defaultPageSize
    }

    private static func validPageSize(_ size: CGSize) -> CGSize {
        (size.width > 0 && size.height > 0) ? size : defaultPageSize
    }

    private static func parsePageSizeDirective(_ line: String) -> CGSize? {
        guard let range = line.range(of: "/PageSize"),
              let openBracket = line[range.upperBound...].firstIndex(of: "["),
              let closeBracket = line[line.index(after: openBracket)...].firstIndex(of: "]") else {
            return nil
        }
        let content = line[line.index(after: openBracket)..<closeBracket]
        let parts = content.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2,
              let width = Double(parts[0]),
              let height = Double(parts[1]),
              width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }

    private static func parseBoundingBoxDirective(_ line: String) -> CGSize? {
        let prefix: String
        if line.hasPrefix("%%HiResBoundingBox:") {
            prefix = "%%HiResBoundingBox:"
        } else if line.hasPrefix("%%BoundingBox:") {
            prefix = "%%BoundingBox:"
        } else {
            return nil
        }

        let parts = line.dropFirst(prefix.count).split(whereSeparator: \.isWhitespace)
        guard parts.count == 4,
              let llx = Double(parts[0]),
              let lly = Double(parts[1]),
              let urx = Double(parts[2]),
              let ury = Double(parts[3]) else {
            return nil
        }
        let width = abs(urx - llx)
        let height = abs(ury - lly)
        guard width > 0, height > 0 else {
            return nil
        }
        return CGSize(width: width, height: height)
    }
}
