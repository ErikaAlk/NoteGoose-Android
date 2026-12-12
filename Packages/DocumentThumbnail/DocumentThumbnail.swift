import CoreGraphics
import DocumentCore
import Foundation
import NativeDocumentReader
import PDFEngine

public enum DocumentThumbnail {
    public static func quickLookDrawing(_ image:CGImage, maximumSize:CGSize)
        -> (size:CGSize, draw:(CGContext) -> Bool) {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let scale = min(maximumSize.width / w,maximumSize.height / h)
        let size = CGSize(width:w * scale,height:h * scale)
        return (size, { context in
            // Quick Look takes points but allocates a scaled bitmap. Use the actual
            // backing extent, including pixel rounding and any existing CTM scale.
            let pixels = CGRect(x:0,y:0,width:context.width,height:context.height)
            let bounds = context.convertToUserSpace(pixels)
            guard !bounds.isEmpty, !bounds.isInfinite else { return false }
            context.draw(image,in:bounds)
            return true
        })
    }

    public static func render(_ url:URL, pixels:Int) async throws -> CGImage {
        switch try NotebookFilePackage.cover(in:url) {
        case let .page(content,pdf,images):
            return try await ThumbnailRenderer().image(page:content.page, url:pdf, strokes:content.strokes,
                textBoxes:content.textBoxes, images:content.images, imageURLs:images,
                shapes:content.shapes, layerOrder:content.layerOrder, longestSide:pixels)
        case .oversized(let mapping):
            return try placeholder(mapping,pixels:pixels)
        }
    }

    // Show an ellipsis instead of blank paper or another page's private content.
    private static func placeholder(_ mapping:PageMapping,pixels:Int) throws -> CGImage {
        try Task.checkCancellation()
        let limit = Double(min(512,max(1,pixels))), side = max(mapping.width,mapping.height)
        let width = max(1,Int(ceil(mapping.width / side * limit)))
        let height = max(1,Int(ceil(mapping.height / side * limit)))
        guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:4*width,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw NoteError.invalid("缩略图分配失败") }
        let bounds = CGRect(x:0,y:0,width:width,height:height)
        context.setFillColor(gray:0.94,alpha:1)
        context.fill(bounds)
        let diameter = min(bounds.width,bounds.height) / 14
        context.setFillColor(gray:0.42,alpha:1)
        for offset:CGFloat in [-2,0,2] {
            context.fillEllipse(in:CGRect(x:bounds.midX + (offset-0.5)*diameter,y:bounds.midY - diameter/2,
                                          width:diameter,height:diameter))
        }
        guard let image = context.makeImage() else { throw NoteError.invalid("缩略图生成失败") }
        return image
    }
}
