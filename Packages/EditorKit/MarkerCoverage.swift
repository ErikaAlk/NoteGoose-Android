import CoreGraphics

/// Conservative tile spans for a closed stroke. The vector mask still determines every painted pixel.
/// A row can contain interior tiles between its two boundary crossings, even when neither endpoint is visible.
struct MarkerCoverage {
    let firstRow: Int
    private var spans: [ClosedRange<Int>?]

    init(path: CGPath,visible: CGRect,side: CGFloat) {
        let region = visible.intersection(path.boundingBoxOfPath)
        guard !region.isEmpty, !region.isNull, side > 0 else { firstRow = 0; spans = []; return }
        let first = Int(floor(region.minY/side)), end = Int(ceil(region.maxY/side))
        let minCol = Int(floor(region.minX/side)), maxCol = Int(ceil(region.maxX/side))-1
        firstRow = first
        var rows = [ClosedRange<Int>?](repeating:nil,count:end-first)
        var start = CGPoint.zero, last = CGPoint.zero
        func include(_ row: Int,_ lower: CGFloat,_ upper: CGFloat) {
            let l = Int(floor(lower/side)), r = Int(floor(upper/side))
            // Keep crossings outside the viewport until opposing boundaries have been combined.
            let index = row-first
            if let span = rows[index] { rows[index] = min(span.lowerBound,l)...max(span.upperBound,r) }
            else { rows[index] = l...r }
        }
        func segment(_ a: CGPoint,_ b: CGPoint) {
            let lo = max(first,Int(floor(min(a.y,b.y)/side))), hi = min(end-1,Int(floor(max(a.y,b.y)/side)))
            guard lo <= hi else { return }
            if lo == hi { include(lo,min(a.x,b.x),max(a.x,b.x)); return }
            func x(_ y:CGFloat) -> CGFloat { a.x+(b.x-a.x)*min(1,max(0,(y-a.y)/(b.y-a.y))) }
            for row in lo...hi {
                let u = x(CGFloat(row)*side), v = x(CGFloat(row+1)*side)
                include(row,min(u,v),max(u,v))
            }
        }
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: start = p[0]; last = start
            case .addLineToPoint: segment(last,p[0]); last = p[0]
            case .closeSubpath: segment(last,start); last = start
            case .addQuadCurveToPoint,.addCurveToPoint:
                // The Bezier lies inside the convex hull of its endpoints and controls.
                let n = e.pointee.type == .addQuadCurveToPoint ? 2 : 3
                var prior = last
                for i in 0..<n { segment(prior,p[i]); prior = p[i] }
                segment(prior,last); last = prior
            @unknown default: break
            }
        }
        spans = rows.map { span in
            guard let span else { return nil }
            let l = max(minCol,span.lowerBound), r = min(maxCol,span.upperBound)
            return l <= r ? l...r : nil
        }
    }

    func forEachTile(_ body: (_ x:Int,_ y:Int)->Void) {
        for (i,span) in spans.enumerated() {
            if let span { for x in span { body(x,firstRow+i) } }
        }
    }
}
