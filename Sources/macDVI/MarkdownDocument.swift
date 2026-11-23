import Foundation
import Markdown

struct MarkdownHeading: Equatable {
    let level: Int
    let text: String
    let slug: String
}

struct MarkdownFrontmatterEntry: Equatable {
    let key: String
    let value: String
}

/// A parsed Markdown document with rendered HTML and the metadata the app needs
/// for sizing, search, and the info panel.
struct MarkdownDocument {
    let url: URL
    let source: String
    let html: String
    let title: String?
    let headings: [MarkdownHeading]
    let frontmatter: [MarkdownFrontmatterEntry]
    let plainText: String
    let inlineMathCount: Int
    let displayMathCount: Int
    let warnings: [String]

    var hasMath: Bool { inlineMathCount + displayMathCount > 0 }
    var mathCount: Int { inlineMathCount + displayMathCount }
    var wordCount: Int { plainText.split(whereSeparator: { $0.isWhitespace }).count }
}

enum MarkdownLoadError: LocalizedError {
    case notFound(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "Could not open Markdown: file does not exist at \(path)."
        case .unreadable(let reason):
            return "Could not open Markdown: \(reason)"
        }
    }
}

enum MarkdownDocumentLoader {
    static func isMarkdown(url: URL) -> Bool {
        SupportedDocumentTypes.isMarkdownExtension(url)
    }

    static func load(url: URL) throws -> MarkdownDocument {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw MarkdownLoadError.notFound(url.path)
        }
        let data = try Data(contentsOf: url)
        var warnings: [String] = []

        let decoded = decode(data)
        if let decodingWarning = decoded.warning {
            warnings.append(decodingWarning)
        }
        let normalized = decoded.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let extracted = extractFrontmatter(normalized)
        let frontmatter = extracted.entries
        if extracted.hadUnterminatedBlock {
            warnings.append("The YAML frontmatter block is not closed; it was treated as document text.")
        }

        let preprocessed = MarkdownMathPreprocessor.preprocess(extracted.body)
        let mathByPlaceholder = Dictionary(
            uniqueKeysWithValues: preprocessed.items.map { ($0.placeholder, $0) }
        )

        let document = Document(
            parsing: preprocessed.source,
            source: url,
            options: [.disableSmartOpts]
        )

        var visitor = MarkdownHTMLVisitor(
            mathByPlaceholder: mathByPlaceholder,
            baseDirectory: url.deletingLastPathComponent()
        )
        let bodyHTML = document.accept(&visitor)
        warnings.append(contentsOf: visitor.warnings)

        let title = firstNonEmpty(
            frontmatter.first(where: { $0.key.lowercased() == "title" })?.value,
            visitor.headings.first(where: { $0.level == 1 })?.text,
            url.deletingPathExtension().lastPathComponent
        )

        let frontmatterHTML = renderFrontmatter(frontmatter)
        let html = WebDocumentHTML.markdownPage(
            title: title,
            body: frontmatterHTML + bodyHTML,
            hasMath: !preprocessed.items.isEmpty
        )

        return MarkdownDocument(
            url: url,
            source: extracted.body,
            html: html,
            title: title,
            headings: visitor.headings,
            frontmatter: frontmatter,
            plainText: visitor.plainText,
            inlineMathCount: preprocessed.items.filter { !$0.isDisplay }.count,
            displayMathCount: preprocessed.items.filter(\.isDisplay).count,
            warnings: warnings
        )
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        candidates.compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func decode(_ data: Data) -> (text: String, warning: String?) {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            bytes = bytes.dropFirst(3)
        }
        if let utf8 = String(data: bytes, encoding: .utf8) {
            return (utf8, nil)
        }
        if let latin1 = String(data: bytes, encoding: .isoLatin1) {
            return (latin1, "The Markdown file is not valid UTF-8; it was decoded as Latin-1.")
        }
        return (String(decoding: bytes, as: UTF8.self), "The Markdown file has invalid encoding; unreadable bytes were replaced.")
    }

    private static func extractFrontmatter(_ source: String) -> (body: String, entries: [MarkdownFrontmatterEntry], hadUnterminatedBlock: Bool) {
        var lines = source.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return (source, [], false)
        }
        guard let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return (source, [], true)
        }

        let headerLines = Array(lines[1..<end])
        var entries: [MarkdownFrontmatterEntry] = []
        for line in headerLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
            var value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty {
                entries.append(MarkdownFrontmatterEntry(key: key, value: value))
            }
        }

        lines.removeSubrange(0...end)
        return (lines.joined(separator: "\n"), entries, false)
    }

    private static func renderFrontmatter(_ entries: [MarkdownFrontmatterEntry]) -> String {
        guard !entries.isEmpty else { return "" }
        let rows = entries
            .map { "<tr><th>\(HTMLText.escape($0.key))</th><td>\(HTMLText.escape($0.value))</td></tr>" }
            .joined(separator: "\n")
        return "<table class=\"frontmatter\">\n<tbody>\n\(rows)\n</tbody>\n</table>\n"
    }
}

// MARK: - HTML emission

struct MarkdownSlugger {
    private var used: [String: Int] = [:]

    mutating func slug(for text: String) -> String {
        var base = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                base.append(character)
            } else if character == " " || character == "-" || character == "_" {
                base.append("-")
            }
        }
        while base.hasPrefix("-") { base.removeFirst() }
        while base.hasSuffix("-") { base.removeLast() }
        if base.isEmpty { base = "section" }

        if let count = used[base] {
            used[base] = count + 1
            return "\(base)-\(count)"
        }
        used[base] = 1
        return base
    }
}

private struct MarkdownHTMLVisitor: MarkupVisitor {
    typealias Result = String

    let mathByPlaceholder: [String: MarkdownMathItem]
    let baseDirectory: URL?

    var headings: [MarkdownHeading] = []
    var plainText = ""
    var warnings: [String] = []
    private var slugger = MarkdownSlugger()
    private var columnAlignments: [Table.ColumnAlignment?] = []
    private var columnIndex = 0
    private var inTableHead = false

    init(mathByPlaceholder: [String: MarkdownMathItem], baseDirectory: URL?) {
        self.mathByPlaceholder = mathByPlaceholder
        self.baseDirectory = baseDirectory
    }

    mutating func defaultVisit(_ markup: Markup) -> String {
        descendInto(markup)
    }

    mutating func descendInto(_ markup: Markup) -> String {
        var result = ""
        for child in markup.children {
            result += child.accept(&self)
        }
        return result
    }

    mutating func visitDocument(_ document: Document) -> String {
        descendInto(document)
    }

    // MARK: Blocks

    mutating func visitHeading(_ heading: Heading) -> String {
        let text = heading.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = slugger.slug(for: text)
        headings.append(MarkdownHeading(level: heading.level, text: text, slug: slug))
        let content = descendInto(heading)
        plainText += "\n"
        return "<h\(heading.level) id=\"\(HTMLText.escapeAttribute(slug))\">\(content)</h\(heading.level)>\n"
    }

    mutating func visitParagraph(_ paragraph: Paragraph) -> String {
        let content = descendInto(paragraph)
        plainText += "\n"
        if isOnlyDisplayMath(paragraph) {
            return content.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }
        return "<p>\(content)</p>\n"
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String {
        "<blockquote>\n\(descendInto(blockQuote))</blockquote>\n"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        plainText += codeBlock.code + "\n"
        let languageClass: String
        if let language = codeBlock.language, !language.isEmpty {
            languageClass = " class=\"language-\(HTMLText.escapeAttribute(language))\""
        } else {
            languageClass = ""
        }
        return "<pre><code\(languageClass)>\(HTMLText.escape(codeBlock.code))</code></pre>\n"
    }

    mutating func visitHTMLBlock(_ html: HTMLBlock) -> String {
        let (sanitized, didStrip) = Self.sanitizeRawHTML(html.rawHTML)
        if didStrip, !warnings.contains(Self.strippedHTMLWarning) {
            warnings.append(Self.strippedHTMLWarning)
        }
        plainText += Self.stripTags(sanitized) + "\n"
        return sanitized + "\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String {
        "<hr>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) -> String {
        "<ul>\n\(descendInto(unorderedList))</ul>\n"
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) -> String {
        let start = orderedList.startIndex
        let startAttribute = start == 1 ? "" : " start=\"\(start)\""
        return "<ol\(startAttribute)>\n\(descendInto(orderedList))</ol>\n"
    }

    mutating func visitListItem(_ listItem: ListItem) -> String {
        var checkbox = ""
        if let state = listItem.checkbox {
            let checked = state == .checked ? " checked" : ""
            checkbox = "<input type=\"checkbox\" disabled\(checked)> "
        }
        plainText += "\n"
        return "<li>\(checkbox)\(descendInto(listItem))</li>\n"
    }

    // MARK: Tables

    mutating func visitTable(_ table: Table) -> String {
        columnAlignments = table.columnAlignments
        let content = descendInto(table)
        columnAlignments = []
        return "<table>\n\(content)</table>\n"
    }

    mutating func visitTableHead(_ tableHead: Table.Head) -> String {
        inTableHead = true
        let content = descendInto(tableHead)
        inTableHead = false
        return "<thead>\n\(content)</thead>\n"
    }

    mutating func visitTableBody(_ tableBody: Table.Body) -> String {
        "<tbody>\n\(descendInto(tableBody))</tbody>\n"
    }

    mutating func visitTableRow(_ tableRow: Table.Row) -> String {
        columnIndex = 0
        return "<tr>\n\(descendInto(tableRow))</tr>\n"
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) -> String {
        let alignment = columnIndex < columnAlignments.count ? columnAlignments[columnIndex] : nil
        columnIndex += 1
        let style: String
        switch alignment {
        case .left?: style = " style=\"text-align: left\""
        case .center?: style = " style=\"text-align: center\""
        case .right?: style = " style=\"text-align: right\""
        default: style = ""
        }
        let tag = inTableHead ? "th" : "td"
        let content = descendInto(tableCell)
        plainText += " "
        return "<\(tag)\(style)>\(content)</\(tag)>\n"
    }

    // MARK: Inlines

    mutating func visitText(_ text: Text) -> String {
        plainText += plainTextOnly(from: text.string)
        return renderMath(in: HTMLText.escape(text.string))
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) -> String {
        "<em>\(descendInto(emphasis))</em>"
    }

    mutating func visitStrong(_ strong: Strong) -> String {
        "<strong>\(descendInto(strong))</strong>"
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> String {
        "<del>\(descendInto(strikethrough))</del>"
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String {
        plainText += inlineCode.code
        return "<code>\(HTMLText.escape(inlineCode.code))</code>"
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String {
        let (sanitized, didStrip) = Self.sanitizeRawHTML(inlineHTML.rawHTML)
        if didStrip, !warnings.contains(Self.strippedHTMLWarning) {
            warnings.append(Self.strippedHTMLWarning)
        }
        plainText += Self.stripTags(sanitized)
        return sanitized
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String {
        plainText += "\n"
        return "<br>\n"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String {
        plainText += " "
        return "\n"
    }

    mutating func visitLink(_ link: Link) -> String {
        let destination = Self.sanitizedDestination(link.destination ?? "")
        var attributes = " href=\"\(HTMLText.escapeAttribute(destination))\""
        if let title = link.title, !title.isEmpty {
            attributes += " title=\"\(HTMLText.escapeAttribute(title))\""
        }
        return "<a\(attributes)>\(descendInto(link))</a>"
    }

    mutating func visitImage(_ image: Image) -> String {
        let source = image.source ?? ""
        var attributes = " src=\"\(HTMLText.escapeAttribute(Self.sanitizedDestination(source)))\""
        let alt = image.plainText
        attributes += " alt=\"\(HTMLText.escapeAttribute(alt))\""
        if let title = image.title, !title.isEmpty {
            attributes += " title=\"\(HTMLText.escapeAttribute(title))\""
        }
        warnIfMissingLocalImage(source)
        return "<img\(attributes)>"
    }

    mutating func visitCustomBlock(_ customBlock: CustomBlock) -> String {
        descendInto(customBlock)
    }

    mutating func visitBlockDirective(_ blockDirective: BlockDirective) -> String {
        descendInto(blockDirective)
    }

    // MARK: Helpers

    private mutating func warnIfMissingLocalImage(_ source: String) {
        guard !source.isEmpty,
              !source.hasPrefix("http://"),
              !source.hasPrefix("https://"),
              !source.hasPrefix("data:"),
              !source.hasPrefix("//"),
              !source.hasPrefix("#") else { return }
        guard let baseDirectory else { return }

        let decodedPath = source.removingPercentEncoding ?? source
        let candidate = baseDirectory.appendingPathComponent(decodedPath)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            let warning = "Image not found: \(decodedPath)"
            if !warnings.contains(warning) {
                warnings.append(warning)
            }
        }
    }

    private func renderMath(in escapedText: String) -> String {
        guard !mathByPlaceholder.isEmpty else { return escapedText }
        var output = escapedText
        for (placeholder, item) in mathByPlaceholder where output.contains(placeholder) {
            let escapedLatex = HTMLText.escapeAttribute(item.latex)
            let visibleLatex = HTMLText.escape(item.latex)
            let element: String
            if item.isDisplay {
                element = "<div class=\"math-display\" data-math=\"\(escapedLatex)\">\(visibleLatex)</div>"
            } else {
                element = "<span class=\"math-inline\" data-math=\"\(escapedLatex)\">\(visibleLatex)</span>"
            }
            output = output.replacingOccurrences(of: placeholder, with: element)
        }
        return output
    }

    private func isOnlyDisplayMath(_ paragraph: Paragraph) -> Bool {
        let children = Array(paragraph.children)
        guard children.count == 1, let text = children[0] as? Text else { return false }
        let trimmed = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let item = mathByPlaceholder[trimmed] else { return false }
        return item.isDisplay
    }

    private func plainTextOnly(from raw: String) -> String {
        var output = raw
        for placeholder in mathByPlaceholder.keys where output.contains(placeholder) {
            output = output.replacingOccurrences(of: placeholder, with: " ")
        }
        return output
    }

    private static func sanitizedDestination(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") {
            return "#"
        }
        return raw
    }

    static let strippedHTMLWarning = "Removed active content (script, iframe, event handlers, or javascript: URLs) from raw HTML."

    static func sanitizeRawHTML(_ html: String) -> (String, Bool) {
        var output = html
        var didStrip = false

        let patterns: [(pattern: String, replacement: String)] = [
            ("(?is)<script\\b[^>]*>.*?</script\\s*>", ""),
            ("(?is)<iframe\\b[^>]*>.*?</iframe\\s*>", ""),
            ("(?is)<script\\b[^>]*?/>", ""),
            ("(?i)\\s+on[a-z0-9_-]+\\s*=\\s*(\"[^\"]*\"|'[^']*')", ""),
            ("(?is)</?script\\b[^>]*>", ""),
            ("(?is)</?iframe\\b[^>]*>", "")
        ]
        for entry in patterns {
            if output.range(of: entry.pattern, options: .regularExpression) != nil {
                output = output.replacingOccurrences(of: entry.pattern, with: entry.replacement, options: .regularExpression)
                didStrip = true
            }
        }
        if output.range(of: "(?i)javascript\\s*:", options: .regularExpression) != nil {
            output = output.replacingOccurrences(of: "(?i)javascript\\s*:", with: "blocked:", options: .regularExpression)
            didStrip = true
        }
        return (output, didStrip)
    }

    static func stripTags(_ html: String) -> String {
        html
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
    }
}
