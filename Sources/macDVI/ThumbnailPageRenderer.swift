import AppKit
import CoreGraphics
import CoreText
import CPostScript
import Foundation

struct ThumbnailRenderPlan {
    let contextSize: CGSize
    let draw: (CGContext) -> Bool
}

enum ThumbnailPageRenderer {
    static let defaultPageSize = CGSize(width: 612, height: 792)
    private static let maxRenderPixelDimension: UInt32 = 2048

    static func makeRenderPlan(
        for url: URL,
        maximumSize: CGSize,
        scale: CGFloat
    ) throws -> ThumbnailRenderPlan {
        if NativePostScriptRenderer.isPostScript(url: url) {
            return try makePostScriptRenderPlan(for: url, maximumSize: maximumSize, scale: scale)
        }
        return try makeDVIRenderPlan(for: url, maximumSize: maximumSize, scale: scale)
    }

    static func renderCGImage(
        for url: URL,
        maximumSize: CGSize,
        scale: CGFloat = 2.0
    ) throws -> CGImage {
        let plan = try makeRenderPlan(for: url, maximumSize: maximumSize, scale: scale)
        let effectiveScale = max(scale, 1.0)
        let pixelWidth = max(Int(ceil(plan.contextSize.width * effectiveScale)), 1)
        let pixelHeight = max(Int(ceil(plan.contextSize.height * effectiveScale)), 1)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw DVIError.malformed("Could not allocate bitmap context for thumbnail rendering.")
        }

        context.scaleBy(
            x: CGFloat(pixelWidth) / max(plan.contextSize.width, 1),
            y: CGFloat(pixelHeight) / max(plan.contextSize.height, 1)
        )

        guard plan.draw(context), let image = context.makeImage() else {
            throw DVIError.malformed("Thumbnail rendering failed for \(url.lastPathComponent).")
        }
        return image
    }

    private static func makePostScriptRenderPlan(
        for url: URL,
        maximumSize: CGSize,
        scale: CGFloat
    ) throws -> ThumbnailRenderPlan {
        let data = try Data(contentsOf: url)
        return try data.withUnsafeBytes { rawBuffer -> ThumbnailRenderPlan in
            guard let baseAddress = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  let handle = ps_document_open(baseAddress, rawBuffer.count) else {
                throw DVIError.malformed("No renderable pages found in PostScript document.")
            }
            defer { ps_document_free(handle) }

            let pageCount = Int(ps_document_page_count(handle))
            guard pageCount > 0 else {
                throw DVIError.malformed("No renderable pages found in PostScript document.")
            }

            var pageSize = defaultPageSize
            var w: Double = defaultPageSize.width
            var h: Double = defaultPageSize.height
            if ps_document_get_page_size(handle, 0, &w, &h) == 0, w > 0, h > 0 {
                pageSize = CGSize(width: w, height: h)
            }

            let contextSize = aspectFitSize(contentSize: pageSize, maximumSize: maximumSize)
            let effectiveScale = max(scale, 1.0)
            let pixelWidth = min(max(UInt32(ceil(contextSize.width * effectiveScale)), 1), maxRenderPixelDimension)
            let pixelHeight = min(max(UInt32(ceil(contextSize.height * effectiveScale)), 1), maxRenderPixelDimension)

            guard let cgImage = renderPostScriptPage(
                handle: handle,
                pageIndex: 0,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            ) else {
                throw DVIError.malformed("Could not render page 1 of PostScript document.")
            }

            return ThumbnailRenderPlan(contextSize: contextSize) { context in
                context.saveGState()
                defer { context.restoreGState() }
                context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fill(CGRect(origin: .zero, size: contextSize))
                context.draw(cgImage, in: CGRect(origin: .zero, size: contextSize))
                return true
            }
        }
    }

    static func renderPostScriptPage(
        handle: OpaquePointer,
        pageIndex: Int,
        pixelWidth: UInt32,
        pixelHeight: UInt32
    ) -> CGImage? {
        let width = max(pixelWidth, 1)
        let height = max(pixelHeight, 1)
        let byteCount = Int(width) * Int(height) * 4
        var pixelData = Data(count: byteCount)

        let success = pixelData.withUnsafeMutableBytes { outBuffer -> Bool in
            guard let outPtr = outBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            return ps_document_render_page_rgba(handle, pageIndex, width, height, outPtr) == 0
        }

        guard success else { return nil }
        guard let provider = CGDataProvider(data: pixelData as CFData) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = [
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            .byteOrder32Big
        ]

        return CGImage(
            width: Int(width),
            height: Int(height),
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: Int(width) * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func makeDVIRenderPlan(
        for url: URL,
        maximumSize: CGSize,
        scale: CGFloat
    ) throws -> ThumbnailRenderPlan {
        let document = try DVIParser(url: url).parse(maxPages: 1)
        guard let page = document.pages.first else {
            throw DVIError.malformed("No pages found in DVI document.")
        }

        let pageSize = (page.mediaBox.width > 0 && page.mediaBox.height > 0) ? page.mediaBox : defaultPageSize
        let contextSize = aspectFitSize(contentSize: pageSize, maximumSize: maximumSize)
        let effectiveScale = max(scale, 1.0)

        let type1FontProvider = OutlineFontProvider(documentURL: url)
        let pkFontProvider = PKFontProvider(documentURL: url)
        let gfFontProvider = GFFontProvider(documentURL: url)
        var fallbackFontCache: [FallbackFontKey: NSFont] = [:]

        return ThumbnailRenderPlan(contextSize: contextSize) { context in
            drawDVIPage(
                page,
                document: document,
                pageSize: pageSize,
                contextSize: contextSize,
                scale: effectiveScale,
                context: context,
                type1FontProvider: type1FontProvider,
                pkFontProvider: pkFontProvider,
                gfFontProvider: gfFontProvider,
                fallbackFontCache: &fallbackFontCache
            )
        }
    }

    static func drawDVIPage(
        _ page: DVIPage,
        document: DVIDocument,
        pageSize: CGSize,
        contextSize: CGSize,
        scale: CGFloat,
        context: CGContext,
        type1FontProvider: OutlineFontProvider,
        pkFontProvider: PKFontProvider,
        gfFontProvider: GFFontProvider,
        fallbackFontCache: inout [FallbackFontKey: NSFont]
    ) -> Bool {
        let zoom = contextSize.width / max(pageSize.width, 1)
        let effectiveScale = max(scale, 1.0)

        context.saveGState()
        defer { context.restoreGState() }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: contextSize))

        // Flip to top-left origin to match DVI coordinates.
        context.translateBy(x: 0, y: contextSize.height)
        context.scaleBy(x: 1, y: -1)
        let pageBounds = CGRect(origin: .zero, size: contextSize)
        context.clip(to: pageBounds)

        let previousNSContext = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previousNSContext }

        let inlinePSItems = page.items.compactMap { item -> PostScriptInlineItem? in
            guard case .psInline(let ps) = item else { return nil }
            return ps
        }
        if !inlinePSItems.isEmpty && inlinePSItems.contains(where: { $0.hasVisualCommands }) {
            let pixelWidth = min(max(UInt32(ceil(contextSize.width * effectiveScale)), 1), maxRenderPixelDimension)
            let pixelHeight = min(max(UInt32(ceil(contextSize.height * effectiveScale)), 1), maxRenderPixelDimension)
            if let psImage = NativePostScriptRenderer.shared.renderInlinePostScript(
                documentHeaders: document.postScriptHeaders,
                inlineItems: inlinePSItems,
                pageWidth: contextSize.width,
                pageHeight: contextSize.height,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            ) {
                context.saveGState()
                context.translateBy(x: 0, y: contextSize.height)
                context.scaleBy(x: 1, y: -1)
                context.draw(psImage, in: pageBounds)
                context.restoreGState()
            }
        }

        for item in page.items {
            switch item {
            case .glyph(let glyph):
                drawGlyph(
                    glyph,
                    zoom: zoom,
                    document: document,
                    context: context,
                    type1FontProvider: type1FontProvider,
                    pkFontProvider: pkFontProvider,
                    gfFontProvider: gfFontProvider,
                    fallbackFontCache: &fallbackFontCache
                )
            case .nativeGlyphArray(let glyphArray):
                drawNativeGlyphArray(
                    glyphArray,
                    zoom: zoom,
                    document: document,
                    context: context,
                    type1FontProvider: type1FontProvider
                )
            case .rule(let rule):
                drawRule(rule, zoom: zoom, context: context)
            case .postScriptPage(let psPage):
                drawPostScriptPage(psPage, pageBounds: pageBounds, scale: effectiveScale, context: context)
            case .psGraphic(let psGraphic):
                drawPSGraphic(psGraphic, zoom: zoom, scale: effectiveScale, document: document, context: context)
            case .pic(let pic):
                drawXDVPic(pic, zoom: zoom, document: document, context: context)
            case .psInline, .special:
                continue
            }
        }

        return true
    }

    private static func aspectFitSize(contentSize: CGSize, maximumSize: CGSize) -> CGSize {
        let safeW = max(contentSize.width, 1)
        let safeH = max(contentSize.height, 1)
        let maxW = max(maximumSize.width, 1)
        let maxH = max(maximumSize.height, 1)
        let ratio = min(maxW / safeW, maxH / safeH)
        return CGSize(width: max(floor(safeW * ratio), 1), height: max(floor(safeH * ratio), 1))
    }

    private static func drawGlyph(
        _ glyph: DVIGlyph,
        zoom: CGFloat,
        document: DVIDocument,
        context: CGContext,
        type1FontProvider: OutlineFontProvider,
        pkFontProvider: PKFontProvider,
        gfFontProvider: GFFontProvider,
        fallbackFontCache: inout [FallbackFontKey: NSFont]
    ) {
        let definition = document.fonts[glyph.fontNumber]
        let texName = definition?.name ?? ""

        if let definition,
           let outlineFont = type1FontProvider.font(for: definition),
           let glyphPath = outlinePath(for: glyph, font: outlineFont, texName: texName) {
            let x = CGFloat(glyph.x) * zoom
            let baseline = CGFloat(glyph.baselineY) * zoom
            let scale = max(CGFloat(glyph.fontSize) * zoom / CGFloat(outlineFont.unitsPerEm), 0.001)
            // Oblique shapes synthesized by the dvips map (SlantFont / ExtendFont).
            let mapTransform = type1FontProvider.mapTransform(for: definition)
            context.saveGState()
            context.translateBy(x: x, y: baseline)
            context.scaleBy(x: scale * mapTransform.extend, y: -scale)
            if mapTransform.slant != 0 {
                // Positive SlantFont leans the glyphs to the right; the context is y-flipped.
                context.concatenate(CGAffineTransform(1, 0, mapTransform.slant, 1, 0, 0))
            }
            context.addPath(glyphPath)
            context.setFillColor(cgColor(from: glyph.color))
            context.fillPath()
            context.restoreGState()
            return
        }

        if let definition,
           let pkFont = pkFontProvider.font(for: definition),
           let pkGlyph = pkFont.glyphs[glyph.characterCode],
           pkGlyph.width > 0, pkGlyph.height > 0,
           let mask = pkFontProvider.maskImage(for: pkGlyph, fontKey: definition.texName.lowercased()) {
            drawBitmapMask(
                mask,
                width: pkGlyph.width,
                height: pkGlyph.height,
                hoff: pkGlyph.hoff,
                voff: pkGlyph.voff,
                pointsPerPixel: pkFont.pointsPerPixel,
                glyph: glyph,
                zoom: zoom,
                context: context
            )
            return
        }

        if let definition,
           let gfFont = gfFontProvider.font(for: definition),
           let gfGlyph = gfFont.glyphs[glyph.characterCode],
           gfGlyph.width > 0, gfGlyph.height > 0,
           let mask = gfFontProvider.maskImage(for: gfGlyph, fontKey: definition.texName.lowercased()) {
            drawBitmapMask(
                mask,
                width: gfGlyph.width,
                height: gfGlyph.height,
                hoff: gfGlyph.hoff,
                voff: gfGlyph.voff,
                pointsPerPixel: gfFont.pointsPerPixel,
                glyph: glyph,
                zoom: zoom,
                context: context
            )
            return
        }

        let x = CGFloat(glyph.x) * zoom
        let baseline = CGFloat(glyph.baselineY) * zoom
        let font = fallbackNSFont(for: definition, glyph: glyph, zoom: zoom, cache: &fallbackFontCache)
        let text = TeXGlyphMapper.string(for: glyph.characterCode, fontName: texName)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text != "\u{FFFD}" else {
            return
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(
                calibratedRed: CGFloat(glyph.color.red),
                green: CGFloat(glyph.color.green),
                blue: CGFloat(glyph.color.blue),
                alpha: CGFloat(glyph.color.alpha)
            )
        ]
        (text as NSString).draw(at: NSPoint(x: x, y: baseline - font.ascender), withAttributes: attributes)
    }

    private static func drawBitmapMask(
        _ mask: CGImage,
        width: Int,
        height: Int,
        hoff: Int,
        voff: Int,
        pointsPerPixel: Double,
        glyph: DVIGlyph,
        zoom: CGFloat,
        context: CGContext
    ) {
        let scale = CGFloat(pointsPerPixel) * zoom
        let x = CGFloat(glyph.x) * zoom - CGFloat(hoff) * scale
        let baseline = CGFloat(glyph.baselineY) * zoom
        let top = baseline - CGFloat(voff) * scale
        let drawRect = CGRect(x: x, y: top, width: CGFloat(width) * scale, height: CGFloat(height) * scale)

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: drawRect.minX, y: drawRect.maxY)
        context.scaleBy(x: 1, y: -1)
        let local = CGRect(x: 0, y: 0, width: drawRect.width, height: drawRect.height)
        context.clip(to: local, mask: mask)
        context.setFillColor(cgColor(from: glyph.color))
        context.fill(local)
    }

    private static func drawNativeGlyphArray(
        _ glyphArray: DVINativeGlyphArray,
        zoom: CGFloat,
        document: DVIDocument,
        context: CGContext,
        type1FontProvider: OutlineFontProvider
    ) {
        let definition = document.fonts[glyphArray.fontNumber]
        guard let outlineFont = definition.flatMap({ type1FontProvider.font(for: $0) }) else {
            return
        }

        let baseX = CGFloat(glyphArray.x) * zoom
        let baseY = CGFloat(glyphArray.baselineY) * zoom
        let fontSize = max(CGFloat(glyphArray.fontSize) * zoom, 0.5)
        let extend = CGFloat(definition?.nativeExtend ?? 1.0)
        let slant = CGFloat(definition?.nativeSlant ?? 0.0)
        let scale = max(fontSize / CGFloat(outlineFont.unitsPerEm), 0.001)

        context.saveGState()
        context.setFillColor(cgColor(from: glyphArray.color))

        for pos in glyphArray.glyphs {
            guard let path = outlineFont.path(forGlyphID: CGGlyph(pos.glyphID)) else { continue }
            let gx = baseX + CGFloat(pos.x) * zoom
            let gy = baseY + CGFloat(pos.y) * zoom
            context.saveGState()
            context.translateBy(x: gx, y: gy)
            var transform = CGAffineTransform.identity.scaledBy(x: scale * extend, y: -scale)
            if slant != 0 {
                // Matches the on-screen path: the native slant takes the opposite shear
                // here (see the note in draw(nativeGlyphArray:)).
                transform = transform.concatenating(CGAffineTransform(1, 0, -slant, 1, 0, 0))
            }
            context.concatenate(transform)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }

        context.restoreGState()
    }

    private static func drawRule(_ rule: DVIRule, zoom: CGFloat, context: CGContext) {
        context.saveGState()
        context.setFillColor(cgColor(from: rule.color))
        let rect = CGRect(
            x: CGFloat(rule.x) * zoom,
            y: CGFloat(rule.y) * zoom,
            width: max(CGFloat(rule.width) * zoom, 0.5),
            height: max(CGFloat(rule.height) * zoom, 0.5)
        )
        context.fill(rect)
        context.restoreGState()
    }

    private static func drawPostScriptPage(
        _ psPage: PostScriptPageItem,
        pageBounds: CGRect,
        scale: CGFloat,
        context: CGContext
    ) {
        guard FileManager.default.isReadableFile(atPath: psPage.postScriptURL.path) else { return }
        let pixelWidth = min(max(UInt32(ceil(pageBounds.width * scale)), 1), maxRenderPixelDimension)
        let pixelHeight = min(max(UInt32(ceil(pageBounds.height * scale)), 1), maxRenderPixelDimension)
        guard let cgImage = NativePostScriptRenderer.shared.renderPage(
            url: psPage.postScriptURL,
            pageIndex: psPage.pageIndex,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        ) else { return }

        context.saveGState()
        context.translateBy(x: pageBounds.minX, y: pageBounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(cgImage, in: CGRect(origin: .zero, size: pageBounds.size))
        context.restoreGState()
    }

    private static func drawPSGraphic(
        _ psGraphic: PostScriptGraphicItem,
        zoom: CGFloat,
        scale: CGFloat,
        document: DVIDocument,
        context: CGContext
    ) {
        guard let resolvedURL = resolveGraphicURL(path: psGraphic.filePath, relativeTo: document.url) else {
            return
        }

        let renderWidth = CGFloat(psGraphic.targetWidth) * zoom
        let renderHeight = CGFloat(psGraphic.targetHeight) * zoom
        let pixelWidth = min(max(UInt32(ceil(renderWidth * scale * 2.0)), 100), maxRenderPixelDimension)
        let pixelHeight = min(max(UInt32(ceil(renderHeight * scale * 2.0)), 100), maxRenderPixelDimension)
        let graphicX = CGFloat(psGraphic.x + psGraphic.hoffset) * zoom
        let graphicY = CGFloat(psGraphic.y + psGraphic.voffset) * zoom - renderHeight
        let graphicRect = CGRect(x: graphicX, y: graphicY, width: renderWidth, height: renderHeight)

        context.saveGState()
        defer { context.restoreGState() }
        if psGraphic.clip {
            context.clip(to: graphicRect)
        }
        context.translateBy(x: graphicRect.minX, y: graphicRect.maxY)
        context.scaleBy(x: 1, y: -1)

        let ext = resolvedURL.pathExtension.lowercased()
        if ext == "pdf",
           let pdfDoc = CGPDFDocument(resolvedURL as CFURL),
           let pdfPage = pdfDoc.page(at: 1) {
            let box = pdfPage.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return }
            context.scaleBy(x: graphicRect.width / box.width, y: graphicRect.height / box.height)
            context.drawPDFPage(pdfPage)
        } else if NativePostScriptRenderer.isPostScript(url: resolvedURL),
                  let cgImage = NativePostScriptRenderer.shared.renderPage(
                      url: resolvedURL,
                      pageIndex: 0,
                      pixelWidth: pixelWidth,
                      pixelHeight: pixelHeight,
                      boundingBox: CGRect(
                          x: psGraphic.llx,
                          y: psGraphic.lly,
                          width: max(psGraphic.urx - psGraphic.llx, 1),
                          height: max(psGraphic.ury - psGraphic.lly, 1)
                      )
                  ) {
            context.draw(cgImage, in: CGRect(origin: .zero, size: graphicRect.size))
        } else if let image = NSImage(contentsOf: resolvedURL),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            context.draw(cgImage, in: CGRect(origin: .zero, size: graphicRect.size))
        }
    }

    private static func drawXDVPic(
        _ pic: XDVPicItem,
        zoom: CGFloat,
        document: DVIDocument,
        context: CGContext
    ) {
        guard let resolvedURL = resolveGraphicURL(path: pic.path, relativeTo: document.url) else {
            return
        }

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: CGFloat(pic.x) * zoom, y: CGFloat(pic.y) * zoom)

        if pic.transform.count == 6 {
            let t = pic.transform
            context.concatenate(CGAffineTransform(
                a: CGFloat(t[0]) * zoom,
                b: CGFloat(t[1]) * zoom,
                c: CGFloat(t[2]) * zoom,
                d: CGFloat(t[3]) * zoom,
                tx: CGFloat(t[4]) * zoom,
                ty: CGFloat(t[5]) * zoom
            ))
        }

        let ext = resolvedURL.pathExtension.lowercased()
        if ext == "pdf",
           let pdfDoc = CGPDFDocument(resolvedURL as CFURL),
           let pdfPage = pdfDoc.page(at: max(pic.pageNumber, 1)) {
            let box = pdfPage.getBoxRect(.mediaBox)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -box.height)
            context.drawPDFPage(pdfPage)
        } else if NativePostScriptRenderer.isPostScript(url: resolvedURL),
                  let cgImage = NativePostScriptRenderer.shared.renderPage(
                      url: resolvedURL,
                      pageIndex: max(pic.pageNumber - 1, 0),
                      pixelWidth: 800,
                      pixelHeight: 800
                  ) {
            let w = CGFloat(cgImage.width)
            let h = CGFloat(cgImage.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -h)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        } else if let image = NSImage(contentsOf: resolvedURL),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let w = CGFloat(cgImage.width)
            let h = CGFloat(cgImage.height)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -h)
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    private static func resolveGraphicURL(path: String, relativeTo documentURL: URL) -> URL? {
        let candidate: URL?
        if path.hasPrefix("/") {
            candidate = URL(fileURLWithPath: path)
        } else {
            let local = documentURL.deletingLastPathComponent().appendingPathComponent(path)
            if FileManager.default.isReadableFile(atPath: local.path) {
                candidate = local
            } else if let found = TeXFileLocator.findFile(named: path) {
                candidate = URL(fileURLWithPath: found)
            } else {
                candidate = nil
            }
        }
        guard let url = candidate, FileManager.default.isReadableFile(atPath: url.path) else {
            return nil
        }
        return url
    }

    private static func outlinePath(for glyph: DVIGlyph, font: OutlineFont, texName: String) -> CGPath? {
        let glyphName = TeXGlyphMapper.glyphName(for: glyph.characterCode, fontName: texName)
        if font.kind == .type1, let glyphName, let path = font.path(forGlyphNamed: glyphName) {
            return path
        }
        let mapped = TeXGlyphMapper.string(for: glyph.characterCode, fontName: texName)
        if let scalar = mapped.unicodeScalars.first, let path = font.path(forUnicode: scalar.value) {
            return path
        }
        if let glyphName, let path = font.path(forGlyphNamed: glyphName) {
            return path
        }
        if let scalar = UnicodeScalar(glyph.characterCode), let path = font.path(forUnicode: scalar.value) {
            return path
        }
        return nil
    }

    private static func fallbackNSFont(
        for definition: DVIFontDefinition?,
        glyph: DVIGlyph,
        zoom: CGFloat,
        cache: inout [FallbackFontKey: NSFont]
    ) -> NSFont {
        let texName = definition?.name.lowercased() ?? ""
        let size = max(CGFloat(glyph.fontSize) * zoom, 0.5)
        let key = FallbackFontKey(fontNumber: glyph.fontNumber, pointSizeTenths: Int((size * 10).rounded()))
        if let cached = cache[key] {
            return cached
        }

        let font: NSFont
        if texName.contains("tt") {
            font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        } else if texName.hasPrefix("cmsy") || texName.hasPrefix("cmex") || texName.hasPrefix("msam") || texName.hasPrefix("msbm") {
            font = NSFont(name: "Symbol", size: size) ?? NSFont.systemFont(ofSize: size)
        } else {
            var base = NSFont(name: "Times New Roman", size: size)
                ?? NSFont(name: "Times", size: size)
                ?? NSFont.systemFont(ofSize: size)
            let manager = NSFontManager.shared
            if texName.contains("bx") || texName.contains("bold") || texName.contains("cmb") {
                base = manager.convert(base, toHaveTrait: .boldFontMask)
            }
            if texName.contains("ti") || texName.contains("sl") || texName.hasPrefix("cmmi") {
                base = manager.convert(base, toHaveTrait: .italicFontMask)
            }
            font = base
        }

        cache[key] = font
        return font
    }

    private static func cgColor(from dviColor: DVIColor) -> CGColor {
        CGColor(
            red: CGFloat(dviColor.red),
            green: CGFloat(dviColor.green),
            blue: CGFloat(dviColor.blue),
            alpha: CGFloat(dviColor.alpha)
        )
    }

    struct FallbackFontKey: Hashable {
        let fontNumber: Int
        let pointSizeTenths: Int
    }
}
