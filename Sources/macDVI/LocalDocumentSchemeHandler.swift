import Foundation
import WebKit

/// Locates the vendored, offline KaTeX assets both from the app bundle and from
/// a development checkout (`swift run` / `swift test`).
enum KaTeXAssets {
    private static let lock = NSLock()
    private static var cachedRoot: URL?
    private static var didResolve = false

    static var rootURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        if didResolve { return cachedRoot }
        didResolve = true
        cachedRoot = resolveRoot()
        return cachedRoot
    }

    private static func resolveRoot() -> URL? {
        let candidates: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("KaTeX"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/KaTeX"),
            repositoryRoot()?.appendingPathComponent("Resources/KaTeX"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/KaTeX")
        ].compactMap { $0 }

        for candidate in candidates {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }

    private static func repositoryRoot() -> URL? {
        // Sources/macDVI/<this file> -> repository root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func fileURL(forRelativePath path: String) -> URL? {
        guard let root = rootURL else { return nil }
        let decoded = path.removingPercentEncoding ?? path
        let candidate = root.appendingPathComponent(decoded).standardizedFileURL
        guard candidate.path.hasPrefix(root.path + "/") else { return nil }
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }
}

/// Serves generated HTML plus the document's local assets over the private
/// `macdvi-doc://` scheme. WebKit refuses sibling `file://` reads for
/// `loadHTMLString(_:baseURL:)` in sandboxed apps, so documents are served
/// through this handler instead.
final class LocalDocumentSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "macdvi-doc"
    static let host = "doc"
    static let indexFileName = "__index__.html"
    static let katexDirectoryName = "__katex__"

    static let contentSecurityPolicy = [
        "default-src 'none'",
        "img-src data: macdvi-doc:",
        "style-src 'unsafe-inline' macdvi-doc:",
        "font-src data: macdvi-doc:"
    ].joined(separator: "; ")

    private struct Payload {
        let html: String
        let baseDirectory: URL?
    }

    private let lock = NSLock()
    private var payloads: [String: Payload] = [:]
    /// WebKit requires scheme responses to be delivered asynchronously, and
    /// responding after WebKit has stopped a task crashes inside WebKit, so live
    /// tasks are tracked and removed on completion or cancellation.
    private var activeTasks: [ObjectIdentifier: WKURLSchemeTask] = [:]

    @discardableResult
    func register(html: String, baseDirectory: URL?) -> String {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock()
        payloads[token] = Payload(html: html, baseDirectory: baseDirectory)
        lock.unlock()
        return token
    }

    func unregister(token: String) {
        lock.lock()
        payloads.removeValue(forKey: token)
        lock.unlock()
    }

    static func documentURL(token: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/\(token)/\(indexFileName)"
        return components.url ?? URL(string: "\(scheme)://\(host)/\(token)/\(indexFileName)")!
    }

    static func resourceURL(token: String, relativePath: String) -> URL? {
        let encoded = relativePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/\(token)/\(encoded)"
        return components.url
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let response = makeResponse(for: urlSchemeTask) else {
            let task = urlSchemeTask
            DispatchQueue.main.async {
                task.didFailWithError(URLError(.fileDoesNotExist))
            }
            return
        }

        let key = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        activeTasks[key] = urlSchemeTask
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let isStillActive = self.activeTasks.removeValue(forKey: key) != nil
            self.lock.unlock()
            guard isStillActive else { return }
            self.respond(urlSchemeTask, data: response.data, mimeType: response.mimeType)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        lock.lock()
        activeTasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask))
        lock.unlock()
    }

    private func makeResponse(for task: WKURLSchemeTask) -> (data: Data, mimeType: String)? {
        guard let url = task.request.url else { return nil }
        let components = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count >= 2 else { return nil }

        let token = components[0]
        let relativePath = components.dropFirst().joined(separator: "/")

        if relativePath == Self.indexFileName {
            lock.lock()
            let payload = payloads[token]
            lock.unlock()
            guard let payload else { return nil }
            return (Data(payload.html.utf8), "text/html")
        }

        if relativePath.hasPrefix(Self.katexDirectoryName + "/") {
            let assetPath = String(relativePath.dropFirst(Self.katexDirectoryName.count + 1))
            guard let fileURL = KaTeXAssets.fileURL(forRelativePath: assetPath),
                  let data = try? Data(contentsOf: fileURL) else {
                return nil
            }
            return (data, Self.mimeType(for: fileURL.pathExtension))
        }

        lock.lock()
        let baseDirectory = payloads[token]?.baseDirectory
        lock.unlock()

        guard let baseDirectory,
              let fileURL = Self.resolveAsset(relativePath: relativePath, baseDirectory: baseDirectory),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return (data, Self.mimeType(for: fileURL.pathExtension))
    }

    // MARK: - Helpers

    /// Resolves a request path beneath the document's directory, rejecting any
    /// escape (including symlinks that point outside it).
    static func resolveAsset(relativePath: String, baseDirectory: URL) -> URL? {
        let decoded = relativePath.removingPercentEncoding ?? relativePath
        guard !decoded.hasPrefix("/") else { return nil }
        guard !decoded.split(separator: "/").contains("..") else { return nil }

        let base = baseDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = base.appendingPathComponent(decoded)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()

        guard resolved.path.hasPrefix(base.path + "/") else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return nil
        }
        return resolved
    }

    private func respond(_ task: WKURLSchemeTask, data: Data, mimeType: String) {
        var headers = [
            "Content-Type": mimeType,
            "Content-Length": String(data.count),
            "Cache-Control": "no-store",
            "Content-Security-Policy": Self.contentSecurityPolicy
        ]
        headers["X-Content-Type-Options"] = "nosniff"

        let response = HTTPURLResponse(
            url: task.request.url ?? URL(string: "\(Self.scheme)://\(Self.host)/")!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )
        guard let response else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    static func mimeType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "json": return "application/json; charset=utf-8"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
