import DocumentThumbnail
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        let limit = request.maximumSize
        let pixels = Int(ceil(max(limit.width,limit.height) * request.scale))
        Task {
            do {
                let image = try await DocumentThumbnail.render(request.fileURL,pixels:pixels)
                let reply = DocumentThumbnail.quickLookDrawing(image,maximumSize:limit)
                handler(QLThumbnailReply(contextSize:reply.size,drawing:reply.draw),nil)
            } catch {
                handler(nil,error)
            }
        }
    }
}
