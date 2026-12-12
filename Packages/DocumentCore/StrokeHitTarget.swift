import Foundation

/// Geometry of the nonzero-winding fill used for committed ink and vector export.
public struct StrokeHitTarget: Sendable {
    public let id: UUID
    public static let eraserRadius = 6.0
    let contours: [[Point]]
    let outline: [Point]
    let minX, minY, maxX, maxY: Double

    public init(_ stroke: Stroke) {
        id = stroke.id
        contours = stroke.placedContours
        outline = contours.first ?? []
        var left = Double.infinity, top = Double.infinity
        var right = -Double.infinity, bottom = -Double.infinity
        for point in contours.joined() {
            left = min(left, point.x); top = min(top, point.y)
            right = max(right, point.x); bottom = max(bottom, point.y)
        }
        (minX, minY, maxX, maxY) = (left, top, right, bottom)
    }

    public func hits(from start: Point, to end: Point, radius: Double = Self.eraserRadius) -> Bool {
        guard outline.count >= 3, radius.isFinite, radius >= 0,
              max(start.x, end.x) + radius >= minX, min(start.x, end.x) - radius <= maxX,
              max(start.y, end.y) + radius >= minY, min(start.y, end.y) - radius <= maxY else { return false }
        let limit = radius * radius
        var winding = 0
        for ring in contours {
            guard var a = ring.last else { continue }
            for b in ring {
                let s = Self.cross(a, b, start), t = Self.cross(a, b, end)
                if (s < 0 && t > 0) || (s > 0 && t < 0) {
                    let u = Self.cross(start, end, a), v = Self.cross(start, end, b)
                    if (u <= 0 && v >= 0) || (v <= 0 && u >= 0) { return true }
                }
                if Self.distanceSquared(start, a, b) <= limit || Self.distanceSquared(end, a, b) <= limit ||
                    Self.distanceSquared(a, start, end) <= limit || Self.distanceSquared(b, start, end) <= limit { return true }
                if a.y <= start.y && b.y > start.y && s > 0 { winding += 1 }
                if a.y > start.y && b.y <= start.y && s < 0 { winding -= 1 }
                a = b
            }
        }
        return winding != 0
    }

    private static func cross(_ a: Point, _ b: Point, _ p: Point) -> Double {
        (b.x-a.x)*(p.y-a.y) - (b.y-a.y)*(p.x-a.x)
    }

    private static func distanceSquared(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let dx = b.x-a.x, dy = b.y-a.y, length = dx*dx + dy*dy
        let t = length > 0 ? max(0, min(1, ((p.x-a.x)*dx + (p.y-a.y)*dy)/length)) : 0
        let x = p.x-(a.x + t*dx), y = p.y-(a.y + t*dy)
        return x*x + y*y
    }
}
