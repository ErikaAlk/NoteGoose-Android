import CoreGraphics
import DocumentCore
import Foundation
import PDFEngine
import Persistence
import Vision

/// Reads one immutable source page at a time. All stored rectangles use original PDF coordinates.
public actor ScanTextReader {
    private let asset: @Sendable (String) -> URL
    private let native: SourceTextReader
    private var cached: (String,CGPDFDocument)?

    public init(asset:@escaping @Sendable (String)->URL) {
        self.asset = asset
        native = SourceTextReader(asset:asset)
    }

    public func prepare(_ index:PDFTextIndex,progress:@Sendable (Int,Int) async -> Void = { _,_ in }) async throws {
        _ = try await index.buildContent(nativeFirst:{ try await self.nativeContent(hash:$0,index:$1) },
            extract:{ try await self.content(hash:$0,index:$1) },progress:progress)
    }

    public func nativeContent(hash:String,index:Int) async throws -> IndexedPageText? {
        let text = try await native.text(hash:hash,index:index)
        if Self.hasTextLayer(text) { return IndexedPageText(text) }
        let page = try sourcePage(hash,index)
        return Self.needsRecognition(page,text:text) ? nil : IndexedPageText(text)
    }

    private static func hasTextLayer(_ text:String) -> Bool {
        text.lazy.filter { !$0.isWhitespace }.prefix(24).count == 24
    }

    public func content(hash:String,index:Int) async throws -> IndexedPageText {
        let original = try await native.text(hash:hash,index:index)
        guard !Self.hasTextLayer(original) else { return IndexedPageText(original) }
        try Task.checkCancellation()
        let page = try sourcePage(hash,index)
        guard Self.needsRecognition(page,text:original) else { return IndexedPageText(original) }
        let mapping = try PDFSource.mapping(page)
        let image = try Self.raster(page,mapping:mapping)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.revision = VNRecognizeTextRequestRevision3
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["zh-Hans","en-US"].filter(supported.contains)
        guard languages.count == 2 else { throw NoteError.invalid("这台设备未提供所需的中英文文字识别语言") }
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage:image,orientation:.up).perform([request])
            try Task.checkCancellation()
            var result = original, offset = original.utf16.count
            var regions = [SearchTextRegion]()
            for item in request.results ?? [] {
                guard let candidate = item.topCandidates(1).first else { continue }
                let line = candidate.string
                guard !line.isEmpty, !original.localizedCaseInsensitiveContains(line) else { continue }
                if !result.isEmpty { result.append("\n"); offset += 1 }
                // Accurate recognition often returns common word rectangles for adjacent characters.
                // Coalesce those rectangles while retaining UTF-16 offsets for Chinese and mixed text.
                var partStart = 0, last:PageBox?, local = 0
                for index in line.indices {
                    let next = line.index(after:index), character = line[index..<next]
                    let rect = try candidate.boundingBox(for:index..<next)?.boundingBox ?? item.boundingBox
                    let source = Self.sourceBox(rect,in:mapping)
                    if let last, last != source {
                        regions.append(SearchTextRegion(start:offset+partStart,length:local-partStart,source:last))
                        partStart = local
                    }
                    last = source
                    local += character.utf16.count
                }
                if let last { regions.append(SearchTextRegion(start:offset+partStart,length:local-partStart,source:last)) }
                result += line; offset += local
            }
            return IndexedPageText(result,regions:regions)
        } onCancel: { request.cancel() }
    }

    private func sourcePage(_ hash:String,_ index:Int) throws -> CGPDFPage {
        if cached?.0 != hash { cached = (hash,try PDFSource.open(asset(hash))) }
        guard let pdf = cached?.1, pdf.allowsCopying, let page = pdf.page(at:index+1) else {
            throw NoteError.invalid("源页不可读取或禁止提取文字")
        }
        return page
    }

    /// Inspect PDF drawing operators without allocating or drawing a page bitmap.
    private static func needsRecognition(_ page:CGPDFPage,text:String) -> Bool {
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let probe = ArtworkProbe()
        return probe.inspect(stream,includeVector:text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
    }

    private static func raster(_ page:CGPDFPage,mapping:PageMapping) throws -> CGImage {
        let scale = min(3,2600/max(mapping.width,mapping.height))
        let width = max(1,Int(ceil(mapping.width*scale))), height = max(1,Int(ceil(mapping.height*scale)))
        guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {
            throw NoteError.invalid("无法分配扫描页识别缓冲")
        }
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:width,height:height))
        ctx.translateBy(x:0,y:CGFloat(height))
        ctx.scaleBy(x:Double(width)/mapping.width,y: -Double(height)/mapping.height)
        PDFSource.draw(page,mapping:mapping,in:ctx)
        guard let image = ctx.makeImage() else { throw NoteError.invalid("扫描页渲染失败") }
        return image
    }

    private static func sourceBox(_ box:CGRect,in mapping:PageMapping) -> PageBox {
        let a = mapping.source(Point(box.minX*mapping.width,(1-box.maxY)*mapping.height))
        let b = mapping.source(Point(box.maxX*mapping.width,(1-box.minY)*mapping.height))
        return PageBox(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
    }
}


private final class ArtworkProbe {
    private var found = false
    private var depth = 0
    private var includeVector = false

    func inspect(_ stream:CGPDFContentStreamRef,includeVector:Bool) -> Bool {
        if depth >= 32 { return true }
        self.includeVector = includeVector
        depth += 1
        let table = CGPDFOperatorTableCreate()!
        defer { depth -= 1; CGPDFOperatorTableRelease(table) }
        let painted:CGPDFOperatorCallback = { _,ptr in
            if let ptr { Unmanaged<ArtworkProbe>.fromOpaque(ptr).takeUnretainedValue().found = true }
        }
        CGPDFOperatorTableSetCallback(table,"BI",painted)
        if includeVector {
            for op in ["f","F","f*","S","s","B","B*","b","b*","sh","Tj","TJ","'","\""] {
                CGPDFOperatorTableSetCallback(table,op,painted)
            }
        }
        CGPDFOperatorTableSetCallback(table,"Do") { scanner,ptr in
            guard let ptr else { return }
            let probe = Unmanaged<ArtworkProbe>.fromOpaque(ptr).takeUnretainedValue()
            guard !probe.found else { return }
            var name:UnsafePointer<CChar>?, objectStream:CGPDFStreamRef?
            let parent = CGPDFScannerGetContentStream(scanner)
            guard CGPDFScannerPopName(scanner,&name),let name,
                  let object = CGPDFContentStreamGetResource(parent,"XObject",name),
                  CGPDFObjectGetValue(object,.stream,&objectStream),let objectStream,
                  let dictionary = CGPDFStreamGetDictionary(objectStream) else { probe.found = true; return }
            var subtype:UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary,"Subtype",&subtype),let subtype else { probe.found = true; return }
            switch String(cString:subtype) {
            case "Image": probe.found = true
            case "Form":
                var resources:CGPDFDictionaryRef?
                CGPDFDictionaryGetDictionary(dictionary,"Resources",&resources)
                // Older forms may rely on enclosing resources. An unresolved drawing is an OCR candidate.
                let child = CGPDFContentStreamCreateWithStream(objectStream,resources ?? dictionary,parent)
                defer { CGPDFContentStreamRelease(child) }
                probe.found = probe.inspect(child,includeVector:probe.includeVector)
            default: break
            }
        }
        let scanner = CGPDFScannerCreate(stream,table,Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        return !CGPDFScannerScan(scanner) || found
    }
}
