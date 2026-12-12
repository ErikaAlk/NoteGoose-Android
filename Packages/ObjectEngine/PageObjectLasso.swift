import CoreGraphics
import DocumentCore
import InkGeometry

/// All paths use upright page points and the committed layer order.
public struct PageObjectLasso {
    private struct Candidate {
        let ref: LayerRef
        let path: CGPath
        let bounds: CGRect
    }
    private let ink: StrokeLasso
    private let order: [LayerRef:Int]
    private let candidates: [Candidate]
    private let rightmost: [CGFloat]

    public init(_ objects: [PageObject]) {
        order = Dictionary(uniqueKeysWithValues:objects.enumerated().map { ($1.ref,$0) })
        var strokes = [Stroke](), other = [Candidate]()
        for object in objects {
            if case .ink(let stroke) = object { strokes.append(stroke); continue }
            let path = Self.selectionPath(object)
            other.append(Candidate(ref:object.ref,path:path,bounds:path.boundingBoxOfPath))
        }
        ink = StrokeLasso(strokes)
        candidates = other.sorted { $0.bounds.minX < $1.bounds.minX }
        var right = -CGFloat.infinity
        rightmost = candidates.map { right = max(right,$0.bounds.maxX); return right }
    }

    public static func selectionPath(_ object: PageObject) -> CGPath {
        switch object {
        case .ink(let stroke): return stroke.frozenPath
        case .shape(let shape): return ShapeDrawing.path(shape).copy(strokingWithWidth:shape.lineWidth,lineCap:.round,lineJoin:.round,miterLimit:1)
        case .text(let box): return boxPath(box.frame,angle:box.rotation)
        case .image(let image): return boxPath(image.frame,angle:image.rotation)
        }
    }

    private static func boxPath(_ f:PageBox,angle:Double?) -> CGPath {
        let p = f.center
        var transform = CGAffineTransform(translationX:p.x,y:p.y).rotated(by:angle ?? 0).translatedBy(x:-p.x,y:-p.y)
        return CGPath(rect:CGRect(x:f.x,y:f.y,width:f.width,height:f.height),transform:&transform)
    }

    public func select(in polygon: [Point]) -> [LayerRef] {
        guard polygon.count >= 3, polygon.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              let start = polygon.first, let next = polygon.first(where:{ $0 != start }),
              polygon.contains(where:{ (next.x-start.x)*($0.y-start.y) != (next.y-start.y)*($0.x-start.x) }) else { return [] }
        var matches = ink.select(in:polygon).map { LayerRef(.ink,$0) }
        let loop = CGMutablePath()
        loop.addLines(between:polygon.map { CGPoint(x:$0.x,y:$0.y) })
        loop.closeSubpath()
        let bounds = loop.boundingBoxOfPath
        let filled = loop.normalized(using:.evenOdd)
        var lo = 0, hi = candidates.count
        while lo < hi {
            let mid = (lo+hi)/2
            if rightmost[mid] < bounds.minX { lo = mid+1 } else { hi = mid }
        }
        for candidate in candidates[lo...] {
            if candidate.bounds.minX > bounds.maxX { break }
            if candidate.bounds.intersects(bounds), candidate.path.intersects(filled) { matches.append(candidate.ref) }
        }
        return matches.sorted { order[$0]! < order[$1]! }
    }
}
