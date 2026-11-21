import AppKit
import CoreGraphics
import Foundation
import QuickLookThumbnailing

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        TeXFileLocator.allowSubprocessLookup = false

        do {
            let plan = try ThumbnailPageRenderer.makeRenderPlan(
                for: request.fileURL,
                maximumSize: request.maximumSize,
                scale: request.scale
            )
            let reply = QLThumbnailReply(contextSize: plan.contextSize) {
                guard let context = NSGraphicsContext.current?.cgContext else {
                    return false
                }
                return plan.draw(context)
            }
            handler(reply, nil)
        } catch {
            handler(nil, error)
        }
    }
}
