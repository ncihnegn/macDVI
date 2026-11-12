import XCTest
import AppKit
import PDFKit
@testable import macDVI

final class AutoReloadTests: XCTestCase {
    var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("macDVI-AutoReloadTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        AppSettings.shared.isAutoReloadEnabled = true
    }

    override func tearDown() {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
        AppSettings.shared.isAutoReloadEnabled = true
        super.tearDown()
    }

    // MARK: - DocumentFileWatcher Tests

    func testDocumentFileWatcherDetectsInPlaceModification() {
        let testFile = tempDirectory.appendingPathComponent("sample.txt")
        try! "Initial content".write(to: testFile, atomically: false, encoding: .utf8)

        let exp = expectation(description: "Watcher detects in-place modification")
        let watcher = DocumentFileWatcher(url: testFile, debounceInterval: 0.05)
        watcher.onChange = {
            exp.fulfill()
        }
        watcher.start()

        // Give the watcher a moment to initialize
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Modify in place
        try! "Modified content".write(to: testFile, atomically: false, encoding: .utf8)

        wait(for: [exp], timeout: 2.0)
        watcher.stop()
    }

    func testDocumentFileWatcherDetectsAtomicReplacement() {
        let testFile = tempDirectory.appendingPathComponent("atomic.txt")
        try! "Initial content".write(to: testFile, atomically: true, encoding: .utf8)

        let exp = expectation(description: "Watcher detects atomic replacement")
        let watcher = DocumentFileWatcher(url: testFile, debounceInterval: 0.05)
        watcher.onChange = {
            exp.fulfill()
        }
        watcher.start()

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Write atomically (write to temp file then rename over atomic.txt)
        try! "Atomically replaced content".write(to: testFile, atomically: true, encoding: .utf8)

        wait(for: [exp], timeout: 2.0)
        watcher.stop()
    }

    func testDocumentFileWatcherDebouncesRapidWrites() {
        let testFile = tempDirectory.appendingPathComponent("rapid.txt")
        try! "Initial content".write(to: testFile, atomically: true, encoding: .utf8)

        var changeCount = 0
        let exp = expectation(description: "Debounced write triggers callback")
        let watcher = DocumentFileWatcher(url: testFile, debounceInterval: 0.1)
        watcher.onChange = {
            changeCount += 1
            exp.fulfill()
        }
        watcher.start()

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // 5 rapid writes in a row
        for i in 1...5 {
            try! "Content \(i)".write(to: testFile, atomically: true, encoding: .utf8)
        }

        wait(for: [exp], timeout: 2.0)
        // Wait a little longer to ensure no second call arrives
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(changeCount, 1, "Rapid changes should be debounced into a single event")
        watcher.stop()
    }

    func testDocumentFileWatcherStopIgnoresChanges() {
        let testFile = tempDirectory.appendingPathComponent("stop.txt")
        try! "Initial".write(to: testFile, atomically: true, encoding: .utf8)

        var changeCount = 0
        let watcher = DocumentFileWatcher(url: testFile, debounceInterval: 0.05)
        watcher.onChange = {
            changeCount += 1
        }
        watcher.start()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        watcher.stop()

        try! "After stop".write(to: testFile, atomically: true, encoding: .utf8)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(changeCount, 0, "Stopped watcher should not trigger change events")
    }

    func testFileWatcherKeepsWatchingAfterImmediateReArm() {
        let testFile = tempDirectory.appendingPathComponent("rearm.txt")
        try! "Initial content".write(to: testFile, atomically: true, encoding: .utf8)

        let queue = DispatchQueue(label: "macDVI.tests.rearm.watcher")
        let exp = expectation(description: "Watcher still detects changes after being re-armed")
        let watcher = DocumentFileWatcher(url: testFile, debounceInterval: 0.05, queue: queue)
        watcher.onChange = {
            exp.fulfill()
        }
        watcher.start()

        // Cancel and re-arm on the watcher's own queue, so the cancelled source's
        // cancel handler (which runs asynchronously) can only execute after the
        // replacement descriptor is already open. That handler owns the descriptor
        // it was created with; if it closes the watcher's current descriptor
        // instead, the replacement source is left watching a closed fd and every
        // later change is missed.
        queue.sync {
            watcher.stop()
            watcher.start()
        }
        queue.sync { }

        try! "Content after re-arm".write(to: testFile, atomically: false, encoding: .utf8)

        wait(for: [exp], timeout: 2.0)
        watcher.stop()
    }

    // MARK: - DocumentPane Auto-Reload Tests

    func testDocumentPaneAutoReloadsPDFWhenFileChanges() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        // Copy sample PDF to temp folder
        let livePDF = tempDirectory.appendingPathComponent("live.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let pane = DocumentPane()
        let loadExp = expectation(description: "Initial PDF load")
        pane.load(url: livePDF) { result in
            if case .success = result {
                loadExp.fulfill()
            }
        }
        wait(for: [loadExp], timeout: 5.0)

        XCTAssertNotNil(pane.fileWatcher, "File watcher should be active after load")
        // Use a fast debounce for test
        pane.fileWatcher?.debounceInterval = 0.05

        let reloadExp = expectation(description: "Pane auto-reloads after file modification")
        pane.onDocumentReloaded = { reloadedPane in
            XCTAssertEqual(reloadedPane.currentURL, livePDF)
            reloadExp.fulfill()
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Modify file by appending PDF comment or rewriting
        let pdfData = try Data(contentsOf: livePDF)
        var modifiedData = pdfData
        modifiedData.append(Data("\n% Modified comment for test\n".utf8))
        try modifiedData.write(to: livePDF, options: [.atomic])

        wait(for: [reloadExp], timeout: 5.0)
        pane.stopFileWatcher()
    }

    func testDocumentPaneAutoReloadPreservesPositionAndZoom() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        let livePDF = tempDirectory.appendingPathComponent("preserve_test.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let pane = DocumentPane()
        let loadExp = expectation(description: "Initial PDF load")
        pane.load(url: livePDF) { _ in
            loadExp.fulfill()
        }
        wait(for: [loadExp], timeout: 5.0)

        // Set custom zoom and position
        pane.autoScaleMode = .none
        pane.zoomIn()
        let customZoom = pane.zoomFactor
        let customPos = pane.continuousPosition

        pane.fileWatcher?.debounceInterval = 0.05

        let reloadExp = expectation(description: "Reload preserves zoom and position")
        pane.onDocumentReloaded = { reloadedPane in
            XCTAssertEqual(reloadedPane.autoScaleMode, .none)
            XCTAssertEqual(reloadedPane.zoomFactor, customZoom, accuracy: 0.05)
            if let customPos, let newPos = reloadedPane.continuousPosition {
                XCTAssertEqual(newPos, customPos, accuracy: 0.1)
            }
            reloadExp.fulfill()
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Modify file
        let pdfData = try Data(contentsOf: livePDF)
        var modifiedData = pdfData
        modifiedData.append(Data("\n% Modified comment\n".utf8))
        try modifiedData.write(to: livePDF, options: [.atomic])

        wait(for: [reloadExp], timeout: 5.0)
        pane.stopFileWatcher()
    }

    func testDocumentPaneDoesNotAutoReloadWhenSettingDisabled() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        AppSettings.shared.isAutoReloadEnabled = false

        let livePDF = tempDirectory.appendingPathComponent("disabled_test.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let pane = DocumentPane()
        let loadExp = expectation(description: "Load with auto-reload disabled")
        pane.load(url: livePDF) { _ in
            loadExp.fulfill()
        }
        wait(for: [loadExp], timeout: 5.0)

        XCTAssertNil(pane.fileWatcher, "File watcher should not be created when auto-reload is disabled")

        var reloadCalled = false
        pane.onDocumentReloaded = { _ in
            reloadCalled = true
        }

        // Modify file
        let pdfData = try Data(contentsOf: livePDF)
        var modified = pdfData
        modified.append(Data("\n% Comment\n".utf8))
        try modified.write(to: livePDF, options: [.atomic])

        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertFalse(reloadCalled, "Should not reload when auto-reload is disabled")
    }

    func testManualReloadCurrentDocument() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        let livePDF = tempDirectory.appendingPathComponent("manual_reload.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let windowController = DocumentWindowController()
        windowController.openDocument(url: livePDF)

        // Wait for pane to load
        let exp = expectation(description: "Wait for initial load")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)

        XCTAssertEqual(windowController.currentURL, livePDF)

        // Trigger manual reload
        let manualExp = expectation(description: "Manual reload completes")
        windowController.focusedPane.reload(isAutomatic: false) { result in
            if case .success = result {
                manualExp.fulfill()
            }
        }
        wait(for: [manualExp], timeout: 3.0)

        windowController.close()
    }

    func testReloadDocumentMenuItemValidation() {
        let app = NSApplication.shared
        let delegate = AppDelegate(initialFileURLs: [])
        app.delegate = delegate
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        guard let fileMenuItem = app.mainMenu?.item(withTitle: "File"),
              let fileMenu = fileMenuItem.submenu else {
            XCTFail("Main menu should contain 'File' menu")
            return
        }

        guard let reloadItem = fileMenu.items.first(where: { $0.action == #selector(AppDelegate.reloadDocument(_:)) }) else {
            XCTFail("File menu should contain 'Reload Document'")
            return
        }

        XCTAssertEqual(reloadItem.keyEquivalent, "r")
        XCTAssertEqual(reloadItem.title, "Reload Document")

        for window in app.windows {
            window.close()
        }
    }

    func testDocumentPaneAutoReloadPreservesFitHeight() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        let livePDF = tempDirectory.appendingPathComponent("fit_height_reload_test.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = DocumentPane()
        window.contentView = pane.containerView
        window.layoutIfNeeded()

        let loadExp = expectation(description: "Initial PDF load")
        pane.load(url: livePDF) { _ in
            loadExp.fulfill()
        }
        wait(for: [loadExp], timeout: 5.0)

        // Set to Fit Height
        pane.fitHeight()
        XCTAssertEqual(pane.autoScaleMode, .height)
        let fitHeightZoom = pane.zoomFactor
        XCTAssertGreaterThan(fitHeightZoom, 0.2)

        pane.fileWatcher?.debounceInterval = 0.05

        let reloadExp = expectation(description: "Reload preserves fit height")
        pane.onDocumentReloaded = { reloadedPane in
            XCTAssertEqual(reloadedPane.autoScaleMode, .height)
            XCTAssertEqual(reloadedPane.zoomFactor, fitHeightZoom, accuracy: 0.05)
            reloadExp.fulfill()
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Modify file
        let pdfData = try Data(contentsOf: livePDF)
        var modifiedData = pdfData
        modifiedData.append(Data("\n% Modified comment for fit height\n".utf8))
        try modifiedData.write(to: livePDF, options: [.atomic])

        wait(for: [reloadExp], timeout: 5.0)
        pane.stopFileWatcher()
    }

    func testDocumentPaneAutoReloadPreservesFitWidth() throws {
        let samplePDF = URL(fileURLWithPath: "Examples/sample.pdf").absoluteURL
        guard FileManager.default.fileExists(atPath: samplePDF.path) else {
            throw XCTSkip("Examples/sample.pdf not found")
        }

        let livePDF = tempDirectory.appendingPathComponent("fit_width_reload_test.pdf")
        try FileManager.default.copyItem(at: samplePDF, to: livePDF)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let pane = DocumentPane()
        window.contentView = pane.containerView
        window.layoutIfNeeded()

        let loadExp = expectation(description: "Initial PDF load")
        pane.load(url: livePDF) { _ in
            loadExp.fulfill()
        }
        wait(for: [loadExp], timeout: 5.0)

        // Set to Fit Width
        pane.fitWidth()
        XCTAssertEqual(pane.autoScaleMode, .width)
        let fitWidthZoom = pane.zoomFactor
        XCTAssertGreaterThan(fitWidthZoom, 0.5)

        pane.fileWatcher?.debounceInterval = 0.05

        let reloadExp = expectation(description: "Reload preserves fit width")
        pane.onDocumentReloaded = { reloadedPane in
            XCTAssertEqual(reloadedPane.autoScaleMode, .width)
            XCTAssertEqual(reloadedPane.zoomFactor, fitWidthZoom, accuracy: 0.05)
            reloadExp.fulfill()
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Modify file
        let pdfData = try Data(contentsOf: livePDF)
        var modifiedData = pdfData
        modifiedData.append(Data("\n% Modified comment for fit width\n".utf8))
        try modifiedData.write(to: livePDF, options: [.atomic])

        wait(for: [reloadExp], timeout: 5.0)
        pane.stopFileWatcher()
    }
}
