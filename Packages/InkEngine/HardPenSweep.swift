import DocumentCore
import Foundation
import InkModel

/// Sweep the same convex nib between consecutive modeled contacts. The two
/// chains follow common supporting vertices, not an averaged corner normal.
enum HardPenSweep {
    private static let sides = 32
    private static let step = 2 * Double.pi / Double(sides)
    private static let apothem = cos(step/2)
    private static let circle = (0..<sides).map { Point(cos(Double($0)*step),sin(Double($0)*step)) }

    static func outline(_ knots: [InkKnot], brush: Brush) -> [Point] {
        let c = cos(brush.angle), s = sin(brush.angle)
        let nib = circle.map { Point(c*$0.x-s*brush.aspect*$0.y,s*$0.x+c*brush.aspect*$0.y) }
        func vertex(_ k: InkKnot, _ i: Int) -> Point {
            let v = nib[(i % sides + sides) % sides]
            return Point(k.x+k.radius*v.x,k.y+k.radius*v.y)
        }
        func arc(_ k: InkKnot, from a: Int, to b: Int, into path: inout [Point]) {
            for i in stride(from:a,through:b,by:a <= b ? 1 : -1) { path.append(vertex(k,i)) }
        }

        let first = knots[0]
        var a = first, heading = 0.0
        var left = [Point](), right = [Point]()
        var startLeft = 0, startRight = 0, previousLeft = 0, previousRight = 0
        for b in knots.dropFirst() {
            let dx = b.x-a.x, dy = b.y-a.y
            if dx == 0 && dy == 0 && a.radius == b.radius { continue }
            let x = c*dx+s*dy, y = (-s*dx+c*dy)/brush.aspect
            let distance = hypot(x,y)
            let direction = distance == 0 ? heading : atan2(y,x)
            heading = direction + (2 * .pi) * ((heading-direction)/(2 * .pi)).rounded()
            // In nib space the common support plane satisfies
            // dot(travel,normal) = (rA-rB)*apothem. If one tip contains
            // the other both tangents coincide; its exposed cap is a full turn.
            let slope = distance == 0 ? (a.radius > b.radius ? 1.0 : -1.0) : (a.radius-b.radius)*apothem/distance
            let spread = acos(max(-1,min(1,slope)))
            let l = Int(floor((heading+spread)/step+0.5)), r = Int(floor((heading-spread)/step+0.5))
            if left.isEmpty {
                startLeft = l; startRight = r
                left.append(vertex(a,l)); right.append(vertex(a,r))
            } else {
                // These directed arcs cancel exactly one shared tip from the
                // two adjacent swept hulls. Nonzero fill keeps every overlap;
                // clockwise and counterclockwise travel leave the same ink.
                arc(a,from:previousLeft,to:l,into:&left)
                arc(a,from:previousRight,to:r,into:&right)
            }
            previousLeft = l; previousRight = r; a = b
        }
        guard !left.isEmpty else { return (0..<sides).map { vertex(first,$0) } }
        arc(a,from:previousLeft,to:previousRight,into:&left)
        left.append(contentsOf:right.reversed())
        arc(first,from:startRight,to:startLeft-sides,into:&left)
        return left
    }
}
