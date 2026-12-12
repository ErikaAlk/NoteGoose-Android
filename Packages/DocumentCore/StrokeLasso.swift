import Foundation

/// Page-local x-interval index over frozen, placed outlines. Results retain paint order.
public struct StrokeLasso: Sendable {
    private let targets: [StrokeHitTarget]
    private let sorted: [Int]
    private let rightmost: [Double]

    public init(_ strokes: [Stroke]) {
        let targets = strokes.map(StrokeHitTarget.init)
        self.targets = targets
        sorted = targets.indices.filter { targets[$0].outline.count >= 3 }.sorted { targets[$0].minX < targets[$1].minX }
        var right = -Double.infinity
        rightmost = sorted.map { right = max(right, targets[$0].maxX); return right }
    }

    public func select(in polygon: [Point]) -> [UUID] {
        guard polygon.count >= 3, let first = polygon.first, let second = polygon.first(where:{ $0 != first }),
              polygon.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              polygon.contains(where:{ (second.x-first.x)*($0.y-first.y) != (second.y-first.y)*($0.x-first.x) })
        else { return [] }
        let xs = polygon.map(\.x), ys = polygon.map(\.y)
        let left = xs.min()!, right = xs.max()!, top = ys.min()!, bottom = ys.max()!
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo+hi)/2
            if rightmost[mid] < left { lo = mid+1 } else { hi = mid }
        }
        var matches = [Int]()
        for index in sorted[lo...] {
            let t = targets[index]
            if t.minX > right { break }
            guard t.maxX >= left, t.maxY >= top, t.minY <= bottom else { continue }
            if Self.overlaps(t, polygon) { matches.append(index) }
        }
        return matches.sorted().map { targets[$0].id }
    }

    private static func overlaps(_ target: StrokeHitTarget, _ polygon: [Point]) -> Bool {
        // Edge contact and a lasso inside the filled ink are both hits. For a wholly
        // enclosed stroke, use the even-odd rule on one outline vertex.
        var a = polygon[polygon.count-1]
        for b in polygon {
            if target.hits(from:a,to:b,radius:0) { return true }
            a = b
        }
        return target.contours.contains { ring in
            guard let p = ring.first else { return false }
            var inside = false, previous = polygon[polygon.count-1]
            for vertex in polygon {
                if (previous.y > p.y) != (vertex.y > p.y),
                   p.x < previous.x+(p.y-previous.y)*(vertex.x-previous.x)/(vertex.y-previous.y) {
                    inside.toggle()
                }
                previous = vertex
            }
            return inside
        }
    }
}
