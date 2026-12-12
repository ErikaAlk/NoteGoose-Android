import CoreGraphics
import DocumentCore
import Foundation
import ImageIO
import PDFEngine
import UniformTypeIdentifiers

public enum PagePNG {
    public static func writeSelection(_ snapshot:DocumentSnapshot,original:URL?,in folder:URL,numbering:[UUID],
                                      assets:[String:URL] = [:],imageURLs:[String:URL] = [:]) throws -> [URL] {
        let numbers = Dictionary(uniqueKeysWithValues:numbering.enumerated().map { ($0.element,$0.offset+1) })
        return try snapshot.pages.enumerated().map { i,page in
            guard let number = numbers[page.page.id] else { throw NoteError.invalid("导出页已不在文稿中") }
            let file = folder.appendingPathComponent(String(format:String(localized: "%03d-第%d页.png"),i+1,number))
            let doc = Notebook(id:snapshot.document.id,title:snapshot.document.title,sourceHash:snapshot.document.sourceHash,pages:[page.page])
            let one = DocumentSnapshot(document:doc,revision:snapshot.revision,pages:[page])
            try autoreleasepool { try write(one,original:original,to:file,assets:assets,imageURLs:imageURLs) }
            return file
        }
    }

    public static func write(_ snapshot: DocumentSnapshot, original: URL?, to output: URL,
                             assets: [String:URL] = [:], imageURLs: [String:URL] = [:]) throws {
        guard snapshot.pages.count == 1, let page = snapshot.pages.first?.page else { throw NoteError.invalid("PNG 需要一张已提交的页面") }
        let directory = output.deletingLastPathComponent()
        let intermediate = directory.appendingPathComponent(UUID().uuidString+".pdf")
        let draft = directory.appendingPathComponent(UUID().uuidString+".png")
        defer {
            try? FileManager.default.removeItem(at:intermediate)
            try? FileManager.default.removeItem(at:draft)
        }
        try VectorPDF.write(snapshot,original:original,to:intermediate,assets:assets,imageURLs:imageURLs)
        let pdf = try PDFSource.open(intermediate)
        let scale = min(2,4096/max(page.mapping.width,page.mapping.height))
        let width = max(1,Int((page.mapping.width*scale).rounded())), height = max(1,Int((page.mapping.height*scale).rounded()))
        guard let src = pdf.page(at:1), let rgb = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,space:rgb,
                                  bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw NoteError.invalid("无法建立页面图像") }
        let box = CGRect(x:0,y:0,width:width,height:height)
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(box)
        ctx.scaleBy(x:CGFloat(width)/page.mapping.width,y:CGFloat(height)/page.mapping.height)
        ctx.drawPDFPage(src)
        guard let image = ctx.makeImage(), let file = CGImageDestinationCreateWithURL(draft as CFURL,UTType.png.identifier as CFString,1,nil) else {
            throw NoteError.invalid("无法创建 PNG")
        }
        CGImageDestinationAddImage(file,image,nil)
        guard CGImageDestinationFinalize(file) else { throw NoteError.invalid("PNG 写入失败") }
        try FileManager.default.moveItem(at:draft,to:output)
    }
}
