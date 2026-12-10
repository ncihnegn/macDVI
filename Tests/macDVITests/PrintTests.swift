import AppKit
import PDFKit
import XCTest
@testable import macDVI

final class PrintTests: XCTestCase {
    private var examplesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Examples", isDirectory: true)
    }

    func testPDFPrintViewPaginatesEveryPageAtDocumentSize() throws {
        let url = examplesDirectory.appendingPathComponent("multipage.pdf")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Examples/multipage.pdf not found")
        }
        let document = try XCTUnwrap(PDFDocument(url: url))
        let view = PDFPrintView(document: document)

        var range = NSRange()
        XCTAssertTrue(view.knowsPageRange(&range))
        XCTAssertEqual(range.location, 1)
        XCTAssertEqual(range.length, document.pageCount)

        var previousMaxY: CGFloat = 0
        for pageNumber in 1...document.pageCount {
            let page = try XCTUnwrap(document.page(at: pageNumber - 1))
            let rect = view.rectForPage(pageNumber)
            XCTAssertEqual(rect.size, page.bounds(for: .mediaBox).size)
            XCTAssertEqual(rect.minY, previousMaxY, accuracy: 0.001)
            XCTAssertEqual(rect.minX, 0, accuracy: 0.001)
            previousMaxY = rect.maxY
        }

        XCTAssertEqual(view.paperSize, view.rectForPage(1).size)
    }

    func testDVIPrintViewPaginatesEveryPageAtDocumentSize() throws {
        let url = examplesDirectory.appendingPathComponent("multipage.dvi")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("Examples/multipage.dvi not found")
        }
        let document = try DVIParser(url: url).parse()
        XCTAssertGreaterThan(document.pages.count, 1)
        let view = DVIPrintView(document: document)

        var range = NSRange()
        XCTAssertTrue(view.knowsPageRange(&range))
        XCTAssertEqual(range.location, 1)
        XCTAssertEqual(range.length, document.pages.count)

        var previousMaxY: CGFloat = 0
        for (index, page) in document.pages.enumerated() {
            let rect = view.rectForPage(index + 1)
            let expectedSize = (page.mediaBox.width > 0 && page.mediaBox.height > 0)
                ? page.mediaBox
                : ThumbnailPageRenderer.defaultPageSize
            XCTAssertEqual(rect.size, expectedSize)
            XCTAssertEqual(rect.minY, previousMaxY, accuracy: 0.001)
            previousMaxY = rect.maxY
        }

        XCTAssertEqual(view.paperSize, view.rectForPage(1).size)
    }

    func testToolbarProvidesPrintItem() throws {
        let controller = DocumentWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let toolbar = try XCTUnwrap(window.toolbar)

        XCTAssertTrue(controller.toolbarDefaultItemIdentifiers(toolbar).contains(.printDocument))

        let item = try XCTUnwrap(controller.toolbar(
            toolbar,
            itemForItemIdentifier: .printDocument,
            willBeInsertedIntoToolbar: true
        ))
        XCTAssertEqual(item.label, "Print")
        XCTAssertEqual(item.action, #selector(DocumentWindowController.printCurrentDocument(_:)))
        XCTAssertFalse(controller.validateToolbarItem(item), "Print should be disabled without a document")
    }

    func testPrintInfoFitsPageWithoutAddingMargins() {
        let info = DocumentPrinting.printInfo(forPageSize: CGSize(width: 612, height: 792))

        XCTAssertEqual(info.paperSize.width, 612, accuracy: 0.01)
        XCTAssertEqual(info.paperSize.height, 792, accuracy: 0.01)
        XCTAssertEqual(info.leftMargin, 0)
        XCTAssertEqual(info.rightMargin, 0)
        XCTAssertEqual(info.topMargin, 0)
        XCTAssertEqual(info.bottomMargin, 0)
        XCTAssertEqual(info.horizontalPagination, .fit)
        XCTAssertEqual(info.verticalPagination, .fit)
        XCTAssertTrue(info.isHorizontallyCentered)
        XCTAssertTrue(info.isVerticallyCentered)
    }
}
