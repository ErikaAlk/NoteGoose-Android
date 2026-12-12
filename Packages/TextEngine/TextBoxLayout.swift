import CoreText
import InkGeometry
import DocumentCore
import Foundation

public extension TextStyle {
    static func packedColor(_ color:CGColor) -> UInt32? {
        guard let space = CGColorSpace(name:CGColorSpace.sRGB),
              let c = color.converted(to:space,intent:.defaultIntent,options:nil)?.components,c.count == 4 else { return nil }
        return c.reduce(UInt32(0)) { ($0 << 8) | UInt32((min(1,max(0,$1))*255).rounded()) }
    }
    func color(inheriting ink:InkColor) -> CGColor {
        guard let rgba else { return ink.fillColor }
        return CGColor(srgbRed:CGFloat(rgba >> 24)/255,green:CGFloat((rgba >> 16) & 255)/255,
                       blue:CGFloat((rgba >> 8) & 255)/255,alpha:CGFloat(rgba & 255)/255)
    }
}

public struct TextBoxLayout {
    public static let fontName = TextStyle().fontName
    public static let fontSize:CGFloat = TextStyle().pointSize
    private let scale: Double
    private let lines: [(line:CTLine, baseline:CGFloat)]
    public let height: Double
    public let substitutedFont: Bool

    public init(_ box:TextBox) throws {
        try self.init(text:box.text,width:box.frame.width,originalWidth:box.originalLayoutWidth,runs:box.styleRuns,natural:box.layoutVersion == 4)
    }

    public init(text: String, width: Double, originalWidth: Double? = nil, runs:[TextStyleRun]? = nil, natural:Bool = false) throws {
        scale = originalWidth.map { width/$0 } ?? 1
        let width = originalWidth ?? width
        guard scale.isFinite, scale > 0 else { throw NoteError.invalid("文字框比例无效") }
        guard width.isFinite, width > 8, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw NoteError.invalid("请输入文字，并保留足够的排版宽度")
        }
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let fromContext = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        let body = text as NSString
        let attributed = NSMutableAttributedString(string:text)
        var substituted = false
        if let runs, !TextStyleRun.validate(runs,for:text) { throw NoteError.invalid("文字格式区段无效") }
        var offset = 0
        for run in runs ?? [TextStyleRun(length:body.length,style:TextStyle())] {
            let style = run.style
            var font = CTFontCreateWithName(style.fontName as CFString,style.pointSize,nil)
            if (CTFontCopyPostScriptName(font) as String) != style.fontName {
                font = CTFontCreateWithName(Self.fontName as CFString,style.pointSize,nil)
                substituted = true
            }
            var attributes:[NSAttributedString.Key:Any] = [fontKey:font]
            if style.underline == true { attributes[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] = CTUnderlineStyle.single.rawValue }
            if style.rgba == nil { attributes[fromContext] = true }
            else { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = style.color(inheriting:.graphite) }
            attributed.setAttributes(attributes,range:NSRange(location:offset,length:run.length))
            offset += run.length
        }
        substitutedFont = runs != nil && substituted
        var result = [(CTLine,CGFloat)](), top:CGFloat = 4
        for range in Self.paragraphRanges(in:body) {
            let string = attributed.attributedSubstring(from:range)
            let setter = CTTypesetterCreateWithAttributedString(string)
            let sample = range.length == 0 ? NSRange(location:min(range.location,body.length-1),length:1) : range
            var size = Self.fontSize
            if !natural, runs != nil {
                size = 0
                attributed.enumerateAttribute(fontKey,in:sample) { value,_,_ in
                    if let value { size = max(size,CTFontGetSize(value as! CTFont)) }
                }
            }
            let ratio = runs == nil ? 1 : size/Self.fontSize
            func append(_ line:CTLine) {
                if natural {
                    var ascent:CGFloat = 0, descent:CGFloat = 0, leading:CGFloat = 0
                    _ = CTLineGetTypographicBounds(line,&ascent,&descent,&leading)
                    if ascent+descent == 0 {
                        let font = attributed.attribute(fontKey,at:sample.location,effectiveRange:nil) as! CTFont
                        ascent = CTFontGetAscent(font); descent = CTFontGetDescent(font); leading = CTFontGetLeading(font)
                    }
                    result.append((line,top+ascent))
                    top += ascent+descent+max(0,leading)
                } else {
                    result.append((line,top+20*ratio)); top += 26*ratio
                }
            }
            if string.length == 0 { append(CTLineCreateWithAttributedString(string)) }
            var start = 0
            while start < string.length {
                let count = CTTypesetterSuggestLineBreak(setter,start,width-8)
                guard count > 0 else { throw NoteError.invalid("文字框过窄") }
                append(CTTypesetterCreateLine(setter,CFRange(location:start,length:count)))
                start += count
            }
        }
        lines = result
        height = (top+4)*scale
    }

    public static func paragraphRanges(in body:NSString) -> [NSRange] {
        var result = [NSRange](), start = 0
        let separators = CharacterSet(charactersIn:"\r\n")
        while true {
            let mark = body.rangeOfCharacter(from:separators,options:[],range:NSRange(location:start,length:body.length-start))
            let end = mark.location == NSNotFound ? body.length : mark.location
            result.append(NSRange(location:start,length:end-start))
            guard end < body.length else { return result }
            start = end+1
            if body.character(at:end) == 13, start < body.length, body.character(at:start) == 10 { start += 1 }
        }
    }

    public func draw(in context: CGContext, frame: PageBox, color: InkColor = .graphite, rotation: Double? = nil) {
        context.saveGState()
        defer { context.restoreGState() }
        if let rotation {
            context.translateBy(x:frame.center.x,y:frame.center.y)
            context.rotate(by:rotation)
            context.translateBy(x:-frame.center.x,y:-frame.center.y)
        }
        context.translateBy(x:frame.x,y:frame.y)
        context.clip(to:CGRect(x:0,y:0,width:frame.width,height:frame.height))
        context.scaleBy(x:scale,y:-scale)
        context.textMatrix = .identity
        context.setFillColor(color.fillColor)
        for row in lines {
            context.textPosition = CGPoint(x:4,y:-row.baseline)
            CTLineDraw(row.line,context)
        }
    }

    public static func draw(_ boxes: [TextBox], in context: CGContext) throws {
        for box in boxes {
            try TextBoxLayout(box).draw(in:context,frame:box.frame,color:box.inkColor ?? .graphite,rotation:box.rotation)
        }
    }
}
