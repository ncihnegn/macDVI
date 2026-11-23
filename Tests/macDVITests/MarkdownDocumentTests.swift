import AppKit
import XCTest
@testable import macDVI

final class MarkdownDocumentTests: XCTestCase {
    // MARK: - Parsing

    func testSampleDocumentMetadataAndFrontmatter() throws {
        let url = URL(fileURLWithPath: "Examples/sample.md")
        let document = try MarkdownDocumentLoader.load(url: url)

        XCTAssertEqual(document.title, "macDVI Markdown sample")
        XCTAssertTrue(document.frontmatter.contains(MarkdownFrontmatterEntry(key: "author", value: "macDVI")))
        XCTAssertEqual(document.headings.first?.text, "Markdown Sample")
        XCTAssertEqual(document.headings.first?.slug, "markdown-sample")
        XCTAssertTrue(document.headings.contains { $0.text == "Tables" && $0.level == 2 })
        XCTAssertGreaterThan(document.wordCount, 40)
        XCTAssertTrue(document.html.contains("table class=\"frontmatter\""))
        XCTAssertTrue(document.html.contains("<table class=\"frontmatter\">"))
    }

    func testGFMHeadingsTablesTasksAndCode() throws {
        let document = try loadMarkdown("""
        # Title

        ## Setup

        ## Setup

        | Left | Center | Right |
        | :--- | :----: | ----: |
        | a | b | c |

        - [x] done
        - [ ] todo

        ```swift
        let x = 1
        ```
        """)

        XCTAssertTrue(document.html.contains("<h1 id=\"title\">Title</h1>"))
        XCTAssertTrue(document.html.contains("id=\"setup\""))
        XCTAssertTrue(document.html.contains("id=\"setup-1\""), "Duplicate headings need unique slugs")
        XCTAssertTrue(document.html.contains("text-align: left"))
        XCTAssertTrue(document.html.contains("text-align: center"))
        XCTAssertTrue(document.html.contains("text-align: right"))
        XCTAssertTrue(document.html.contains("<thead>"))
        XCTAssertTrue(document.html.contains("class=\"language-swift\""))
        XCTAssertTrue(document.html.contains("<input type=\"checkbox\" disabled checked>"))
        XCTAssertTrue(document.html.contains("<input type=\"checkbox\" disabled>"))
        XCTAssertTrue(document.html.contains("let x = 1"))
    }

    func testInlineFormattingListsAndQuotes() throws {
        let document = try loadMarkdown("""
        Some **bold**, *italic*, ~~struck~~, and `code` text.

        > quoted

        1. first
        2. second
           - nested
        """)

        XCTAssertTrue(document.html.contains("<strong>bold</strong>"))
        XCTAssertTrue(document.html.contains("<em>italic</em>"))
        XCTAssertTrue(document.html.contains("<del>struck</del>"))
        XCTAssertTrue(document.html.contains("<code>code</code>"))
        XCTAssertTrue(document.html.contains("<blockquote>"))
        XCTAssertTrue(document.html.contains("<ol>"))
        XCTAssertTrue(document.html.contains("<ul>"))
        XCTAssertTrue(document.plainText.contains("quoted"))
    }

    func testRawHTMLIsSanitized() throws {
        let document = try loadMarkdown("""
        Text with <script>alert(1)</script> inline HTML.

        <div onclick="alert(2)">block</div>
        """)

        XCTAssertFalse(document.html.lowercased().contains("<script"))
        XCTAssertFalse(document.html.lowercased().contains("onclick"))
        XCTAssertFalse(document.warnings.isEmpty)
        XCTAssertTrue(document.html.contains("inline HTML"))
    }

    func testMissingRelativeImageProducesWarningAndRelativePathIsKept() throws {
        let url = try writeTempMarkdown(
            name: "images.md",
            contents: "![missing](images/nope.png)\n\n![present](sample.svg)\n"
        )
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>".utf8)
            .write(to: url.deletingLastPathComponent().appendingPathComponent("sample.svg"))
        let document = try MarkdownDocumentLoader.load(url: url)

        XCTAssertTrue(document.html.contains("src=\"images/nope.png\""), "Relative paths resolve through macdvi-doc://")
        XCTAssertTrue(document.html.contains("src=\"sample.svg\""))
        XCTAssertTrue(document.warnings.contains { $0.contains("images/nope.png") })
        XCTAssertFalse(document.warnings.contains { $0.contains("sample.svg") })
    }

    func testUntitledDocumentFallsBackToFileName() throws {
        let url = try writeTempMarkdown(name: "notes.md", contents: "# Only a heading\n\nbody\n")
        let document = try MarkdownDocumentLoader.load(url: url)
        XCTAssertEqual(document.title, "Only a heading")
    }

    func testDVIDocumentLoaderDispatchesToMarkdown() throws {
        let result = try DVIDocumentLoader.load(url: URL(fileURLWithPath: "Examples/sample.md"))
        guard case .markdown(let document) = result else {
            XCTFail("Loader should return a Markdown document")
            return
        }
        XCTAssertEqual(document.title, "macDVI Markdown sample")
    }

    // MARK: - Math preprocessing

    func testInlineAndDisplayMathAreExtracted() throws {
        let document = try loadMarkdown("""
        Inline $E = mc^2$ and paren \\(a^2 + b^2\\) math.

        $$
        \\int_0^1 x^2 \\, dx = \\frac{1}{3}
        $$

        \\[ \\sum_{i=1}^n i \\]

        ```math
        \\pi \\approx 3.14159
        ```
        """)

        XCTAssertEqual(document.inlineMathCount, 2)
        XCTAssertEqual(document.displayMathCount, 3)
        XCTAssertTrue(document.hasMath)
        XCTAssertTrue(document.html.contains("<span class=\"math-inline\" data-math=\"E = mc^2\">"))
        XCTAssertTrue(document.html.contains("data-math=\"a^2 + b^2\""))
        XCTAssertTrue(document.html.contains("<div class=\"math-display\" data-math=\"\\int_0^1 x^2 \\, dx = \\frac{1}{3}\">"))
        XCTAssertTrue(document.html.contains("data-math=\"\\sum_{i=1}^n i\""))
        XCTAssertTrue(document.html.contains("data-math=\"\\pi \\approx 3.14159\""))
        XCTAssertTrue(document.html.contains("href=\"__katex__/katex.min.css\""))
    }

    func testCurrencyIsNotTreatedAsMath() throws {
        let document = try loadMarkdown("It costs $5 and $10 in total, and $12 today.")
        XCTAssertEqual(document.mathCount, 0)
        XCTAssertTrue(document.html.contains("$5 and $10"))
        XCTAssertTrue(document.html.contains("$12"))
    }

    func testMathInsideCodeIsUntouched() throws {
        let document = try loadMarkdown("""
        ```
        echo $HOME
        ```

        Text `inline $var$` stays code.
        """)
        XCTAssertEqual(document.mathCount, 0)
        XCTAssertTrue(document.html.contains("echo $HOME"))
        XCTAssertTrue(document.html.contains("inline $var$"))
    }

    func testBackslashesAndUnderscoresSurviveMath() throws {
        let document = try loadMarkdown("Formula $\\alpha_1 + \\beta_2 * x$ here.")
        XCTAssertEqual(document.mathCount, 1)
        XCTAssertTrue(
            document.html.contains("data-math=\"\\alpha_1 + \\beta_2 * x\""),
            "Math content must survive emphasis and escape handling: \(document.html)"
        )
    }

    func testEscapedDollarIsNotMath() throws {
        let document = try loadMarkdown("Costs \\$5 and \\$6.")
        XCTAssertEqual(document.mathCount, 0)
    }

    // MARK: - Web rendering

    func testKaTeXRendersMathInWebView() throws {
        let url = URL(fileURLWithPath: "Examples/sample.md")
        let document = try MarkdownDocumentLoader.load(url: url)
        XCTAssertTrue(document.hasMath)

        let (window, view) = makeWebView(content: .markdown(document), size: NSSize(width: 900, height: 700))
        defer { window.orderOut(nil) }
        XCTAssertTrue(waitUntilReady(view))

        let rendered: Double? = waitForJSNumber(
            view,
            "document.querySelectorAll('.katex').length"
        )
        XCTAssertGreaterThan(rendered ?? 0, 0, "KaTeX should render math spans")

        let unrendered: Double? = waitForJSNumber(
            view,
            "Array.prototype.filter.call(document.querySelectorAll('[data-math]'), function (el) { return !el.querySelector('.katex'); }).length"
        )
        XCTAssertEqual(unrendered ?? -1, 0, "Every math span should be rendered by KaTeX")

        let display: Double? = waitForJSNumber(view, "document.querySelectorAll('.katex-display').length")
        XCTAssertGreaterThan(display ?? 0, 0, "Display math should render in display mode")
    }

    func testFindMatchesAcrossInlineTags() throws {
        let document = try loadMarkdown("This is **bold** and *italic* text.\n")
        let (window, view) = makeWebView(content: .markdown(document), size: NSSize(width: 800, height: 600))
        defer { window.orderOut(nil) }
        XCTAssertTrue(waitUntilReady(view))

        var total = -1
        view.find(query: "is bold and italic text", caseSensitive: false, mode: .set) { _, count in
            total = count
        }
        XCTAssertTrue(waitUntil { total >= 0 })
        XCTAssertEqual(total, 1, "Searching should match text split across inline elements")

        var zero = -1
        view.find(query: "boldZ", caseSensitive: false, mode: .set) { _, count in
            zero = count
        }
        XCTAssertTrue(waitUntil { zero >= 0 })
        XCTAssertEqual(zero, 0)

        view.clearFind()
    }

    // MARK: - Pane behaviour

    func testDocumentPaneMarkdownNavigationZoomAndSearch() throws {
        let url = URL(fileURLWithPath: "Examples/sample.md")
        let (window, pane) = makePane(size: NSSize(width: 900, height: 700))
        defer { window.orderOut(nil) }

        let loaded = expectation(description: "markdown loaded")
        pane.load(url: url) { result in
            if case .failure(let error) = result {
                XCTFail("Markdown load failed: \(error)")
            }
            loaded.fulfill()
        }
        wait(for: [loaded], timeout: 25)

        XCTAssertTrue(pane.isMarkdownDocument)
        XCTAssertGreaterThan(pane.totalPages, 1)
        XCTAssertNotNil(pane.statusDescriptor)

        pane.firstPage(nil)
        XCTAssertTrue(waitUntil { abs(pane.webView?.scrollFraction ?? -1) < 0.001 })

        pane.pageDown(nil)
        XCTAssertTrue(waitUntil { (pane.webView?.scrollFraction ?? 0) > 0.01 })
        let afterPageDown = pane.webView?.scrollFraction ?? 0

        pane.pageUp(nil)
        XCTAssertTrue(waitUntil { (pane.webView?.scrollFraction ?? 1) < afterPageDown - 0.001 })

        pane.lastPage(nil)
        XCTAssertTrue(waitUntil { abs((pane.webView?.scrollFraction ?? 0) - 1) < 0.001 })

        pane.firstPage(nil)
        XCTAssertTrue(waitUntil { abs(pane.webView?.scrollFraction ?? -1) < 0.001 })

        pane.fitWidth()
        XCTAssertEqual(pane.autoScaleMode, .width)
        XCTAssertEqual(pane.zoomFactor, 1.0, accuracy: 0.001)

        pane.zoomIn()
        XCTAssertGreaterThan(pane.zoomFactor, 1.0)
        pane.actualSize()
        XCTAssertEqual(pane.zoomFactor, 1.0, accuracy: 0.001)

        pane.performSearch(query: "KaTeX", caseSensitive: false)
        XCTAssertTrue(waitUntil { pane.totalMatches > 0 })
        XCTAssertEqual(pane.currentMatchIndex, 0)

        pane.findNext()
        pane.findPrevious()
        XCTAssertTrue(waitUntil { pane.currentMatchIndex == 0 })

        pane.hideFindBar()
        XCTAssertTrue(waitUntil { pane.totalMatches == 0 })
    }

    func testMarkdownAutoReloadPreservesScrollAndZoom() throws {
        let url = try writeTempMarkdown(
            name: "reload.md",
            contents: (1...14).map { "# Heading \($0)\n\nParagraph \($0) with **bold** text.\n" }.joined(separator: "\n")
        )
        let (window, pane) = makePane(size: NSSize(width: 800, height: 500))
        defer { window.orderOut(nil) }

        let loaded = expectation(description: "markdown loaded")
        pane.load(url: url) { _ in loaded.fulfill() }
        wait(for: [loaded], timeout: 25)

        pane.zoomIn()
        let zoomBefore = pane.zoomFactor
        pane.pageDown(nil)
        pane.pageDown(nil)
        XCTAssertTrue(waitUntil { (pane.webView?.scrollFraction ?? 0) > 0.05 })
        let fractionBefore = pane.webView?.scrollFraction ?? 0
        XCTAssertGreaterThan(fractionBefore, 0.05)

        let reloaded = expectation(description: "markdown reloaded")
        pane.reload(isAutomatic: false) { _ in reloaded.fulfill() }
        wait(for: [reloaded], timeout: 25)

        XCTAssertEqual(pane.zoomFactor, zoomBefore, accuracy: 0.001, "Reload must preserve zoom")
        let fractionAfter = pane.webView?.scrollFraction ?? 0
        XCTAssertEqual(fractionAfter, fractionBefore, accuracy: 0.25, "Reload must preserve the reading position")
    }

    func testMarkdownPaneInterceptsRelativeDocumentLinks() throws {
        let url = try writeTempMarkdown(name: "links.md", contents: "[svg](linked.svg)\n")
        try Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>\n".utf8)
            .write(to: url.deletingLastPathComponent().appendingPathComponent("linked.svg"))
        let document = try MarkdownDocumentLoader.load(url: url)
        let (window, view) = makeWebView(content: .markdown(document), size: NSSize(width: 700, height: 500))
        defer { window.orderOut(nil) }
        XCTAssertTrue(waitUntilReady(view))

        var openedURL: URL?
        view.onLinkActivated = { openedURL = $0 }

        let clicked = expectation(description: "link clicked")
        view.evaluateHostScript("document.querySelector('a').click()") { _ in clicked.fulfill() }
        wait(for: [clicked], timeout: 5)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))

        XCTAssertEqual(openedURL?.lastPathComponent, "linked.svg")
    }

    // MARK: - Helpers

    private func loadMarkdown(_ source: String) throws -> MarkdownDocument {
        let url = try writeTempMarkdown(name: "doc.md", contents: source)
        return try MarkdownDocumentLoader.load(url: url)
    }

    private func writeTempMarkdown(name: String, contents: String) throws -> URL {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macDVI-MarkdownTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }
}
