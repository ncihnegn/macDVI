import XCTest
import AppKit
@testable import macDVI

final class WindowResizeTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macDVI-WindowResizeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeLongNamedPDF(repeatCount: Int = 8) throws -> URL {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Examples/sample.pdf")
        let longName = String(repeating: "very_long_document_title_", count: repeatCount) + ".pdf"
        let dest = tempDir.appendingPathComponent(longName)
        try FileManager.default.copyItem(at: source, to: dest)
        return dest
    }

    func testWindowWidthCanBeResizedWithLongDocumentTitle() throws {
        let longURL = try makeLongNamedPDF()
        let controller = DocumentWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }

        controller.openDocument(url: longURL)
        let deadline = Date().addingTimeInterval(3.0)
        while controller.currentURL == nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()

        // Resizing all the way down to window.minSize.width (560pt) should succeed
        // even though the document filename is ~200 characters long.
        let targetWidth = window.minSize.width
        window.setFrame(NSRect(x: 100, y: 100, width: targetWidth, height: 600), display: true)
        window.layoutIfNeeded()

        XCTAssertEqual(
            window.frame.width,
            targetWidth,
            accuracy: 1.0,
            "Window width should be adjustable to \(targetWidth)pt even with a long document title (actual: \(window.frame.width)pt)"
        )
    }

    func testWindowWidthCanBeResizedInSideBySideWithLongDocumentTitles() throws {
        let longURL1 = try makeLongNamedPDF(repeatCount: 6)
        let longURL2 = tempDir.appendingPathComponent(
            String(repeating: "second_very_long_document_title_", count: 6) + ".pdf"
        )
        try FileManager.default.copyItem(at: longURL1, to: longURL2)

        let controller = DocumentWindowController()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }

        controller.openDocument(url: longURL1)
        let deadline1 = Date().addingTimeInterval(3.0)
        while controller.currentURL == nil && Date() < deadline1 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        controller.openSideBySide(url: longURL2)
        let deadline2 = Date().addingTimeInterval(3.0)
        while controller.secondaryPane?.currentURL == nil && Date() < deadline2 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()

        // Side-by-side has two panes (each with a FindBarView), so verify that
        // long titles do not inflate the minimum width beyond a reasonable 850pt
        // (previously inflated to >2500pt).
        let targetWidth: CGFloat = 850
        window.setFrame(NSRect(x: 100, y: 100, width: targetWidth, height: 600), display: true)
        window.layoutIfNeeded()

        XCTAssertEqual(
            window.frame.width,
            targetWidth,
            accuracy: 1.0,
            "Side-by-side window width should be adjustable to \(targetWidth)pt even with long document titles (actual: \(window.frame.width)pt)"
        )
    }
}
