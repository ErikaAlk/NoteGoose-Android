#if canImport(UIKit)
import DocumentCore
import UIKit

/// A page-space editing overlay. Only the projected line enters the object store.
@MainActor
final class RulerGuide {
    let body = CAShapeLayer()
    private let marks = CAShapeLayer()
    private(set) var anchor: Point?
    private(set) var ruler: PageRuler?
    private var thickness: CGFloat = 24

    init() {
        body.fillColor = UIColor.systemTeal.withAlphaComponent(0.17).cgColor
        marks.strokeColor = UIColor.systemTeal.cgColor
        marks.fillColor = nil
        body.addSublayer(marks)
    }

    func place(_ point: Point?) { anchor = point }

    func refresh(in bounds: CGRect, degrees: Double?, density: CGFloat, screenScale: CGFloat) {
        ruler = degrees.flatMap { PageRuler(origin:anchor ?? Point(bounds.midX,bounds.midY),degrees:$0,
            width:bounds.width,height:bounds.height) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        body.isHidden = ruler == nil
        guard let ruler else { return }
        let pagePerScreenPoint = screenScale/max(0.01,density)
        thickness = min(38*pagePerScreenPoint,bounds.height/4)
        let normal = CGVector(dx:-ruler.direction.y,dy:ruler.direction.x)
        func at(_ distance: Double,_ offset: CGFloat) -> CGPoint {
            let p = ruler.point(at:distance)
            return CGPoint(x:p.x + normal.dx*offset,y:p.y + normal.dy*offset)
        }
        let lo = ruler.limits.lowerBound, hi = ruler.limits.upperBound
        let outline = CGMutablePath()
        outline.move(to:at(lo,0)); outline.addLine(to:at(hi,0))
        outline.addLine(to:at(hi,thickness)); outline.addLine(to:at(lo,thickness)); outline.closeSubpath()
        body.path = outline
        let ticks = CGMutablePath()
        ticks.move(to:at(lo,0)); ticks.addLine(to:at(hi,0))
        let mm = PageRuler.pointsPerMillimetre
        // At far zoom skip subdivisions closer than three screen points.
        let step = max(1,Int(ceil(3*pagePerScreenPoint/mm)))
        let first = Int(ceil(lo/(mm*Double(step))))*step, last = Int(floor(hi/mm))
        for tick in stride(from:first,through:last,by:step) {
            let distance = Double(tick)*mm
            ticks.move(to:at(distance,0))
            ticks.addLine(to:at(distance,thickness*(tick % 10 == 0 ? 0.65 : tick % 5 == 0 ? 0.43 : 0.23)))
        }
        marks.path = ticks
        marks.lineWidth = pagePerScreenPoint
        marks.contentsScale = density
        body.contentsScale = density
    }

    func touchesBody(_ contact: CGPoint) -> Bool {
        guard let ruler else { return false }
        let normalDistance = (contact.y-ruler.origin.y)*ruler.direction.x - (contact.x-ruler.origin.x)*ruler.direction.y
        return normalDistance > thickness*0.28 && normalDistance <= thickness && body.path?.contains(contact) == true
    }
}
#endif
