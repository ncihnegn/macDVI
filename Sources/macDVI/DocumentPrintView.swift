import AppKit
import PDFKit

/// Shared setup for document print jobs. Document pages already carry their own
/// margins, so the page is fitted to the sheet without adding printer margins.
enum DocumentPrinting {
    static func printInfo(forPageSize pageSize: CGSize?) -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo(dictionary: [:])
        info.leftMargin = 0
        info.rightMargin = 0
        info.topMargin = 0
        info.bottomMargin = 0
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        if let pageSize, pageSize.width > 0, pageSize.height > 0 {
            info.paperSize = pageSize
        }
        return info
    }

    /// Web documents are paginated by WebKit, so keep the system's paper size
    /// and margins and let the generated print stylesheet handle the layout.
    static func webPrintInfo() -> NSPrintInfo {
        (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo(dictionary: [:])
    }
}

/// Presents PDF pages one per sheet to `NSPrintOperation`.
final class PDFPrintView: NSView {
    private let document: PDFDocument
    private let pageRects: [NSRect]

    let paperSize: CGSize?

    init(document: PDFDocument) {
        self.document = document
        var rects: [NSRect] = []
        var offsetY: CGFloat = 0
        var maxWidth: CGFloat = 1

        for index in 0..<document.pageCount {
            let bounds = document.page(at: index)?.bounds(for: .mediaBox)
                ?? CGRect(origin: .zero, size: ThumbnailPageRenderer.defaultPageSize)
            let size = CGSize(width: max(bounds.width, 1), height: max(bounds.height, 1))
            rects.append(NSRect(x: 0, y: offsetY, width: size.width, height: size.height))
            offsetY += size.height
            maxWidth = max(maxWidth, size.width)
        }

        self.pageRects = rects
        self.paperSize = rects.first?.size
        super.init(frame: NSRect(x: 0, y: 0, width: maxWidth, height: max(offsetY, 1)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pageRects.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        guard page >= 1, page <= pageRects.count else { return .zero }
        return pageRects[page - 1]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for (index, rect) in pageRects.enumerated() where rect.intersects(dirtyRect) {
            guard let page = document.page(at: index) else { continue }
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: context)
            context.restoreGState()
        }
    }
}

/// Presents native DVI pages one per sheet, reusing the vector renderer that
/// also produces PDF previews and thumbnails.
final class DVIPrintView: NSView {
    private let document: DVIDocument
    private let pageRects: [NSRect]
    private let type1FontProvider: OutlineFontProvider
    private let pkFontProvider: PKFontProvider
    private let gfFontProvider: GFFontProvider
    private var fallbackFontCache: [ThumbnailPageRenderer.FallbackFontKey: NSFont] = [:]

    let paperSize: CGSize?

    init(document: DVIDocument) {
        self.document = document
        self.type1FontProvider = OutlineFontProvider(documentURL: document.url)
        self.pkFontProvider = PKFontProvider(documentURL: document.url)
        self.gfFontProvider = GFFontProvider(documentURL: document.url)

        var rects: [NSRect] = []
        var offsetY: CGFloat = 0
        var maxWidth: CGFloat = 1

        for page in document.pages {
            let box = page.mediaBox
            let size = (box.width > 0 && box.height > 0)
                ? box
                : ThumbnailPageRenderer.defaultPageSize
            rects.append(NSRect(x: 0, y: offsetY, width: size.width, height: size.height))
            offsetY += size.height
            maxWidth = max(maxWidth, size.width)
        }

        self.pageRects = rects
        self.paperSize = rects.first?.size
        super.init(frame: NSRect(x: 0, y: 0, width: maxWidth, height: max(offsetY, 1)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: pageRects.count)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        guard page >= 1, page <= pageRects.count else { return .zero }
        return pageRects[page - 1]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for (index, rect) in pageRects.enumerated() where rect.intersects(dirtyRect) {
            let page = document.pages[index]
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            _ = ThumbnailPageRenderer.drawDVIPage(
                page,
                document: document,
                pageSize: rect.size,
                contextSize: rect.size,
                scale: 2.0,
                context: context,
                type1FontProvider: type1FontProvider,
                pkFontProvider: pkFontProvider,
                gfFontProvider: gfFontProvider,
                fallbackFontCache: &fallbackFontCache
            )
            context.restoreGState()
        }
    }
}
