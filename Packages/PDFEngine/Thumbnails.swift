import ObjectEngine
import ImageEngine
import TextEngine
import CoreGraphics
import DocumentCore
import Foundation

public actor ThumbnailRenderer {
    private var appearances = SourceAnnotationAppearances()
    private var source: (URL, CGPDFDocument)?
    public init() {}
    public func image(page: NotePage, url: URL?, strokes: [Stroke], textBoxes: [TextBox] = [], images: [PageImage] = [], imageURLs: [String:URL] = [:], shapes: [PageShape] = [], layerOrder: [LayerRef] = [], longestSide: Int = 200) throws -> CGImage {
        try raster(page:page,url:url,content:PageContent(strokes:strokes,textBoxes:textBoxes,images:images,shapes:shapes,layerOrder:layerOrder),
                   imageURLs:imageURLs,longestSide:min(512,max(1,longestSide)))
    }
    /// Bounded full-page coverage for newly revealed paper during a pinch.
    public func gesturePreview(page:NotePage,url:URL?,content:PageContent,imageURLs:[String:URL]) throws -> CGImage {
        try raster(page:page,url:url,content:content,imageURLs:imageURLs,longestSide:1536)
    }
    private func raster(page:NotePage,url:URL?,content:PageContent,imageURLs:[String:URL],longestSide:Int) throws -> CGImage {
        try Task.checkCancellation()
        let m = page.mapping
        let scale = Double(longestSide) / max(m.width,m.height)
        let w = max(1,Int(ceil(m.width*scale))), h = max(1,Int(ceil(m.height*scale)))
        guard let c = CGContext(data:nil, width:w, height:h, bitsPerComponent:8, bytesPerRow:w*4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw NoteError.invalid("缩略图分配失败")
        }
        c.setFillColor(gray:1,alpha:1); c.fill(CGRect(x:0,y:0,width:w,height:h))
        c.translateBy(x:0,y:CGFloat(h)); c.scaleBy(x:scale,y:-scale)
        if let index = page.sourceIndex {
            guard let url else { throw NoteError.invalid("缩略图缺少 PDF 原件") }
            if source?.0 != url { source = (url,try PDFSource.open(url)) }
            guard let p = source?.1.page(at:index+1), try PDFSource.mapping(p) == page.physicalMapping else { throw NoteError.invalid("无法读取缩略图页") }
            try appearances.draw(p,at:url,mapping:m,in:c)
        } else { PaperRuling.draw(page, in:c) }
        try content.drawObjects(in:c,imageURLs:imageURLs,density:scale)
        guard let image = c.makeImage() else { throw NoteError.invalid("缩略图生成失败") }
        return image
    }
}
