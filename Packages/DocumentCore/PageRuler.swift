import Foundation

/// An infinite straightedge clipped to the upright page and inset by half the ink width.
public struct PageRuler {
    public static let pointsPerMillimetre = 72.0/25.4
    public let origin, direction: Point
    public let limits: ClosedRange<Double>
    private let inset, width, height: Double

    public init?(origin: Point, degrees: Double, width: Double, height: Double, lineWidth: Double = 2) {
        let inset = lineWidth/2
        guard [origin.x,origin.y,degrees,width,height,lineWidth].allSatisfy(\.isFinite),
              lineWidth > 0, width > lineWidth, height > lineWidth else { return nil }
        self.inset = inset; self.width = width; self.height = height
        let anchor = Point(min(max(inset,origin.x),width-inset),min(max(inset,origin.y),height-inset))
        let radians = degrees.truncatingRemainder(dividingBy:360) * .pi/180
        let x = cos(radians), y = sin(radians)
        let axis = Point(abs(x)<1e-12 ? 0 : x,abs(y)<1e-12 ? 0 : y)
        self.origin = anchor; direction = axis
        var lo = -Double.infinity, hi = Double.infinity
        for (pos,unit,end) in [(anchor.x,axis.x,width),(anchor.y,axis.y,height)] where unit != 0 {
            let a = (inset-pos)/unit, b = (end-inset-pos)/unit
            lo = max(lo,min(a,b)); hi = min(hi,max(a,b))
        }
        limits = lo...hi
    }

    public func point(at distance: Double) -> Point {
        let d = min(max(limits.lowerBound,distance),limits.upperBound)
        return Point(min(max(inset,origin.x+direction.x*d),width-inset),
                     min(max(inset,origin.y+direction.y*d),height-inset))
    }

    public func project(_ point: Point) -> Point {
        self.point(at:(point.x-origin.x)*direction.x + (point.y-origin.y)*direction.y)
    }
}
