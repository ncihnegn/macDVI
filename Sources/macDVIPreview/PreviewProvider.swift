import Foundation
import Quartz
import QuickLookUI
import UniformTypeIdentifiers

@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(
        for request: QLFilePreviewRequest,
        completionHandler handler: @escaping (QLPreviewReply?, Error?) -> Void
    ) {
        TeXFileLocator.allowSubprocessLookup = false
        let fileURL = request.fileURL
        let initialSize = PreviewDocumentRenderer.quickPageSize(for: fileURL)
        let reply = QLPreviewReply(
            dataOfContentType: .pdf,
            contentSize: initialSize
        ) { replyToUpdate in
            replyToUpdate.title = fileURL.lastPathComponent
            return try PreviewDocumentRenderer.renderPDFData(for: fileURL)
        }
        handler(reply, nil)
    }
}
