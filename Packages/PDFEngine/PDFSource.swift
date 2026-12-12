import InkGeometry
import CoreGraphics
import DocumentCore
import Foundation
import PDFKit

/// Confined to the tile actor, thumbnail actor or one export job.
public struct SourceAnnotationAppearances {
    private static let types:Set<String> = ["Square","Circle","Line","Ink","FreeText"]
    private var source:(URL,PDFDocument)?
    public init() {}
    public mutating func draw(_ page:CGPDFPage,at url:URL,mapping:PageMapping,in context:CGContext,printing:Bool = false) throws {
        var array:CGPDFArrayRef?
        guard let dict = page.dictionary,CGPDFDictionaryGetArray(dict,"Annots",&array),let array,
              (0..<CGPDFArrayGetCount(array)).contains(where:{ index in
                  var item:CGPDFDictionaryRef?,name:UnsafePointer<CChar>?
                  guard CGPDFArrayGetDictionary(array,index,&item),let item,CGPDFDictionaryGetName(item,"Subtype",&name),let name else { return false }
                  return Self.types.contains(String(cString:name))
              }) else { PDFSource.draw(page,mapping:mapping,in:context); return }
        if source?.0 != url { source = (url,try PDFProtection.semanticDocument(url)) }
        guard let semantic = source?.1.page(at:page.pageNumber-1) else { throw NoteError.invalid("无法读取含批注的 PDF 原页") }
        let annotations = semantic.annotations.filter { annotation in
            Self.types.contains(annotation.type ?? "") && (printing ? annotation.shouldPrint : annotation.shouldDisplay)
        }
        PDFSource.draw(page,mapping:mapping,in:context,shapes:annotations)
    }
}

@available(*,deprecated,renamed:"SourceAnnotationAppearances")
public typealias SourceShapeAppearances = SourceAnnotationAppearances

public enum PDFSource {
    public static func open(_ url: URL) throws -> CGPDFDocument {
        guard let pdf = CGPDFDocument(url as CFURL) else {
            throw NoteError.invalid("文件损坏或缺少可读取的 PDF 页")
        }
        try PDFProtection.unlock(pdf,at:url)
        guard pdf.numberOfPages > 0 else { throw NoteError.invalid("PDF 没有可读取的页面") }
        return pdf
    }
    public static func mapping(_ page: CGPDFPage) throws -> PageMapping {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        return try PageMapping(crop: PageBox(x: box.minX, y: box.minY, width: box.width, height: box.height),
                               rotation: Int(page.rotationAngle))
    }
    public static func pages(_ url: URL) throws -> [NotePage] {
        let pdf = try open(url)
        return try (1...pdf.numberOfPages).map { index in
            guard let page = pdf.page(at: index) else { throw NoteError.invalid(String(localized: "无法解析第 \(index) 页")) }
            var annotations: CGPDFArrayRef?
            let annotated = page.dictionary.map { CGPDFDictionaryGetArray($0, "Annots", &annotations) } == true
                && annotations.map { CGPDFArrayGetCount($0) > 0 } == true
            return NotePage(mapping: try mapping(page), sourceIndex: index - 1, hasSourceAnnotations: annotated)
        }
    }
    /// Caller has a top-left, y-down canonical CTM.
    public static func draw(_ page: CGPDFPage, mapping: PageMapping, in context: CGContext, shapes:[PDFAnnotation] = []) {
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: mapping.width, height: mapping.height))
        let origin = mapping.canonical(Point(0, 0)), x = mapping.canonical(Point(1, 0)), y = mapping.canonical(Point(0, 1))
        context.concatenate(CGAffineTransform(a: x.x-origin.x, b: x.y-origin.y, c: y.x-origin.x,
                                               d: y.y-origin.y, tx: origin.x, ty: origin.y))
        context.clip(to:page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox)))
        context.drawPDFPage(page)
        for shape in shapes {
            context.saveGState()
            // The Quartz context already maps PDF page space into notebook coordinates.
            // PDFKit also applies the selected box transform, including /Rotate.
            if let source = shape.page {
                context.concatenate(source.transform(for:.mediaBox).inverted())
            }
            shape.draw(with:.mediaBox,in:context)
            context.restoreGState()
        }
        context.restoreGState()
    }
}

public extension CGContext {
    func fillInk(_ stroke: Stroke) {
        saveGState()
        defer { restoreGState() }
        if stroke.brush.kind == .highlighter { setBlendMode(.multiply) }
        setFillColor(stroke.frozenColor)
        beginPath(); addPath(stroke.frozenPath); fillPath()
    }
}
