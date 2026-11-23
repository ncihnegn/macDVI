import AppKit
import XCTest
@testable import macDVI

/// Shared helpers for WebKit-backed tests. These live in their own file so the
/// SVG and Markdown suites can both drive a real `WKWebView` without setUp
/// boilerplate.
func makePane(size: NSSize, origin: NSPoint = NSPoint(x: 0, y: 0)) -> (window: NSWindow, pane: DocumentPane) {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(origin: origin, size: size),
        styleMask: [.titled, .resizable],
        backing: .buffered,
        defer: false
    )
    let pane = DocumentPane()
    window.contentView = pane.containerView
    pane.containerView.frame = NSRect(origin: .zero, size: size)
    window.setContentSize(size)
    window.setFrameOrigin(origin)
    window.layoutIfNeeded()
    window.orderFront(nil)
    return (window, pane)
}

func makeWebView(
    content: WebDocumentView.Content,
    size: NSSize = NSSize(width: 900, height: 700)
) -> (window: NSWindow, view: WebDocumentView) {
    _ = NSApplication.shared
    let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
    )
    let view = WebDocumentView(content: content, frame: NSRect(origin: .zero, size: size))
    window.contentView = view
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    window.orderFront(nil)
    return (window, view)
}

func waitUntil(timeout: TimeInterval = 15, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return condition()
}

func waitUntilReady(_ view: WebDocumentView, timeout: TimeInterval = 20) -> Bool {
    var ready = view.isDocumentReady
    view.onReady = { ready = true }
    return waitUntil(timeout: timeout) { ready || view.isDocumentReady }
}

func jsString(_ view: WebDocumentView, _ script: String, timeout: TimeInterval = 10) -> String? {
    waitForJSValue(view, script, timeout: timeout) as? String
}

func jsNumber(_ view: WebDocumentView, _ script: String, timeout: TimeInterval = 10) -> Double? {
    waitForJSValue(view, script, timeout: timeout) as? Double
}

func waitForJSNumber(_ view: WebDocumentView, _ script: String, timeout: TimeInterval = 10) -> Double? {
    waitForJSValue(view, script, timeout: timeout) as? Double
}

func waitForJSValue(_ view: WebDocumentView, _ script: String, timeout: TimeInterval = 10) -> Any? {
    let done = DispatchSemaphore(value: 0)
    var result: Any?
    var attempts = 0

    func attempt() {
        view.evaluateHostScript(script) { value in
            if let value {
                result = value
                done.signal()
            } else if attempts < Int(timeout * 10) {
                attempts += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { attempt() }
            } else {
                done.signal()
            }
        }
    }
    attempt()

    let deadline = Date().addingTimeInterval(timeout + 1)
    while Date() < deadline {
        if done.wait(timeout: .now()) == .success { break }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return result
}
