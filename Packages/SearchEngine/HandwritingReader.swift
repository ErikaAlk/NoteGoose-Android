import CoreGraphics
import DocumentCore
import Foundation
import InkGeometry
import Vision

public struct HandwritingLine: Codable, Sendable {
    public let text: String
    public let confidence: Float
    public struct Reading: Codable, Sendable {
        public let text: String
        public let confidence: Float
    }
    public let alternate: Reading?
    public let box: PageBox
    public init(text:String,confidence:Float,box:PageBox,alternate:Reading? = nil) {
        self.alternate = alternate
        self.text = text
        self.confidence = confidence
        self.box = box
    }
}

/// Vision detects lines on the ink layer alone. The transform is directly between
/// bitmap pixels and the editor's top-left page coordinates, including moved strokes.
public actor HandwritingReader {
    public init() {}

    public func lines(in strokes:[Stroke], mapping:PageMapping) async throws -> [HandwritingLine] {
        let page = CGRect(x:0,y:0,width:mapping.width,height:mapping.height)
        var bounds = CGRect.null
        var paths = [CGPath]()
        for stroke in strokes where stroke.brush.kind != .highlighter {
            try Task.checkCancellation()
            let path = stroke.frozenPath
            let clipped = path.boundingBoxOfPath.intersection(page)
            guard !clipped.isNull, !clipped.isEmpty else { continue }
            bounds = bounds.union(clipped)
            paths.append(path)
        }
        guard !paths.isEmpty else { return [] }
        let margin = min(bounds.height,bounds.width) * 0.05
        let crop = bounds.insetBy(dx:-margin,dy:-margin).intersection(page)
        // Bound the bitmap while retaining fine handwriting on ordinary PDF pages.
        let scale = min(4,3072/max(crop.width,crop.height))
        let width = max(1,Int(ceil(crop.width*scale))), height = max(1,Int(ceil(crop.height*scale)))
        guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {
            throw NoteError.invalid("无法为手写识别生成图像")
        }
        ctx.setFillColor(gray:1,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:width,height:height))
        let sx = Double(width)/crop.width, sy = Double(height)/crop.height
        ctx.translateBy(x:0,y:CGFloat(height))
        ctx.scaleBy(x:sx,y:-sy)
        ctx.translateBy(x:-crop.minX,y:-crop.minY)
        ctx.setFillColor(gray:0,alpha:1)
        for path in paths {
            try Task.checkCancellation()
            ctx.addPath(path)
            ctx.drawPath(using:.fill)
        }
        guard let image = ctx.makeImage() else { throw NoteError.invalid("无法读取手写识别图像") }
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0
        let languages = ["zh-Hans","en-US"]
        guard Set(languages).isSubset(of:try request.supportedRecognitionLanguages()) else {
            throw NoteError.invalid("设备缺少手写检索使用的中英文识别语言")
        }
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage:image,orientation:.up).perform([request])
            try Task.checkCancellation()
            var lines = [HandwritingLine]()
            for result in request.results ?? [] {
                guard let candidate = result.topCandidates(1).first, !candidate.string.isEmpty else { continue }
                let r = result.boundingBox
                var alternate: HandwritingLine.Reading?
                if Self.latinLine(candidate.string) {
                    let words = try await recognizeEnglishLine(region:r,image:image)
                    if let words, words.string.caseInsensitiveCompare(candidate.string) != .orderedSame {
                        alternate = .init(text:words.string,confidence:words.confidence)
                    }
                }
                lines.append(HandwritingLine(text:candidate.string,confidence:candidate.confidence,
                                       box:PageBox(x:crop.minX+r.minX*crop.width,y:crop.minY+(1-r.maxY)*crop.height,
                                                   width:r.width*crop.width,height:r.height*crop.height),alternate:alternate))
            }
            return lines
        } onCancel: { request.cancel() }
    }
    private static func latinLine(_ text:String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        return !letters.isEmpty && letters.allSatisfy { $0.isASCII }
    }

    /// Chinese-first and English-only recognizers can disagree on the same Latin letter shapes.
    /// Re-read just the candidate line with its margin; keep both readings tied to the same ink.
    private func recognizeEnglishLine(region:CGRect,image:CGImage) async throws -> VNRecognizedText? {
        try Task.checkCancellation()
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let pixels = CGRect(x:region.minX*width,y:(1-region.maxY)*height,width:region.width*width,height:region.height*height)
        let margin = pixels.height/4
        let crop = pixels.insetBy(dx:-margin,dy:-margin).integral.intersection(CGRect(x:0,y:0,width:width,height:height))
        guard let line = image.cropping(to:crop) else { return nil }
        let scale = min(96/CGFloat(line.height),2600/CGFloat(line.width))
        let w = max(1,Int(ceil(CGFloat(line.width)*scale))), h = max(1,Int(ceil(CGFloat(line.height)*scale)))
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else {
            throw NoteError.invalid("无法读取英文手写行")
        }
        ctx.interpolationQuality = .high
        ctx.draw(line,in:CGRect(x:0,y:0,width:w,height:h))
        guard let small = ctx.makeImage() else { throw NoteError.invalid("英文识别图像生成失败") }
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = true
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage:small,orientation:.up).perform([request])
        } onCancel: { request.cancel() }
        try Task.checkCancellation()
        let best = request.results?.compactMap { $0.topCandidates(1).first }
        guard best?.count == 1,let candidate = best?.first,Self.latinLine(candidate.string) else { return nil }
        return candidate
    }

}
