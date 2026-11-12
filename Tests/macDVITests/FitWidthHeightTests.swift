import XCTest
import AppKit
import PDFKit
@testable import macDVI

final class FitWidthHeightTests: XCTestCase {
    func testDVIDocumentViewFitWidthAndHeight() throws {
        let sampleURL = URL(fileURLWithPath: "Examples/sample.dvi")
        let doc = try DVIParser(url: sampleURL).parse()

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let dviView = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        dviView.document = doc
        scrollView.documentView = dviView

        dviView.autoScaleMode = .width
        let zoom1 = dviView.zoom
        XCTAssertGreaterThan(zoom1, 1.0)

        // Multiple calls should not zoom out; scale must remain stable
        dviView.applyZoomToFitWidth()
        XCTAssertEqual(dviView.zoom, zoom1, accuracy: 0.001)

        dviView.autoScaleMode = .height
        let zoomHeight = dviView.zoom
        XCTAssertGreaterThan(zoomHeight, 0.1)
        XCTAssertNotEqual(zoom1, zoomHeight, accuracy: 0.001)

        dviView.applyZoomToFitHeight()
        XCTAssertEqual(dviView.zoom, zoomHeight, accuracy: 0.001)
    }

    func testDocumentPaneFitWidthAndHeight() {
        let sampleURL = URL(fileURLWithPath: "Examples/sample.pdf")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = DocumentPane()
        window.contentView = pane.containerView
        window.layoutIfNeeded()

        let exp = expectation(description: "load document")
        pane.load(url: sampleURL) { _ in
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        pane.fitWidth()
        let widthScale1 = pane.zoomFactor
        XCTAssertGreaterThan(widthScale1, 1.1)

        // Fit width should NOT work like zoom out on repeated invocations
        pane.fitWidth()
        let widthScale2 = pane.zoomFactor
        XCTAssertEqual(widthScale1, widthScale2, accuracy: 0.001)

        pane.fitHeight()
        let heightScale1 = pane.zoomFactor
        XCTAssertGreaterThan(heightScale1, 0.5)
        XCTAssertLessThan(heightScale1, widthScale1)

        // Fit height should also remain stable on repeated invocations
        pane.fitHeight()
        let heightScale2 = pane.zoomFactor
        XCTAssertEqual(heightScale1, heightScale2, accuracy: 0.001)

        pane.actualSize()
        XCTAssertEqual(pane.autoScaleMode, .none)
        XCTAssertFalse(pane.autoScales)
        XCTAssertEqual(pane.zoomFactor, 1.0, accuracy: 0.001)
    }

    func testDocumentPaneDVIWithWindow() {
        let sampleURL = URL(fileURLWithPath: "Examples/sample.dvi")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = DocumentPane()
        window.contentView = pane.containerView
        window.layoutIfNeeded()

        let exp = expectation(description: "load DVI document")
        pane.load(url: sampleURL) { _ in
            exp.fulfill()
        }
        wait(for: [exp], timeout: 5.0)

        pane.fitWidth()
        let dviWidth1 = pane.zoomFactor
        XCTAssertGreaterThan(dviWidth1, 1.0)

        pane.fitWidth()
        XCTAssertEqual(pane.zoomFactor, dviWidth1, accuracy: 0.001)

        pane.fitHeight()
        let dviHeight1 = pane.zoomFactor
        XCTAssertGreaterThan(dviHeight1, 0.5)
        XCTAssertNotEqual(dviWidth1, dviHeight1, accuracy: 0.001)

        pane.fitHeight()
        XCTAssertEqual(pane.zoomFactor, dviHeight1, accuracy: 0.001)

        pane.actualSize()
        XCTAssertEqual(pane.autoScaleMode, .none)
        XCTAssertFalse(pane.autoScales)
        XCTAssertEqual(pane.zoomFactor, 1.0, accuracy: 0.001)
    }

    func testToolbarFitWidthAndHeight() {
        let controller = DocumentWindowController()
        guard let toolbar = controller.window?.toolbar else {
            XCTFail("Window should have a toolbar")
            return
        }

        let defaultIDs = controller.toolbarDefaultItemIdentifiers(toolbar)
        XCTAssertTrue(defaultIDs.contains(.fitWidth))
        XCTAssertTrue(defaultIDs.contains(.fitHeight))
        XCTAssertFalse(defaultIDs.contains(.zoomToFit))

        let widthItem = controller.toolbar(toolbar, itemForItemIdentifier: .fitWidth, willBeInsertedIntoToolbar: true)
        XCTAssertNotNil(widthItem)
        XCTAssertEqual(widthItem?.label, "Fit Width")
        XCTAssertEqual(widthItem?.action, #selector(DocumentWindowController.fitWidth(_:)))

        let heightItem = controller.toolbar(toolbar, itemForItemIdentifier: .fitHeight, willBeInsertedIntoToolbar: true)
        XCTAssertNotNil(heightItem)
        XCTAssertEqual(heightItem?.label, "Fit Height")
        XCTAssertEqual(heightItem?.action, #selector(DocumentWindowController.fitHeight(_:)))
    }

    func testViewMenuFitWidthAndHeight() {
        let appDelegate = AppDelegate(initialFileURLs: [])
        appDelegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        guard let mainMenu = NSApp.mainMenu else {
            XCTFail("Main menu should exist")
            return
        }

        guard let viewItem = mainMenu.items.first(where: { $0.title == "View" || $0.submenu?.title == "View" }),
              let viewMenu = viewItem.submenu else {
            XCTFail("View menu should exist")
            return
        }

        // "Zoom to Fit" should no longer be in the menu
        XCTAssertNil(viewMenu.item(withTitle: "Zoom to Fit"))

        // "Fit Width" should be present with ⌘9
        guard let fitWidthItem = viewMenu.item(withTitle: "Fit Width") else {
            XCTFail("Fit Width item should exist in View menu")
            return
        }
        XCTAssertEqual(fitWidthItem.keyEquivalent, "9")
        XCTAssertEqual(fitWidthItem.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(fitWidthItem.action, #selector(AppDelegate.fitWidth(_:)))

        // "Fit Height" should be present with ⌥⌘9
        guard let fitHeightItem = viewMenu.item(withTitle: "Fit Height") else {
            XCTFail("Fit Height item should exist in View menu")
            return
        }
        XCTAssertEqual(fitHeightItem.keyEquivalent, "9")
        XCTAssertEqual(fitHeightItem.keyEquivalentModifierMask, [.command, .option])
        XCTAssertEqual(fitHeightItem.action, #selector(AppDelegate.fitHeight(_:)))
    }

    func testLockedSyncFitHeightFitsBothPanes() throws {
        let app = NSApplication.shared
        let delegate = AppDelegate(initialFileURLs: [])
        app.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        let pdfURL = URL(fileURLWithPath: "Examples/multipage.pdf")
        let dviURL = URL(fileURLWithPath: "Examples/multipage.dvi")

        delegate.openDocument(at: pdfURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let controller = delegate.controller(for: pdfURL) else {
            XCTFail("Should find a controller for multipage.pdf")
            return
        }
        controller.openSideBySide(url: dviURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))

        controller.lockSync()
        controller.fitHeight(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))

        guard let dviPane = controller.secondaryPane else {
            XCTFail("Side-by-side pane should exist")
            return
        }
        let pdfPane = controller.focusedPane
        XCTAssertEqual(pdfPane.currentURL, pdfURL)

        let pdfDocument = try XCTUnwrap(PDFDocument(url: pdfURL))
        let pdfIndex = min(pdfPane.currentPageIndex, pdfDocument.pageCount - 1)
        let pdfPage = try XCTUnwrap(pdfDocument.page(at: pdfIndex))
        let pdfPageHeight = pdfPage.bounds(for: .cropBox).height

        let dviDocument = try DVIParser(url: dviURL).parse()
        let dviIndex = min(dviPane.currentPageIndex, dviDocument.pages.count - 1)
        let dviPageHeight = CGFloat(dviDocument.pages[dviIndex].mediaBox.height)

        let pdfFittedHeight = pdfPageHeight * pdfPane.zoomFactor
        let dviFittedHeight = dviPageHeight * dviPane.zoomFactor
        XCTAssertEqual(pdfPane.autoScaleMode, .height)
        XCTAssertEqual(dviPane.autoScaleMode, .height)
        XCTAssertEqual(pdfFittedHeight, dviFittedHeight, accuracy: 1.5,
                       "In locked sync both panes should fit their page to the same viewport height, not just one (pdf=\(pdfFittedHeight), dvi=\(dviFittedHeight))")

        for window in app.windows { window.close() }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func testLockedSyncFitHeightAlignsBothPanesToPageTops() throws {
        let app = NSApplication.shared
        let delegate = AppDelegate(initialFileURLs: [])
        app.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        let pdfURL = URL(fileURLWithPath: "Examples/multipage.pdf")
        let dviURL = URL(fileURLWithPath: "Examples/multipage.dvi")

        delegate.openDocument(at: pdfURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let controller = delegate.controller(for: pdfURL) else {
            XCTFail("Should find a controller for multipage.pdf")
            return
        }
        controller.openSideBySide(url: dviURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let dviPane = controller.secondaryPane else {
            XCTFail("Side-by-side pane should exist")
            return
        }
        let pdfPane = controller.focusedPane

        // Park both panes mid-page, on a page other than the first, so a
        // fractional position would survive a fit and page 0 masks nothing.
        pdfPane.scrollToContinuousPosition(2.45)
        dviPane.scrollToContinuousPosition(2.45)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        let pdfBefore = try XCTUnwrap(pdfPane.continuousPosition)
        let dviBefore = try XCTUnwrap(dviPane.continuousPosition)
        XCTAssertGreaterThan(pdfBefore - pdfBefore.rounded(.down), 0.03,
                             "Precondition: the PDF pane must start at a fractional offset, got \(pdfBefore)")
        XCTAssertGreaterThan(dviBefore - dviBefore.rounded(.down), 0.03,
                             "Precondition: the DVI pane must start at a fractional offset, got \(dviBefore)")
        controller.lockSync()

        controller.fitHeight(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))

        let pdfPosition = try XCTUnwrap(pdfPane.continuousPosition)
        let dviPosition = try XCTUnwrap(dviPane.continuousPosition)
        XCTAssertEqual(pdfPosition, pdfPosition.rounded(), accuracy: 0.02,
                       "The PDF pane should sit on a page top after fit height, got \(pdfPosition)")
        XCTAssertEqual(dviPosition, dviPosition.rounded(), accuracy: 0.02,
                       "The DVI pane should sit on a page top after fit height, got \(dviPosition)")

        for window in app.windows { window.close() }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func testLockedSyncFitWidthAlignsBothPanesToPageTops() throws {
        let app = NSApplication.shared
        let delegate = AppDelegate(initialFileURLs: [])
        app.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        let pdfURL = URL(fileURLWithPath: "Examples/multipage.pdf")
        let dviURL = URL(fileURLWithPath: "Examples/multipage.dvi")

        delegate.openDocument(at: pdfURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let controller = delegate.controller(for: pdfURL) else {
            XCTFail("Should find a controller for multipage.pdf")
            return
        }
        controller.openSideBySide(url: dviURL)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let dviPane = controller.secondaryPane else {
            XCTFail("Side-by-side pane should exist")
            return
        }
        let pdfPane = controller.focusedPane

        // Park both panes mid-page so a sliced page would survive the fit
        pdfPane.scrollToContinuousPosition(1.45)
        dviPane.scrollToContinuousPosition(1.45)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        let pdfBefore = try XCTUnwrap(pdfPane.continuousPosition)
        let dviBefore = try XCTUnwrap(dviPane.continuousPosition)
        XCTAssertGreaterThan(pdfBefore - pdfBefore.rounded(.down), 0.03,
                             "Precondition: the PDF pane must start at a fractional offset, got \(pdfBefore)")
        XCTAssertGreaterThan(dviBefore - dviBefore.rounded(.down), 0.03,
                             "Precondition: the DVI pane must start at a fractional offset, got \(dviBefore)")
        controller.lockSync()

        controller.fitWidth(nil)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.35))

        let pdfPosition = try XCTUnwrap(pdfPane.continuousPosition)
        let dviPosition = try XCTUnwrap(dviPane.continuousPosition)
        XCTAssertEqual(pdfPosition, pdfPosition.rounded(), accuracy: 0.02,
                       "The PDF pane should sit on a page top after fit width, got \(pdfPosition)")
        XCTAssertEqual(dviPosition, dviPosition.rounded(), accuracy: 0.02,
                       "The DVI pane should sit on a page top after fit width, got \(dviPosition)")
        XCTAssertEqual(dviPosition - pdfPosition, controller.alignmentOffset.rounded(), accuracy: 0.02,
                       "Fit width must not break the locked-sync alignment (pdf=\(pdfPosition), dvi=\(dviPosition), offset=\(controller.alignmentOffset))")

        for window in app.windows { window.close() }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }

    func testDVIZoomAllowsFitWidthBelowQuarterScale() throws {
        let sampleURL = URL(fileURLWithPath: "Examples/sample.dvi")
        let doc = try DVIParser(url: sampleURL).parse()

        // A narrow scroll view asks fit-width for a scale well below 0.25.
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 100, height: 600))
        let dviView = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 100, height: 600))
        dviView.document = doc
        scrollView.documentView = dviView

        dviView.autoScaleMode = .width
        XCTAssertLessThan(dviView.zoom, 0.25, "Fit width must be able to go below 0.25 so wide pages actually fit")
        let fitted = dviView.zoom

        dviView.applyZoomToFitWidth()
        XCTAssertEqual(dviView.zoom, fitted, accuracy: 0.001, "Repeated fit width must stay stable")
    }

    func testFitHeightShowsOnlyOnePageInDVI() throws {
        let sampleURL = URL(fileURLWithPath: "Examples/multipage.dvi")
        let doc = try DVIParser(url: sampleURL).parse()

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let dviView = DVIDocumentView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        dviView.document = doc
        scrollView.documentView = dviView

        dviView.autoScaleMode = .height
        dviView.applyZoomToFitHeight()
        dviView.scrollToPage(index: 0)

        // Fit Height must put the page top at the clip top, not half a page gap above it
        let firstPageRect = dviView.rectForPage(at: 0, page: doc.pages[0])
        let clipTop = dviView.enclosingScrollView?.contentView.bounds.origin.y ?? -1
        XCTAssertEqual(clipTop, firstPageRect.minY, accuracy: 0.5,
                       "Fit Height should align the page top with the clip top (clip top \(clipTop), page top \(firstPageRect.minY))")

        XCTAssertGreaterThanOrEqual(doc.pages.count, 2,
                                    "Examples/multipage.dvi should have more than one page")

        // Page 1 is the 2nd page in the document
        let page2Rect = dviView.rectForPage(at: 1, page: doc.pages[1])
        XCTAssertFalse(dviView.visibleRect.intersects(page2Rect), "In Fit Height, only the first page should be visible; next page rect \(page2Rect) must not intersect visible rect \(dviView.visibleRect)")
    }
}
