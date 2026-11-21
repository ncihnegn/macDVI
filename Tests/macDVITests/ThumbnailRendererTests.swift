import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import macDVI

final class ThumbnailRendererTests: XCTestCase {
    private var examplesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Examples", isDirectory: true)
    }

    func testDVIParserMaxPagesStopsAfterPageOne() throws {
        let multipageURL = examplesDirectory.appendingPathComponent("multipage.dvi")
        let fullDoc = try DVIParser(url: multipageURL).parse()
        XCTAssertGreaterThan(fullDoc.pages.count, 1)

        let firstPageOnly = try DVIParser(url: multipageURL).parse(maxPages: 1)
        XCTAssertEqual(firstPageOnly.pages.count, 1)
    }

    func testTeXFileLocatorResolvesFontsWithoutSubprocesses() {
        let original = TeXFileLocator.allowSubprocessLookup
        TeXFileLocator.allowSubprocessLookup = false
        defer { TeXFileLocator.allowSubprocessLookup = original }

        let tfmPath = TeXFileLocator.findTFM(named: "cmr10")
        let pfbPath = TeXFileLocator.findFile(named: "cmr10.pfb")
        XCTAssertNotNil(tfmPath)
        XCTAssertNotNil(pfbPath)
    }

    func testRenderSampleDVIProducesNonBlankAspectPreservedImage() throws {
        let original = TeXFileLocator.allowSubprocessLookup
        TeXFileLocator.allowSubprocessLookup = false
        defer { TeXFileLocator.allowSubprocessLookup = original }

        let sampleURL = examplesDirectory.appendingPathComponent("sample.dvi")
        let image = try ThumbnailPageRenderer.renderCGImage(
            for: sampleURL,
            maximumSize: CGSize(width: 256, height: 256),
            scale: 2.0
        )

        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        XCTAssertLessThanOrEqual(image.width, 512)
        XCTAssertLessThanOrEqual(image.height, 512)
        XCTAssertGreaterThan(image.height, image.width)
        XCTAssertTrue(containsNonWhitePixels(image))
    }

    func testRenderMultipageDVIProducesNonBlankImage() throws {
        let original = TeXFileLocator.allowSubprocessLookup
        TeXFileLocator.allowSubprocessLookup = false
        defer { TeXFileLocator.allowSubprocessLookup = original }

        let multipageURL = examplesDirectory.appendingPathComponent("multipage.dvi")
        let image = try ThumbnailPageRenderer.renderCGImage(
            for: multipageURL,
            maximumSize: CGSize(width: 256, height: 256),
            scale: 2.0
        )

        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        XCTAssertTrue(containsNonWhitePixels(image))
    }

    func testRenderSamplePSProducesNonBlankAspectPreservedImage() throws {
        let samplePSURL = examplesDirectory.appendingPathComponent("sample.ps")
        let image = try ThumbnailPageRenderer.renderCGImage(
            for: samplePSURL,
            maximumSize: CGSize(width: 256, height: 256),
            scale: 2.0
        )

        XCTAssertGreaterThan(image.width, 0)
        XCTAssertGreaterThan(image.height, 0)
        XCTAssertLessThanOrEqual(image.width, 512)
        XCTAssertLessThanOrEqual(image.height, 512)
        XCTAssertTrue(containsNonWhitePixels(image))
    }

    func testPreviewPDFRenderSampleDVI() throws {
        let original = TeXFileLocator.allowSubprocessLookup
        defer { TeXFileLocator.allowSubprocessLookup = original }

        let sampleURL = examplesDirectory.appendingPathComponent("sample.dvi")
        let pdfData = try PreviewDocumentRenderer.renderPDFData(for: sampleURL)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))

        XCTAssertEqual(pdfDoc.pageCount, 1)
        let pageImage = try XCTUnwrap(rasterizeFirstPage(of: pdfDoc))
        XCTAssertTrue(containsNonWhitePixels(pageImage))
    }

    func testPreviewPDFRenderMultipageDVI() throws {
        let original = TeXFileLocator.allowSubprocessLookup
        defer { TeXFileLocator.allowSubprocessLookup = original }

        let multipageURL = examplesDirectory.appendingPathComponent("multipage.dvi")
        let fullPDFData = try PreviewDocumentRenderer.renderPDFData(for: multipageURL)
        let fullPDF = try XCTUnwrap(PDFDocument(data: fullPDFData))
        XCTAssertEqual(fullPDF.pageCount, 3)

        let fullPageImage = try XCTUnwrap(rasterizeFirstPage(of: fullPDF))
        XCTAssertTrue(containsNonWhitePixels(fullPageImage))

        let cappedPDFData = try PreviewDocumentRenderer.renderPDFData(for: multipageURL, maxPages: 1)
        let cappedPDF = try XCTUnwrap(PDFDocument(data: cappedPDFData))
        XCTAssertEqual(cappedPDF.pageCount, 1)
    }

    func testPreviewPDFRenderSamplePS() throws {
        let samplePSURL = examplesDirectory.appendingPathComponent("sample.ps")
        let pdfData = try PreviewDocumentRenderer.renderPDFData(for: samplePSURL)
        let pdfDoc = try XCTUnwrap(PDFDocument(data: pdfData))

        XCTAssertGreaterThanOrEqual(pdfDoc.pageCount, 1)
        let pageImage = try XCTUnwrap(rasterizeFirstPage(of: pdfDoc))
        XCTAssertTrue(containsNonWhitePixels(pageImage))
    }

    private func rasterizeFirstPage(of pdfDocument: PDFDocument) -> CGImage? {
        guard let page = pdfDocument.page(at: 0) else { return nil }
        let thumbnail = page.thumbnail(of: CGSize(width: 300, height: 400), for: .mediaBox)
        return thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private func containsNonWhitePixels(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return false
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var nonWhiteCount = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[offset] < 245 || pixels[offset + 1] < 245 || pixels[offset + 2] < 245 {
                nonWhiteCount += 1
                if nonWhiteCount >= 20 {
                    return true
                }
            }
        }
        return false
    }
}
