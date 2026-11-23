import AppKit
import Compression
import XCTest
@testable import macDVI

final class SVGDocumentTests: XCTestCase {
    // MARK: - Detection and sizing

    func testDetectionByExtensionAndContent() throws {
        XCTAssertTrue(DVIDocumentLoader.isSVG(url: URL(fileURLWithPath: "Examples/sample.svg")))
        let extensionless = try makeTempFile(
            name: "drawing",
            contents: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8)
        )
        XCTAssertTrue(DVIDocumentLoader.isSVG(url: extensionless))
        XCTAssertFalse(DVIDocumentLoader.isSVG(url: URL(fileURLWithPath: "Examples/sample.dvi")))
        XCTAssertFalse(DVIDocumentLoader.isSVG(url: URL(fileURLWithPath: "README.md")))
    }

    func testCSSLengthConversion() {
        XCTAssertEqual(length("96px"), 96, accuracy: 0.001)
        XCTAssertEqual(length("72pt"), 96, accuracy: 0.01)
        XCTAssertEqual(length("1in"), 96, accuracy: 0.001)
        XCTAssertEqual(length("2.54cm"), 96, accuracy: 0.01)
        XCTAssertEqual(length("25.4mm"), 96, accuracy: 0.01)
        XCTAssertEqual(length("6pc"), 96, accuracy: 0.001)
        XCTAssertEqual(length("480"), 480, accuracy: 0.001)
        XCTAssertEqual(length(" 12.5px "), 12.5, accuracy: 0.001)
        XCTAssertNil(SVGDocumentLoader.parseLength("100%"))
        XCTAssertNil(SVGDocumentLoader.parseLength("auto"))
        XCTAssertNil(SVGDocumentLoader.parseLength(nil))
    }

    private func length(_ raw: String) -> Double {
        Double(SVGDocumentLoader.parseLength(raw) ?? -1)
    }

    func testViewBoxOnlySizing() throws {
        let url = try makeTempFile(
            name: "viewbox.svg",
            contents: Data(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 150"><rect width="300" height="150"/></svg>"#.utf8)
        )
        let document = try SVGDocumentLoader.load(url: url)
        XCTAssertEqual(document.intrinsicSize.width, 300, accuracy: 0.01)
        XCTAssertEqual(document.intrinsicSize.height, 150, accuracy: 0.01)
        XCTAssertEqual(document.viewBox?.width ?? 0, 300, accuracy: 0.01)
        XCTAssertEqual(document.viewBox?.height ?? 0, 150, accuracy: 0.01)
    }

    func testSingleDimensionUsesViewBoxAspectRatio() throws {
        let url = try makeTempFile(
            name: "width-only.svg",
            contents: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="600" viewBox="0 0 300 150"><rect width="300" height="150"/></svg>"#.utf8)
        )
        let document = try SVGDocumentLoader.load(url: url)
        XCTAssertEqual(document.intrinsicSize.width, 600, accuracy: 0.01)
        XCTAssertEqual(document.intrinsicSize.height, 300, accuracy: 0.01)
    }

    func testMissingDimensionsFallBackToPaperSize() throws {
        let url = try makeTempFile(
            name: "unsized.svg",
            contents: Data(#"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10"/></svg>"#.utf8)
        )
        let document = try SVGDocumentLoader.load(url: url)
        XCTAssertEqual(document.intrinsicSize.width, 612, accuracy: 0.01)
        XCTAssertEqual(document.intrinsicSize.height, 792, accuracy: 0.01)
        XCTAssertFalse(document.warnings.isEmpty)
    }

    // MARK: - Compression and validation

    func testSVGZDecompression() throws {
        let svgText = #"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="60"><text x="10" y="30">Compressed label</text></svg>"#
        let gz = try XCTUnwrap(gzipData(Data(svgText.utf8)))
        let url = try makeTempFile(name: "compressed.svgz", contents: gz)

        XCTAssertTrue(DVIDocumentLoader.isSVG(url: url))
        let document = try SVGDocumentLoader.load(url: url)
        XCTAssertEqual(document.intrinsicSize.width, 120, accuracy: 0.01)
        XCTAssertEqual(document.intrinsicSize.height, 60, accuracy: 0.01)
        XCTAssertTrue(document.extractedText.contains("Compressed label"))
    }

    func testMalformedXMLThrows() throws {
        let url = try makeTempFile(name: "broken.svg", contents: Data("<svg><text>Unclosed".utf8))
        XCTAssertThrowsError(try SVGDocumentLoader.load(url: url))
    }

    func testNonSVGRootThrows() throws {
        let url = try makeTempFile(
            name: "not-svg.svg",
            contents: Data(#"<html><body>nope</body></html>"#.utf8)
        )
        XCTAssertThrowsError(try SVGDocumentLoader.load(url: url))
    }

    func testMissingFileThrows() {
        XCTAssertThrowsError(try SVGDocumentLoader.load(url: URL(fileURLWithPath: "/tmp/macDVI-does-not-exist.svg")))
    }

    // MARK: - Sanitizing

    func testSanitizerRemovesActiveContent() {
        let input = #"<svg onload="alert(1)"><script>alert(2)</script><a href="javascript:alert(3)">x</a></svg>"#
        let (sanitized, warnings) = SVGDocumentLoader.sanitize(input)

        XCTAssertFalse(sanitized.lowercased().contains("<script"))
        XCTAssertFalse(sanitized.lowercased().contains("onload"))
        XCTAssertFalse(sanitized.lowercased().contains("javascript:"))
        XCTAssertTrue(sanitized.contains("<a href=\"blocked:alert(3)\">x</a>"))
        XCTAssertEqual(warnings.count, 3)
    }

    func testSanitizerLeavesCleanSVGAlone() {
        let input = #"<svg xmlns="http://www.w3.org/2000/svg"><rect width="10" height="10" fill="red"/></svg>"#
        let (sanitized, warnings) = SVGDocumentLoader.sanitize(input)
        XCTAssertEqual(sanitized, input)
        XCTAssertTrue(warnings.isEmpty)
    }

    // MARK: - Document fixture

    func testSampleSVGLoadsWithTextAndHTML() throws {
        AppSettings.shared.svgBackgroundStyle = .white
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let document = try SVGDocumentLoader.load(url: url)

        XCTAssertEqual(document.intrinsicSize.width, 480, accuracy: 0.01)
        XCTAssertEqual(document.intrinsicSize.height, 320, accuracy: 0.01)
        XCTAssertTrue(document.extractedText.contains("macDVI SVG sample"))
        XCTAssertTrue(document.extractedText.contains("Searchable SVG text"))
        XCTAssertTrue(document.htmlPage.contains("bg-white"))
        XCTAssertTrue(document.htmlPage.contains("id=\"macdvi-sheet\""))
        XCTAssertTrue(document.htmlPage.contains("width: 480.0px; height: 320.0px;"))
        XCTAssertTrue(document.warnings.isEmpty)
    }

    func testDVIDocumentLoaderDispatchesToSVG() throws {
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let result = try DVIDocumentLoader.load(url: url)
        guard case .svg(let document) = result else {
            XCTFail("Loader should return an SVG document")
            return
        }
        XCTAssertEqual(document.intrinsicSize.width, 480, accuracy: 0.01)
    }

    // MARK: - Scheme handling

    func testSchemeHandlerServesIndexAndBoundsAssets() throws {
        let directory = try makeTempDirectory()
        try Data("hello".utf8).write(to: directory.appendingPathComponent("asset.txt"))

        let handler = LocalDocumentSchemeHandler()
        let token = handler.register(html: "<html><body>ok</body></html>", baseDirectory: directory)
        defer { handler.unregister(token: token) }

        XCTAssertEqual(
            LocalDocumentSchemeHandler.documentURL(token: token).absoluteString,
            "macdvi-doc://doc/\(token)/__index__.html"
        )
        XCTAssertNotNil(LocalDocumentSchemeHandler.resolveAsset(relativePath: "asset.txt", baseDirectory: directory))
        XCTAssertNil(LocalDocumentSchemeHandler.resolveAsset(relativePath: "../escape.txt", baseDirectory: directory))
        XCTAssertNil(LocalDocumentSchemeHandler.resolveAsset(relativePath: "/etc/passwd", baseDirectory: directory))
        XCTAssertNil(LocalDocumentSchemeHandler.resolveAsset(relativePath: "missing.txt", baseDirectory: directory))
    }

    func testSchemeHandlerRejectsSymlinkEscapes() throws {
        let directory = try makeTempDirectory()
        let outside = try makeTempFile(name: "outside.txt", contents: Data("secret".utf8))
        let link = directory.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertNil(LocalDocumentSchemeHandler.resolveAsset(relativePath: "link.txt", baseDirectory: directory))
    }

    func testKaTeXAssetsAreBundled() throws {
        let root = try XCTUnwrap(KaTeXAssets.rootURL, "KaTeX assets should resolve from the repository")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("katex.min.js").path))
        XCTAssertNotNil(KaTeXAssets.fileURL(forRelativePath: "katex.min.css"))
        XCTAssertNotNil(KaTeXAssets.fileURL(forRelativePath: "fonts/KaTeX_Main-Regular.woff2"))
        XCTAssertNil(KaTeXAssets.fileURL(forRelativePath: "../Package.swift"))
    }

    // MARK: - Pane and web view

    func testDocumentPaneLoadsAndScalesSVG() throws {
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let (window, pane) = makePane(size: NSSize(width: 900, height: 700))
        defer { window.orderOut(nil) }

        let loaded = expectation(description: "svg loaded")
        pane.load(url: url) { result in
            if case .failure(let error) = result {
                XCTFail("SVG load failed: \(error)")
            }
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 25)

        XCTAssertTrue(pane.isSVGDocument)
        XCTAssertFalse(pane.isMarkdownDocument)
        XCTAssertEqual(pane.totalPages, 1)
        XCTAssertEqual(pane.currentPageNumber, 1)
        XCTAssertEqual(pane.statusDescriptor, "480 × 320")
        XCTAssertEqual(pane.webView?.svgIntrinsicSize?.width ?? 0, 480, accuracy: 0.01)

        pane.actualSize()
        XCTAssertEqual(pane.zoomFactor, 1.0, accuracy: 0.001)

        pane.fitWidth()
        XCTAssertGreaterThan(pane.zoomFactor, 1.0)
        let fittedWidth = pane.zoomFactor
        pane.fitWidth()
        XCTAssertEqual(pane.zoomFactor, fittedWidth, accuracy: 0.001, "Fit width must be idempotent")

        pane.fitHeight()
        XCTAssertGreaterThan(pane.zoomFactor, 0.1)
        let fittedHeight = pane.zoomFactor
        pane.fitHeight()
        XCTAssertEqual(pane.zoomFactor, fittedHeight, accuracy: 0.001, "Fit height must be idempotent")

        pane.zoomIn()
        XCTAssertGreaterThan(pane.zoomFactor, fittedHeight)
        pane.zoomOut()
        XCTAssertEqual(pane.zoomFactor, fittedHeight, accuracy: 0.01)

        // Single page: page navigation clamps instead of moving.
        pane.pageDown(nil)
        XCTAssertEqual(pane.currentPageNumber, 1)
        pane.pageUp(nil)
        XCTAssertEqual(pane.currentPageNumber, 1)
    }

    func testSVGBackgroundToggleReachesThePage() throws {
        AppSettings.shared.svgBackgroundStyle = .white
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let document = try SVGDocumentLoader.load(url: url)
        let (window, view) = makeWebView(content: .svg(document))
        defer { window.orderOut(nil) }
        XCTAssertTrue(waitUntilReady(view))

        XCTAssertEqual(jsString(view, "document.body.className"), "bg-white")

        AppSettings.shared.svgBackgroundStyle = .checkerboard
        XCTAssertTrue(waitUntil {
            jsString(view, "document.body.className") == "bg-checkerboard"
        })

        AppSettings.shared.svgBackgroundStyle = .dark
        XCTAssertTrue(waitUntil {
            jsString(view, "document.body.className") == "bg-dark"
        })

        AppSettings.shared.svgBackgroundStyle = .white
        XCTAssertTrue(waitUntil {
            jsString(view, "document.body.className") == "bg-white"
        })
    }

    func testSVGFindInPageUsesDOMText() throws {
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let document = try SVGDocumentLoader.load(url: url)
        let (window, view) = makeWebView(content: .svg(document))
        defer { window.orderOut(nil) }
        XCTAssertTrue(waitUntilReady(view))

        var total = -1
        var index = -1
        view.find(query: "Searchable", caseSensitive: false, mode: .set) { matchIndex, count in
            index = matchIndex
            total = count
        }
        XCTAssertTrue(waitUntil { total >= 0 })
        XCTAssertEqual(total, 1)
        XCTAssertEqual(index, 0)

        var caseSensitiveTotal = -1
        view.find(query: "searchable", caseSensitive: true, mode: .set) { _, count in
            caseSensitiveTotal = count
        }
        XCTAssertTrue(waitUntil { caseSensitiveTotal >= 0 })
        XCTAssertEqual(caseSensitiveTotal, 0, "Case-sensitive search must not match differently-cased SVG text")

        // Wrap-around with a single match stays on that match.
        var wrappedIndex = -1
        view.find(query: "Searchable", caseSensitive: false, mode: .next) { matchIndex, _ in
            wrappedIndex = matchIndex
        }
        XCTAssertTrue(waitUntil { wrappedIndex >= 0 })
        XCTAssertEqual(wrappedIndex, 0)

        view.clearFind()
        XCTAssertTrue(waitUntil {
            (jsNumber(view, "document.querySelectorAll('#macdvi-find-layer').length") ?? 1) == 0
        })
    }

    func testSVGSnapshotRendersVectorContent() throws {
        let url = URL(fileURLWithPath: "Examples/sample.svg")
        let document = try SVGDocumentLoader.load(url: url)

        var snapshot: NSImage?
        guard let renderer = OffscreenWebRenderer(
            content: .svg(document),
            viewport: CGSize(width: 800, height: 600),
            completion: { snapshot = $0 }
        ) else {
            XCTFail("Renderer could not be created")
            return
        }
        renderer.failAfter(20)
        XCTAssertTrue(waitUntil(timeout: 25) { snapshot != nil })
        let image = try XCTUnwrap(snapshot)
        XCTAssertGreaterThan(image.size.width, 100)
        XCTAssertGreaterThan(image.size.height, 100)
    }

    // MARK: - Helpers

    private func makeTempDirectory() throws -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macDVI-SVGTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func makeTempFile(name: String, contents: Data) throws -> URL {
        let directory = try makeTempDirectory()
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    private func gzipData(_ data: Data) -> Data? {
        guard let deflated = deflateRaw(data) else { return nil }
        var output = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
        output.append(deflated)
        output.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0])
        return output
    }

    private func deflateRaw(_ data: Data) -> Data? {
        var capacity = max(data.count * 4, 4096)
        for _ in 0..<8 {
            var output = Data(count: capacity)
            let written: Int = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source -> Int in
                    guard let destinationBase = destination.bindMemory(to: UInt8.self).baseAddress,
                          let sourceBase = source.bindMemory(to: UInt8.self).baseAddress else {
                        return 0
                    }
                    return compression_encode_buffer(
                        destinationBase,
                        capacity,
                        sourceBase,
                        data.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if written > 0 && written < capacity {
                output.removeSubrange(written..<capacity)
                return output
            }
            capacity *= 2
        }
        return nil
    }
}
