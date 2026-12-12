import CoreGraphics
import DocumentCore

/// Path coordinates are upright PDF points. Labels and preset IDs are persisted independently.
public enum PaperRuling {
    public static let color = CGColor(gray: 0.76, alpha: 1)
    public static func lineWidth(for page:NotePage) -> CGFloat { page.paper?.lineWidth ?? 0.5 }

    public static func path(for page: NotePage) -> CGPath? {
        guard let paper = page.paper, paper != .blank else { return nil }
        let bounds = page.physicalMapping.canonical(page.mapping.crop)
        let spacing = Double(paper.spacing)
        let lines = CGMutablePath()
        let firstRow = (floor(bounds.y/spacing)+1)*spacing
        for y in stride(from:firstRow,to:bounds.maxY,by:spacing) {
            lines.move(to: CGPoint(x:bounds.x,y:y))
            lines.addLine(to: CGPoint(x:bounds.maxX,y:y))
        }
        if paper.kind == .grid {
            let firstColumn = (floor(bounds.x/spacing)+1)*spacing
            for x in stride(from:firstColumn,to:bounds.maxX,by:spacing) {
                lines.move(to: CGPoint(x:x,y:bounds.y))
                lines.addLine(to: CGPoint(x:x,y:bounds.maxY))
            }
        }
        if let native = page.originalMapping {
            func mapped(_ x: Double,_ y: Double) -> Point { page.mapping.canonical(native.source(Point(x,y))) }
            let o = mapped(0,0), x = mapped(1,0), y = mapped(0,1)
            var transform = CGAffineTransform(a:x.x-o.x,b:x.y-o.y,c:y.x-o.x,d:y.y-o.y,tx:o.x,ty:o.y)
            return lines.copy(using:&transform)
        }
        return lines
    }

    public static func draw(_ page: NotePage, in context: CGContext) {
        guard let path = path(for: page) else { return }
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth(for:page))
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }
}
