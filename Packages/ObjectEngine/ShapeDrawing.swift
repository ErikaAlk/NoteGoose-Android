import CoreGraphics
import DocumentCore
import InkGeometry

public enum ShapeDrawing {
    public static func path(_ object: PageShape) -> CGPath {
        let a = CGPoint(x:object.start.x,y:object.start.y)
        let b = CGPoint(x:object.end.x,y:object.end.y)
        let rect = CGRect(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(a.x-b.x),height:abs(a.y-b.y))
        let center = object.localBounds.center
        var placement = CGAffineTransform(translationX:center.x,y:center.y)
            .rotated(by:object.rotation ?? 0).translatedBy(x:-center.x,y:-center.y)
        switch object.kind {
        case .rectangle: return CGPath(rect:rect,transform:&placement)
        case .ellipse: return CGPath(ellipseIn:rect,transform:&placement)
        case .line:
            let path = CGMutablePath()
            path.move(to:a)
            path.addLine(to:b)
            return path
        }
    }

    public static func hits(_ object: PageShape, at point: CGPoint, tolerance: CGFloat) -> Bool {
        path(object).copy(strokingWithWidth:object.lineWidth+2*tolerance,lineCap:.round,lineJoin:.round,miterLimit:1).contains(point)
    }

    public static func draw(_ shapes: [PageShape], in context: CGContext) {
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for shape in shapes {
            context.setStrokeColor(shape.color.fillColor)
            context.setLineWidth(shape.lineWidth)
            context.addPath(path(shape))
            context.strokePath()
        }
        context.restoreGState()
    }
}
