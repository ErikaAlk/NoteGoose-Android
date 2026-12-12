import CryptoKit
import DocumentCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ImageSource: Sendable {
    public let data: Data
    public let resource: ImageResource
    public init(_ url: URL) throws {
        let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize
        guard let size, size<=64*1024*1024 else { throw NoteError.invalid("图片超过 64 MiB") }
        try self.init(data:Data(contentsOf:url))
    }
    public init(data: Data) throws {
        guard data.count<=64*1024*1024,
              let source = CGImageSourceCreateWithData(data as CFData,nil),
              let type = CGImageSourceGetType(source),
              [UTType.png.identifier,UTType.jpeg.identifier].contains(type as String),
              CGImageSourceGetCount(source)==1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w>0, h>0, w<=48_000_000/h else { throw NoteError.invalid("请选择有效的静态 PNG 或 JPEG，最多 4800 万像素") }
        // Image I/O can return a partial thumbnail and report success even for a PNG
        // cut inside its first IDAT chunk. Check the container before retaining bytes.
        let complete = data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to:UInt8.self)
            return type as String == UTType.png.identifier ? Self.completePNG(bytes) : Self.completeJPEG(bytes)
        }
        guard complete else { throw NoteError.invalid("图片文件不完整") }
        let swapped = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
        self.data = data
        resource = ImageResource(hash:SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined(),
                                 pixelWidth:swapped ? h:w,pixelHeight:swapped ? w:h)
    }
    private static func completePNG(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var offset = 8, hasPixels = false
        while offset <= bytes.count-12 {
            let size = bytes[offset..<offset+4].reduce(0) { ($0<<8) | Int($1) }
            guard size<=bytes.count-offset-12 else { return false }
            let kind = bytes[offset+4..<offset+8]
            if kind.elementsEqual("IEND".utf8) { return hasPixels && size==0 }
            if kind.elementsEqual("acTL".utf8) { return false }
            if kind.elementsEqual("IDAT".utf8), size>0 { hasPixels = true }
            offset += size+12
        }
        return false
    }

    private static func completeJPEG(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 2, sawScan = false
        while i<bytes.count {
            guard bytes[i]==0xff else { return false }
            while i<bytes.count && bytes[i]==0xff { i += 1 }
            guard i<bytes.count else { return false }
            let marker = bytes[i]
            i += 1
            if marker==0xd9 { return sawScan }
            if marker==0x01 || (0xd0...0xd7).contains(marker) { continue }
            guard i<=bytes.count-2 else { return false }
            let length = Int(bytes[i])*256+Int(bytes[i+1])
            guard length>=2, length<=bytes.count-i else { return false }
            i += length
            if marker==0xda {
                sawScan = true
                // Skip entropy-coded data. FF00 encodes a literal FF byte.
                while i<bytes.count {
                    if bytes[i] != 0xff { i += 1; continue }
                    guard i+1<bytes.count else { return false }
                    let next = bytes[i+1]
                    if next==0 || (0xd0...0xd7).contains(next) { i += 2; continue }
                    if next==0xff { i += 1; continue }
                    break
                }
            }
        }
        return false
    }

    public func decoded(longestSide: Int? = nil) throws -> CGImage {
        let maximum = max(resource.pixelWidth,resource.pixelHeight)
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,
            kCGImageSourceThumbnailMaxPixelSize:min(maximum,max(1,longestSide ?? maximum))]
        guard let src = CGImageSourceCreateWithData(data as CFData,nil),
              let result = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary),
              CGImageSourceGetStatusAtIndex(src,0) == .statusComplete else { throw NoteError.invalid("图片解码失败") }
        return result
    }
    public static func read(_ object: PageImage, url: URL?, longestSide: Int? = nil) throws -> CGImage {
        guard let url else { throw NoteError.invalid("缺少图片原件") }
        let source = try ImageSource(url)
        guard source.resource == object.resource else { throw NoteError.invalid("图片原件哈希或尺寸不符") }
        return try source.decoded(longestSide:longestSide)
    }
    public static func draw(_ images: [PageImage], urls: [String:URL], context: CGContext, density: Double? = nil) throws {
        for object in images {
            let f = object.frame
            let side = density.map { Int(ceil(max(f.width,f.height)*$0)) }
            let bitmap = try read(object,url:urls[object.resource.hash],longestSide:side)
            context.saveGState()
            if let angle = object.rotation {
                context.translateBy(x:f.center.x,y:f.center.y)
                context.rotate(by:angle)
                context.translateBy(x:-f.center.x,y:-f.center.y)
            }
            context.interpolationQuality = .high
            context.translateBy(x:f.x,y:f.y+f.height)
            context.scaleBy(x:1,y:-1)
            context.draw(bitmap,in:CGRect(x:0,y:0,width:f.width,height:f.height))
            context.restoreGState()
        }
    }
}

extension ImageSource {
    public static func fromProvider(_ url: URL) throws -> ImageSource {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var outcome: Result<ImageSource,Error>?, error: NSError?
        NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { file in
            outcome = Result { try ImageSource(file) }
        }
        if let error { throw error }
        guard let outcome else { throw NoteError.invalid("无法读取所选图片") }
        return try outcome.get()
    }
}
