import Foundation
import UniformTypeIdentifiers

/// Central list of file types macDVI opens.
enum SupportedDocumentTypes {
    static let dviExtensions = ["dvi", "xdv"]
    static let postScriptExtensions = ["ps", "eps"]
    static let pdfExtensions = ["pdf"]
    static let svgExtensions = ["svg", "svgz"]
    static let markdownExtensions = ["md", "markdown", "mdown", "mkd", "mkdn"]

    static let allExtensions: [String] =
        pdfExtensions + svgExtensions + markdownExtensions + postScriptExtensions + dviExtensions

    static func isSVGExtension(_ url: URL) -> Bool {
        svgExtensions.contains(url.pathExtension.lowercased())
    }

    static func isMarkdownExtension(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }

    static func isSupportedExtension(_ url: URL) -> Bool {
        allExtensions.contains(url.pathExtension.lowercased())
    }

    /// Content types for `NSOpenPanel`; unknown extensions are skipped so the
    /// panel never degrades into allowing every file.
    static var allowedContentTypes: [UTType] {
        var types: [UTType] = []
        var seen = Set<String>()

        func add(_ type: UTType?) {
            guard let type, !type.conforms(to: .data) || type == .data ? type.identifier != "public.data" : true else {
                return
            }
            guard seen.insert(type.identifier).inserted else { return }
            types.append(type)
        }

        add(.svg)
        for ext in allExtensions {
            add(UTType(filenameExtension: ext))
        }
        return types
    }
}
