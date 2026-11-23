import AppKit
import Foundation
import PDFKit

let arguments = Array(CommandLine.arguments.dropFirst())

func formatPointSize(_ size: CGSize) -> String {
    String(format: "%.0f × %.0f pt", size.width, size.height)
}

func matchingSnippets(in text: String, query: String, caseSensitive: Bool) -> [String] {
    guard !query.isEmpty, !text.isEmpty else { return [] }
    var options: NSString.CompareOptions = [.literal]
    if !caseSensitive { options.insert(.caseInsensitive) }
    let nsText = text as NSString
    var results: [String] = []
    var searchRange = NSRange(location: 0, length: nsText.length)
    while searchRange.length > 0 {
        let found = nsText.range(of: query, options: options, range: searchRange)
        guard found.location != NSNotFound, found.length > 0 else { break }
        results.append(nsText.substring(with: found))
        let nextLocation = found.location + found.length
        guard nextLocation < nsText.length else { break }
        searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)
    }
    return results
}

func renderWebPage(
    content: WebDocumentView.Content,
    viewport: CGSize,
    pageNumber: Int,
    outURL: URL
) throws {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    var finished = false
    var renderedImage: NSImage?
    guard let renderer = OffscreenWebRenderer(
        content: content,
        viewport: viewport,
        onBeforeSnapshot: {
            if pageNumber > 1 {
                OffscreenRenderState.scrollToPage(pageNumber)
            }
        },
        completion: { image in
            renderedImage = image
            finished = true
        }
    ) else {
        throw NSError(domain: "macDVI", code: 1, userInfo: [NSLocalizedDescriptionKey: "invalid viewport" ])
    }
    OffscreenRenderState.activeRenderer = renderer
    renderer.failAfter(25)

    let deadline = Date().addingTimeInterval(30)
    while !finished && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    guard finished, let image = renderedImage,
          let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) else {
        throw NSError(domain: "macDVI", code: 2, userInfo: [NSLocalizedDescriptionKey: "could not snapshot the rendered page"])
    }
    try png.write(to: outURL)
    print("Rendered page \(pageNumber) to \(outURL.path)")
}

enum OffscreenRenderState {
    static var activeRenderer: OffscreenWebRenderer?
    static func scrollToPage(_ page: Int) {
        activeRenderer?.scrollToPage(page)
    }
}


if let inspectIndex = arguments.firstIndex(of: "--inspect") {
    var inspectArguments = arguments
    inspectArguments.remove(at: inspectIndex)
    guard let path = inspectArguments.first else {
        FileHandle.standardError.write(Data("usage: macDVI --inspect path/to/file\n".utf8))
        exit(64)
    }

    do {
        let url = URL(fileURLWithPath: path)
        if DVIDocumentLoader.isPDF(url: url) {
            guard let pdfDoc = PDFDocument(url: url) else {
                FileHandle.standardError.write(Data("Could not open PDF file at \(url.path)\n".utf8))
                exit(1)
            }
            print("PDF: \(url.lastPathComponent)")
            print("Pages: \(pdfDoc.pageCount)")
            if pdfDoc.isEncrypted {
                print("Encrypted: \(pdfDoc.isEncrypted)")
            }
            if pdfDoc.isLocked {
                print("Locked: \(pdfDoc.isLocked)")
            }
            if let attributes = pdfDoc.documentAttributes {
                if let title = attributes[PDFDocumentAttribute.titleAttribute] as? String, !title.isEmpty {
                    print("Title: \(title)")
                }
                if let author = attributes[PDFDocumentAttribute.authorAttribute] as? String, !author.isEmpty {
                    print("Author: \(author)")
                }
                if let creator = attributes[PDFDocumentAttribute.creatorAttribute] as? String, !creator.isEmpty {
                    print("Creator: \(creator)")
                }
                if let producer = attributes[PDFDocumentAttribute.producerAttribute] as? String, !producer.isEmpty {
                    print("Producer: \(producer)")
                }
            }
            if let firstPage = pdfDoc.page(at: 0) {
                let bounds = firstPage.bounds(for: .mediaBox)
                print("Page 1 size: \(bounds.width) x \(bounds.height) pt")
            }
            exit(0)
        }

        if SVGDocumentLoader.isSVG(url: url) {
            let svg = try SVGDocumentLoader.load(url: url)
            print("SVG: \(url.lastPathComponent)")
            print("Size: \(formatPointSize(svg.intrinsicSize))")
            if let box = svg.viewBox {
                print("viewBox: \(box.minX) \(box.minY) \(box.width) \(box.height)")
            }
            let lines = svg.extractedText.split(separator: "\n")
            print("Text elements: \(lines.count)")
            if !svg.extractedText.isEmpty {
                print("Text:\n  " + lines.map(String.init).joined(separator: "\n  "))
            }
            if !svg.warnings.isEmpty {
                print("Warnings (\(svg.warnings.count)):")
                for warning in svg.warnings {
                    print("  \(warning)")
                }
            }
            exit(0)
        }

        if MarkdownDocumentLoader.isMarkdown(url: url) {
            let markdown = try MarkdownDocumentLoader.load(url: url)
            print("Markdown: \(url.lastPathComponent)")
            if let title = markdown.title {
                print("Title: \(title)")
            }
            if !markdown.frontmatter.isEmpty {
                print("Frontmatter:")
                for entry in markdown.frontmatter {
                    print("  \(entry.key): \(entry.value)")
                }
            }
            print("Headings (\(markdown.headings.count)):")
            for heading in markdown.headings {
                let hashes = String(repeating: "#", count: heading.level)
                print("  \(hashes) \(heading.text) [#\(heading.slug)]")
            }
            print("Words: \(markdown.wordCount)")
            print("Math: \(markdown.inlineMathCount) inline, \(markdown.displayMathCount) display")
            if !markdown.warnings.isEmpty {
                print("Warnings (\(markdown.warnings.count)):")
                for warning in markdown.warnings {
                    print("  \(warning)")
                }
            }
            exit(0)
        }

        let document = try DVIParser(url: url).parse()
        print("DVI: \(url.lastPathComponent)")
        print("Pages: \(document.pages.count)")
        print("Fonts: \(document.fonts.values.map { $0.name }.sorted().joined(separator: ", "))")
        let type1Provider = Type1FontProvider(documentURL: url)
        let type1Fonts = document.fonts.values
            .compactMap { type1Provider.font(for: $0)?.postScriptName }
            .sorted()
        if !type1Fonts.isEmpty {
            print("Type 1 fonts: \(type1Fonts.joined(separator: ", "))")
        }
        var graphics: [String] = []
        for (pageIdx, page) in document.pages.enumerated() {
            for item in page.items {
                if case .psGraphic(let g) = item {
                    graphics.append("Page \(pageIdx + 1): \(g.filePath) at (\(g.x), \(g.y)) (\(g.targetWidth)x\(g.targetHeight))")
                }
            }
        }

        if !graphics.isEmpty {
            print("Graphics (\(graphics.count)):\n  " + graphics.joined(separator: "\n  "))
        }
        print("PostScript headers: \(document.postScriptHeaders.count)")
        let page1PSCount = document.pages.first?.items.filter {
            if case .psInline = $0 { return true }
            return false
        }.count ?? 0
        print("Page 1 inline PostScript items: \(page1PSCount)")
        if !document.warnings.isEmpty {
            print("Warnings (\(document.warnings.count)):")
            for w in document.warnings {
                print("  \(w)")
            }
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if let renderIndex = arguments.firstIndex(of: "--render-page") {
    var renderArgs = arguments
    renderArgs.remove(at: renderIndex)
    guard renderArgs.count >= 3,
          let pageNum = Int(renderArgs[1]) else {
        FileHandle.standardError.write(Data("usage: macDVI --render-page file <pageNumber> <out.png>\n".utf8))
        exit(64)
    }
    let docURL = URL(fileURLWithPath: renderArgs[0])
        let outURL = URL(fileURLWithPath: renderArgs[2])
        do {
            if SVGDocumentLoader.isSVG(url: docURL) {
                guard pageNum == 1 else {
                    FileHandle.standardError.write(Data("page out of bounds\n".utf8))
                    exit(1)
                }
                let svg = try SVGDocumentLoader.load(url: docURL)
                try renderWebPage(
                    content: .svg(svg),
                    viewport: CGSize(width: 1000, height: 900),
                    pageNumber: pageNum,
                    outURL: outURL
                )
                exit(0)
            }

            if MarkdownDocumentLoader.isMarkdown(url: docURL) {
                guard pageNum >= 1 else {
                    FileHandle.standardError.write(Data("page out of bounds\n".utf8))
                    exit(1)
                }
                let markdown = try MarkdownDocumentLoader.load(url: docURL)
                try renderWebPage(
                    content: .markdown(markdown),
                    viewport: CGSize(width: 1000, height: 1400),
                    pageNumber: pageNum,
                    outURL: outURL
                )
                exit(0)
            }

            if DVIDocumentLoader.isPDF(url: docURL) {
            guard let pdfDoc = PDFDocument(url: docURL) else {
                FileHandle.standardError.write(Data("could not open PDF file\n".utf8))
                exit(1)
            }
            guard pageNum >= 1, pageNum <= pdfDoc.pageCount else {
                FileHandle.standardError.write(Data("page out of bounds\n".utf8))
                exit(1)
            }
            guard let page = pdfDoc.page(at: pageNum - 1) else {
                FileHandle.standardError.write(Data("could not get page\n".utf8))
                exit(1)
            }
            let pageRect = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: pageRect.size, for: .mediaBox)
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) {
                try png.write(to: outURL)
                print("Rendered page \(pageNum) to \(outURL.path)")
            }
            exit(0)
        }

        let doc = try DVIParser(url: docURL).parse()
        guard pageNum >= 1, pageNum <= doc.pages.count else {
            FileHandle.standardError.write(Data("page out of bounds\n".utf8))
            exit(1)
        }
        let page = doc.pages[pageNum - 1]
        let pageRect = NSRect(origin: .zero, size: page.mediaBox)
        let view = DVIDocumentView(frame: pageRect)
        view.document = doc
        let img = view.pageImage(at: pageNum - 1, page: page, in: pageRect, document: doc)
        if let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:]) {
            try png.write(to: outURL)
            print("Rendered page \(pageNum) to \(outURL.path)")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if let loadTestIndex = arguments.firstIndex(of: "--load-test") {
    var loadTestArguments = arguments
    loadTestArguments.remove(at: loadTestIndex)
    guard let path = loadTestArguments.first else {
        FileHandle.standardError.write(Data("usage: macDVI --load-test path/to/file\n".utf8))
        exit(64)
    }

    do {
        let url = URL(fileURLWithPath: path)
        let result = try DVIDocumentLoader.load(url: url)
        switch result {
        case .pdf(let conversion):
            print("Loaded via \(conversion.converterName): \(conversion.pdfURL.path)")
        case .native(let document):
            print("Loaded natively: \(document.pages.count) page(s)")
        case .svg(let document):
            print("Loaded SVG: \(formatPointSize(document.intrinsicSize))")
        case .markdown(let document):
            print("Loaded Markdown: \(document.headings.count) heading(s), \(document.wordCount) word(s), \(document.mathCount) math span(s)")
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if let searchTestIndex = arguments.firstIndex(of: "--test-search") {
    var searchArgs = arguments
    searchArgs.remove(at: searchTestIndex)
    guard searchArgs.count >= 2 else {
        FileHandle.standardError.write(Data("usage: macDVI --test-search <file> <query> [--case-sensitive]\n".utf8))
        exit(64)
    }
    let filePath = searchArgs[0]
    let query = searchArgs[1]
    let caseSensitive = searchArgs.contains("--case-sensitive")

    let url = URL(fileURLWithPath: filePath)

    if SVGDocumentLoader.isSVG(url: url) {
        do {
            let svg = try SVGDocumentLoader.load(url: url)
            let matches = matchingSnippets(in: svg.extractedText, query: query, caseSensitive: caseSensitive)
            print("SVG search for '\(query)' found \(matches.count) match(es):")
            for (index, snippet) in matches.enumerated() {
                print("  [\(index + 1)] '\(snippet)'")
            }
            exit(0)
        } catch {
            print("SVG search error: \(error.localizedDescription)")
            exit(1)
        }
    }

    if MarkdownDocumentLoader.isMarkdown(url: url) {
        do {
            let markdown = try MarkdownDocumentLoader.load(url: url)
            let matches = matchingSnippets(in: markdown.plainText, query: query, caseSensitive: caseSensitive)
            print("Markdown search for '\(query)' found \(matches.count) match(es):")
            for (index, snippet) in matches.enumerated() {
                print("  [\(index + 1)] '\(snippet)'")
            }
            exit(0)
        } catch {
            print("Markdown search error: \(error.localizedDescription)")
            exit(1)
        }
    }

    if DVIDocumentLoader.isPDF(url: url) {
        guard let pdfDoc = PDFDocument(url: url) else {
            print("Failed to load PDF: \(url.path)")
            exit(1)
        }
        var options: NSString.CompareOptions = [.literal]
        if !caseSensitive {
            options.insert(.caseInsensitive)
        }
        let matches = pdfDoc.findString(query, withOptions: options)
        print("PDF search for '\(query)' found \(matches.count) match(es):")
        for (i, m) in matches.enumerated() {
            let pageNum = m.pages.first.flatMap { pdfDoc.index(for: $0) + 1 } ?? 0
            print("  [\(i + 1)] Page \(pageNum): '\(m.string ?? "")'")
        }
        exit(0)
    } else {
        do {
            let doc = try DVIParser(url: url).parse()
            let engine = DVISearchEngine()
            let matches = engine.search(document: doc, query: query, caseSensitive: caseSensitive)
            print("DVI search for '\(query)' found \(matches.count) match(es):")
            for (i, m) in matches.enumerated() {
                print("  [\(i + 1)] Page \(m.pageIndex + 1): '\(m.text)' with \(m.rects.count) rect(s): \(m.rects)")
            }
            exit(0)
        } catch {
            print("DVI search error: \(error.localizedDescription)")
            exit(1)
        }
    }
}

// MARK: - SyncTeX CLI Support

func parseSyncTeXLocation(_ loc: String) -> (file: String, line: Int, column: Int?)? {
    let parts = loc.split(separator: ":").map(String.init)
    if parts.count >= 2 {
        if let line = Int(parts[0]) {
            if parts.count >= 3, let col = Int(parts[1]) {
                let file = parts.dropFirst(2).joined(separator: ":")
                return (file, line, col)
            } else {
                let file = parts.dropFirst(1).joined(separator: ":")
                return (file, line, nil)
            }
        }
        if let line = Int(parts[1]) {
            let col = parts.count >= 3 ? Int(parts[2]) : nil
            return (parts[0], line, col)
        }
    }
    return nil
}

if let testForwardIndex = arguments.firstIndex(of: "--test-synctex-forward") {
    var testArgs = arguments
    testArgs.remove(at: testForwardIndex)
    guard testArgs.count >= 2,
          let parsed = parseSyncTeXLocation(testArgs[0]) else {
        FileHandle.standardError.write(Data("usage: macDVI --test-synctex-forward <file:line[:col]> <doc>\n".utf8))
        exit(64)
    }
    let docURL = URL(fileURLWithPath: testArgs[1])
    guard let result = SyncTeXService.shared.forwardSync(
        documentURL: docURL,
        sourceFile: parsed.file,
        line: parsed.line,
        column: parsed.column
    ) else {
        FileHandle.standardError.write(Data("No SyncTeX match found for \(parsed.file):\(parsed.line)\n".utf8))
        exit(1)
    }
    print("SyncTeX forward result:")
    print("  File: \(result.file)")
    print("  Line: \(result.line)")
    print("  Page: \(result.page)")
    print("  Rect: \(result.rect)")
    print("  Point: \(result.point)")
    exit(0)
}

if let testBackwardIndex = arguments.firstIndex(of: "--test-synctex-backward") {
    var testArgs = arguments
    testArgs.remove(at: testBackwardIndex)
    guard testArgs.count >= 2 else {
        FileHandle.standardError.write(Data("usage: macDVI --test-synctex-backward <page>:<x>:<y> <doc>\n".utf8))
        exit(64)
    }
    let locParts = testArgs[0].split(separator: ":").compactMap { Double($0) }
    guard locParts.count >= 3 else {
        FileHandle.standardError.write(Data("Invalid coordinate format. Use <page>:<x>:<y>\n".utf8))
        exit(64)
    }
    let page = Int(locParts[0])
    let pt = CGPoint(x: locParts[1], y: locParts[2])
    let docURL = URL(fileURLWithPath: testArgs[1])
    guard let result = SyncTeXService.shared.backwardSync(
        documentURL: docURL,
        page: page,
        point: pt
    ) else {
        FileHandle.standardError.write(Data("No SyncTeX record found for page \(page) at \(pt)\n".utf8))
        exit(1)
    }
    print("SyncTeX backward result:")
    print("  File: \(result.file)")
    print("  Line: \(result.line)")
    print("  Column: \(result.column)")
    print("  Page: \(result.page)")
    print("  Rect: \(result.rect)")
    exit(0)
}

var initialSyncTeXForward: (sourceFile: String, line: Int, column: Int?, docURL: URL?)? = nil
if let synctexIndex = arguments.firstIndex(of: "--synctex-forward") {
    var remaining = arguments
    remaining.remove(at: synctexIndex)
    if !remaining.isEmpty, let parsed = parseSyncTeXLocation(remaining[0]) {
        let docPath = remaining.count > 1 ? remaining[1] : nil
        let docURL = docPath.flatMap { URL(fileURLWithPath: $0) }
        initialSyncTeXForward = (parsed.file, parsed.line, parsed.column, docURL)

        let myPid = ProcessInfo.processInfo.processIdentifier
        let runningInstance = NSWorkspace.shared.runningApplications.first { app in
            (app.bundleIdentifier == "com.macDVI" || app.localizedName == "macDVI") &&
            app.processIdentifier != myPid
        }

        if let running = runningInstance {
            var userInfo: [String: String] = [
                "file": parsed.file,
                "line": "\(parsed.line)"
            ]
            if let col = parsed.column { userInfo["col"] = "\(col)" }
            if let docURL { userInfo["doc"] = docURL.path }

            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.macDVI.synctexForward"),
                object: nil,
                userInfo: userInfo,
                deliverImmediately: true
            )
            running.activate(options: [.activateIgnoringOtherApps])
            usleep(50_000) // 50ms to allow notification dispatch
            exit(0)
        }
    }
}

var fileURLs = arguments
    .filter { !$0.hasPrefix("-") }
    .map { URL(fileURLWithPath: $0) }

if let fwdDocURL = initialSyncTeXForward?.docURL, !fileURLs.contains(fwdDocURL) {
    fileURLs.insert(fwdDocURL, at: 0)
}

if !fileURLs.isEmpty {
    let myPid = ProcessInfo.processInfo.processIdentifier
    let runningInstance = NSWorkspace.shared.runningApplications.first { app in
        (app.bundleIdentifier == "com.macDVI" || app.localizedName == "macDVI") &&
        app.processIdentifier != myPid
    }

    if let running = runningInstance {
        for url in fileURLs {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.macDVI.openFile"),
                object: nil,
                userInfo: ["file": url.path],
                deliverImmediately: true
            )
        }
        running.activate(options: [.activateIgnoringOtherApps])
        usleep(50_000)
        exit(0)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate(initialFileURLs: fileURLs, initialSyncTeXForward: initialSyncTeXForward)
app.delegate = delegate
app.run()
