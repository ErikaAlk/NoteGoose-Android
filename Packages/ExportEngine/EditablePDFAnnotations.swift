import CoreGraphics
import DocumentCore
import Foundation
import InkGeometry
import PDFKit
import PDFEngine
import TextEngine

#if canImport(UIKit)
import UIKit
private typealias AnnotationColor = UIColor
private typealias AnnotationPath = UIBezierPath
private typealias AnnotationFont = UIFont
#else
import AppKit
private typealias AnnotationColor = NSColor
private typealias AnnotationPath = NSBezierPath
private typealias AnnotationFont = NSFont
#endif

private final class FrozenAnnotation:PDFAnnotation {
    var appearance:((CGContext) -> Void)?
    var pageHeight:CGFloat = 0
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        guard let appearance else { super.draw(with:box,in:context); return }
        context.saveGState()
        context.translateBy(x:0,y:pageHeight)
        context.scaleBy(x:1,y:-1)
        appearance(context)
        context.restoreGState()
    }
}

enum EditablePDFAnnotations {
    struct Page {
        let index:Int
        let height:Double
        let objects:[PageObject]
    }

    static func editableSuffix(_ objects:[PageObject],locked:Set<LayerRef>,mode:EditablePDFContent) -> [PageObject] {
        let suffix = objects.reversed().prefix { object in
            guard object.link == nil,!locked.contains(object.ref) else { return false }
            switch object {
            case .shape(let shape): return shape.rotation == nil
            case .ink(let stroke):
                if stroke.highlightedText != nil { return mode == .objects && stroke.placedContours.allSatisfy { $0.count == 4 } }
                return mode == .objects && stroke.fragmentOf == nil && (stroke.additionalContours ?? []).isEmpty &&
                    stroke.brush.opacity == 1 && stroke.center.count >= 2
            case .text(let text): return mode == .objects && text.rotation == nil && text.supportedLayout
            default: return false
            }
        }
        return suffix.reversed()
    }

    private static func inkAnnotation(_ stroke:Stroke,height:Double) throws -> PDFAnnotation {
        let box = stroke.frozenPath.boundingBoxOfPath
        let bounds = CGRect(x:box.minX,y:height-box.maxY,width:box.width,height:box.height)
        let mark = FrozenAnnotation(bounds:bounds,forType:stroke.highlightedText == nil ? .ink : .highlight,withProperties:nil)
        mark.pageHeight = height
        mark.appearance = { $0.fillInk(stroke) }
        #if canImport(UIKit)
        mark.color = AnnotationColor(cgColor:stroke.frozenColor)
        #else
        guard let color = AnnotationColor(cgColor:stroke.frozenColor) else { throw NoteError.invalid("无法生成墨迹批注颜色") }
        mark.color = color
        #endif
        if let text = stroke.highlightedText {
            mark.contents = text
            mark.quadrilateralPoints = stroke.placedContours.flatMap { ring in
                [0,1,3,2].map { i in
                    let point = CGPoint(x:ring[i].x-bounds.minX,y:height-ring[i].y-bounds.minY)
                    #if canImport(UIKit)
                    return NSValue(cgPoint:point)
                    #else
                    return NSValue(point:point)
                    #endif
                }
            }
            return mark
        }
        let path = AnnotationPath()
        for (index,point) in stroke.placed(stroke.center).enumerated() {
            let local = CGPoint(x:point.x-bounds.minX,y:height-point.y-bounds.minY)
            if index == 0 { path.move(to:local) }
            else {
                #if canImport(UIKit)
                path.addLine(to:local)
                #else
                path.line(to:local)
                #endif
            }
        }
        mark.add(path)
        let border = PDFBorder(); border.lineWidth = stroke.brush.width*(stroke.uniformScale ?? 1)
        mark.border = border
        return mark
    }

    private static func textAnnotation(_ text:TextBox,height:Double) throws -> PDFAnnotation {
        let f = text.frame
        let mark = FrozenAnnotation(bounds:CGRect(x:f.x,y:height-f.maxY,width:f.width,height:f.height),forType:.freeText,withProperties:nil)
        let layout = try TextBoxLayout(text)
        let ink = text.inkColor ?? .graphite
        mark.pageHeight = height
        mark.appearance = { layout.draw(in:$0,frame:f,color:ink) }
        mark.contents = text.text
        mark.color = .clear
        let style = text.styleRuns?.first?.style ?? TextStyle()
        let size = style.pointSize*text.textScale
        guard let font = AnnotationFont(name:style.fontName,size:size) ?? AnnotationFont(name:TextBoxLayout.fontName,size:size) else { throw NoteError.invalid("缺少文字框字体") }
        mark.font = font
        let color = style.color(inheriting:ink)
        mark.fontColor = AnnotationColor(cgColor:color)
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let rgb = color.converted(to:space,intent:.defaultIntent,options:nil)?.components,
              rgb.count == 4 else { throw NoteError.invalid("无法写入文字框颜色") }
        // A leading slash makes PDFKit serialize DA as a name. A color operator first yields a PDF string.
        let da = String(format:"%.6f %.6f %.6f rg /%@ %.6f Tf",locale:Locale(identifier:"en_US_POSIX"),
                        rgb[0],rgb[1],rgb[2],font.fontName,size)
        guard mark.setValue(da,forAnnotationKey:PDFAnnotationKey(rawValue:"/DA")) else { throw NoteError.invalid("无法写入文字框默认外观") }
        if let runs = text.styleRuns {
            let body = text.text as NSString
            var xhtml = "<body xmlns=\"http://www.w3.org/1999/xhtml\"><p>", start = 0
            func escaped(_ value:String) -> String {
                value.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
                    .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
                    .replacingOccurrences(of:"'",with:"&apos;")
            }
            for run in runs {
                let style = run.style
                let rgb = TextStyle.packedColor(style.color(inheriting:ink)) ?? 0x191919ff
                let css = String(format:"font-size:%.4fpt;color:#%06X",locale:Locale(identifier:"en_US_POSIX"),style.pointSize*text.textScale,rgb >> 8)
                    + (style.underline == true ? ";text-decoration:underline" : "")
                let name = escaped(style.fontName.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"'",with:"\\'"))
                let value = escaped(body.substring(with:NSRange(location:start,length:run.length)))
                    .replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n").replacingOccurrences(of:"\n",with:"<br/>")
                xhtml += "<span style=\"font-family:'\(name)';\(css)\">\(value)</span>"
                start += run.length
            }
            xhtml += "</p></body>"
            guard mark.setValue(xhtml,forAnnotationKey:PDFAnnotationKey(rawValue:"/RC")) else { throw NoteError.invalid("无法写入文字框富文本") }
        }
        return mark
    }

    private static func shapeAnnotation(_ shape:PageShape,height:Double) throws -> PDFAnnotation {
        let box = shape.visualBounds
        let bounds = CGRect(x:box.x,y:height-box.maxY,width:box.width,height:box.height)
        let kind:PDFAnnotationSubtype
        switch shape.kind {
        case .line: kind = .line
        case .rectangle: kind = .square
        case .ellipse: kind = .circle
        }
        let annotation = PDFAnnotation(bounds:bounds,forType:kind,withProperties:nil)
        let border = PDFBorder()
        border.style = .solid
        border.lineWidth = shape.lineWidth
        annotation.border = border
        #if canImport(UIKit)
        annotation.color = AnnotationColor(cgColor:shape.color.fillColor)
        #else
        guard let color = AnnotationColor(cgColor:shape.color.fillColor) else { throw NoteError.invalid("无法生成形状批注颜色") }
        annotation.color = color
        #endif
        if shape.kind == .line {
            annotation.startPoint = CGPoint(x:shape.start.x-bounds.minX,y:height-shape.start.y-bounds.minY)
            annotation.endPoint = CGPoint(x:shape.end.x-bounds.minX,y:height-shape.end.y-bounds.minY)
        }
        return annotation
    }

    static func write(_ pages:[Page],in source:URL,to destination:URL) throws {
        guard let doc = PDFDocument(url:source) else { throw NoteError.invalid("无法重开待添加批注的 PDF") }
        for row in pages {
            try Task.checkCancellation()
            guard let page = doc.page(at:row.index) else { throw NoteError.invalid("批注目标页已不存在") }
            for object in row.objects {
                let annotation:PDFAnnotation
                switch object {
                case .ink(let stroke): annotation = try inkAnnotation(stroke,height:row.height)
                case .text(let text): annotation = try textAnnotation(text,height:row.height)
                case .shape(let shape): annotation = try shapeAnnotation(shape,height:row.height)
                default: throw NoteError.invalid("不支持的可编辑批注对象")
                }
                annotation.shouldPrint = true
                guard annotation.setValue(object.ref.id.uuidString,forAnnotationKey:.name) else { throw NoteError.invalid("无法写入批注身份") }
                page.addAnnotation(annotation)
            }
        }
        guard doc.write(to:destination),let check = PDFDocument(url:destination),check.pageCount == doc.pageCount else {
            throw NoteError.invalid("写入可编辑 PDF 批注失败")
        }
        for row in pages {
            let expected = row.objects.map { $0.ref.id.uuidString }
            let identifiers = check.page(at:row.index)?.annotations.compactMap { $0.value(forAnnotationKey:.name) as? String } ?? []
            guard Array(identifiers.suffix(expected.count)) == expected else { throw NoteError.invalid("重开后批注身份或顺序不一致") }
        }
    }
}
