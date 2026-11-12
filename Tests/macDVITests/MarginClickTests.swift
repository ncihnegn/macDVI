import XCTest
import AppKit
import PDFKit
@testable import macDVI

/// Regression tests for the freeze where clicking in a PDF page margin handed the
/// event to PDFView.mouseDown. Its nested tracking loop then rebuilt the selection
/// through -[PDFPage selectionForAll] on every update and never returned control to
/// the run loop, leaving a window unresponsive at ~100% CPU while its footprint
/// climbed into the gigabytes.
///
/// PDFKit's blocking loop only reproduces against a live window-server session, so
/// these tests pin the gate `mouseDown` uses to decide whether PDFKit may see the
/// event: forcing `canStartSelection(at:)` to always return true makes
/// `testPageMarginClickIsNotHandedToPDFKit` fail.
final class MarginClickTests: XCTestCase {
    private func makePDFView() throws -> (view: MacDVIPDFView, document: PDFDocument) {
        let url = URL(fileURLWithPath: "Examples/sample.pdf")
        let document = try XCTUnwrap(PDFDocument(url: url), "Examples/sample.pdf should load")

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.titled, .resizable],
                              backing: .buffered,
                              defer: false)
        let view = MacDVIPDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        view.document = document
        view.scaleFactor = 1.0
        window.contentView = view
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        return (view, document)
    }

    /// 3 pt inside the top-left corner of the first page: blank margin, no glyph.
    private func marginPoint(for document: PDFDocument, in view: MacDVIPDFView) throws -> (page: CGPoint, view: CGPoint) {
        let page = try XCTUnwrap(document.page(at: 0))
        let mediaBox = page.bounds(for: .mediaBox)
        let pagePoint = CGPoint(x: mediaBox.minX + 3, y: mediaBox.maxY - 3)
        return (pagePoint, view.convert(pagePoint, from: page))
    }

    func testPageMarginClickIsNotHandedToPDFKit() throws {
        let (view, document) = try makePDFView()
        let points = try marginPoint(for: document, in: view)

        XCTAssertEqual(document.page(at: 0)?.characterIndex(at: points.page), NSNotFound,
                       "fixture page corner is expected to contain no text")
        XCTAssertNil(document.page(at: 0)?.annotation(at: points.page))
        XCTAssertFalse(view.canStartSelection(at: points.view),
                       "a click on blank page margin must not enter PDFKit's selection tracking")
    }

    func testTextClickIsStillHandedToPDFKit() throws {
        let (view, document) = try makePDFView()
        let page = try XCTUnwrap(document.page(at: 0))
        let mediaBox = page.bounds(for: .mediaBox)

        var textPagePoint: CGPoint?
        for y in stride(from: mediaBox.minY + 18, to: mediaBox.maxY, by: 4) {
            for x in stride(from: mediaBox.minX + 18, to: mediaBox.maxX, by: 4) {
                let candidate = CGPoint(x: x, y: y)
                if page.characterIndex(at: candidate) != NSNotFound {
                    textPagePoint = candidate
                    break
                }
            }
            if textPagePoint != nil { break }
        }

        let onText = try XCTUnwrap(textPagePoint, "fixture page should contain text")
        XCTAssertTrue(view.canStartSelection(at: view.convert(onText, from: page)),
                      "clicks on text must still reach PDFKit so selection keeps working")
    }
}
