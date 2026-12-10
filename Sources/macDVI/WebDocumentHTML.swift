import CoreGraphics
import Foundation

/// Shared HTML shell and stylesheets for the WebKit-backed document pane.
enum WebDocumentHTML {
    static func page(title: String, head: String = "", bodyClass: String = "", body: String) -> String {
        let classAttribute = bodyClass.isEmpty ? "" : " class=\"\(bodyClass)\""
        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(HTMLText.escape(title))</title>
        \(head)
        </head>
        <body\(classAttribute)>
        \(body)
        </body>
        </html>
        """
    }

    static func svgPage(svg: String, size: CGSize) -> String {
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        let body = """
        <div class="sheet bg-target" id="macdvi-sheet" data-intrinsic-width="\(width)" data-intrinsic-height="\(height)" style="width: \(width)px; height: \(height)px;">\(svg)</div>
        """
        return page(
            title: "SVG",
            head: "<style>\n\(svgCSS)\n</style>",
            bodyClass: "bg-white",
            body: body
        )
    }

    static func markdownPage(title: String?, body: String, hasMath: Bool) -> String {
        let mathHead = hasMath
            ? "<link rel=\"stylesheet\" href=\"__katex__/katex.min.css\">"
            : ""
        return page(
            title: title ?? "Markdown",
            head: "\(mathHead)\n<style>\n\(markdownCSS)\n</style>",
            bodyClass: "",
            body: "\(body)"
        )
    }

    static let markdownCSS = """
    :root { color-scheme: light dark; }
    * { box-sizing: border-box; }
    html { background: #ffffff; }
    body {
        margin: 0 auto;
        padding: 36px 44px 72px;
        max-width: 820px;
        font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", "Segoe UI", sans-serif;
        font-size: 15px;
        line-height: 1.62;
        color: #1d1d1f;
        -webkit-text-size-adjust: 100%;
        overflow-wrap: break-word;
    }
    body.fit-width { max-width: none; }
    h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.6em; font-weight: 600; }
    h1 { font-size: 1.9em; letter-spacing: -0.015em; margin-top: 0; }
    h2 { font-size: 1.45em; padding-bottom: 0.25em; border-bottom: 1px solid rgba(127,127,127,0.25); }
    h3 { font-size: 1.2em; }
    h4 { font-size: 1.05em; }
    p { margin: 0.85em 0; }
    a { color: #0a66c2; text-decoration: none; }
    a:hover { text-decoration: underline; }
    strong { font-weight: 600; }
    del { opacity: 0.65; }
    code, pre, kbd, samp {
        font-family: ui-monospace, SFMono-Regular, "SF Mono", Menlo, Consolas, monospace;
        font-size: 0.88em;
    }
    p code, li code, td code, th code {
        background: rgba(127,127,127,0.14);
        padding: 1.5px 5px;
        border-radius: 4px;
    }
    pre {
        background: rgba(127,127,127,0.12);
        padding: 12px 14px;
        border-radius: 8px;
        overflow-x: auto;
        line-height: 1.45;
    }
    pre code { background: none; padding: 0; }
    blockquote {
        margin: 1em 0;
        padding: 0.15em 1em;
        border-left: 4px solid rgba(127,127,127,0.35);
        color: #5b5b60;
    }
    ul, ol { padding-left: 1.6em; margin: 0.8em 0; }
    li { margin: 0.25em 0; }
    li > p { margin: 0.2em 0; }
    table { border-collapse: collapse; margin: 1.1em 0; max-width: 100%; }
    th, td { border: 1px solid rgba(127,127,127,0.35); padding: 6px 12px; text-align: left; }
    th { background: rgba(127,127,127,0.10); font-weight: 600; }
    table.frontmatter { border: none; margin-bottom: 1.6em; font-size: 0.92em; }
    table.frontmatter th, table.frontmatter td { border-left: none; border-right: none; text-align: left; }
    table.frontmatter th { background: none; width: 26%; color: #6a6a70; font-weight: 500; }
    img { max-width: 100%; height: auto; }
    hr { border: none; border-top: 1px solid rgba(127,127,127,0.35); margin: 2.2em 0; }
    input[type="checkbox"] { margin: 0 0.5em 0 0; vertical-align: middle; }
    li:has(> input[type="checkbox"]) { list-style: none; margin-left: -1.2em; }
    li:has(> input[type="checkbox"]) > p:first-of-type { display: inline; }
    .math-inline { white-space: nowrap; }
    .math-display { margin: 1em 0; overflow-x: auto; overflow-y: hidden; text-align: center; }
    .math-display .katex-display { margin: 0; }
    @media (prefers-color-scheme: dark) {
        html, body { background: #1b1b1d; color: #e8e8ea; }
        a { color: #6cb2ff; }
        blockquote { color: #b0b0b8; }
        th { background: rgba(255,255,255,0.07); }
        table.frontmatter th { color: #a0a0a8; }
    }
    @media print {
        html, body { background: #ffffff !important; color: #000000 !important; }
        body { max-width: none; padding: 0; }
        a { color: #000000; text-decoration: underline; }
        pre, th { background: #f2f2f2 !important; }
        .math-display { overflow: visible; }
        h2, h3, h4, h5, h6 { break-after: avoid; }
        pre, blockquote, table, img { break-inside: avoid; }
    }
    """

    static let svgCSS = """
    :root { color-scheme: light dark; }
    * { box-sizing: border-box; }
    html, body { margin: 0; padding: 0; min-height: 100%; }
    body {
        display: flex;
        justify-content: flex-start;
        align-items: flex-start;
        background: #ececec;
    }
    body.bg-white { background: #ececec; }
    body.bg-checkerboard {
        background-color: #b4b4b4;
        background-image:
            linear-gradient(45deg, #8f8f8f 25%, transparent 25%, transparent 75%, #8f8f8f 75%),
            linear-gradient(45deg, #8f8f8f 25%, transparent 25%, transparent 75%, #8f8f8f 75%);
        background-size: 20px 20px;
        background-position: 0 0, 10px 10px;
    }
    body.bg-dark { background: #111113; }
    .sheet {
        flex: none;
        margin: 24px auto;
        box-shadow: 0 4px 20px rgba(0, 0, 0, 0.28);
        overflow: hidden;
    }
    body.bg-white .sheet { background: #ffffff; }
    body.bg-checkerboard .sheet { background: transparent; }
    body.bg-dark .sheet { background: #111113; box-shadow: none; }
    .sheet > svg { display: block; width: 100%; height: 100%; }
    @media print {
        html, body { background: #ffffff !important; }
        body { display: block; }
        .sheet {
            max-width: 100% !important;
            height: auto !important;
            margin: 0 auto;
            box-shadow: none;
            overflow: visible;
        }
        .sheet > svg { width: 100% !important; height: auto !important; }
    }
    """
}

enum HTMLText {
    static func escape(_ string: String) -> String {
        var output = string
        output = output.replacingOccurrences(of: "&", with: "&amp;")
        output = output.replacingOccurrences(of: "<", with: "&lt;")
        output = output.replacingOccurrences(of: ">", with: "&gt;")
        return output
    }

    static func escapeAttribute(_ string: String) -> String {
        escape(string)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "\n", with: "&#10;")
    }

    static func javascriptString(_ string: String) -> String {
        var output = string
        output = output.replacingOccurrences(of: "\\", with: "\\\\")
        output = output.replacingOccurrences(of: "\"", with: "\\\"")
        output = output.replacingOccurrences(of: "\n", with: "\\n")
        output = output.replacingOccurrences(of: "\r", with: "\\r")
        output = output.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
        output = output.replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return output
    }
}
