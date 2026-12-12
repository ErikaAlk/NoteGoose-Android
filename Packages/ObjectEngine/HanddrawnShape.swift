import DocumentCore
import Foundation

/// Fit a single, explicitly selected stroke in upright page points.
public enum HanddrawnShape {
    public static func recognize(_ stroke: Stroke,on page: PageMapping) throws -> PageShape {
        guard stroke.brush.kind != .highlighter else { throw NoteError.invalid("荧光笔使用透明混色，无法转为不透明形状") }
        let points = stroke.placed(stroke.center)
        guard points.count >= 2, let first = points.first, let last = points.last else { throw unclear }
        let width = stroke.brush.width*(stroke.uniformScale ?? 1)
        let samples = try resample(points)
        let chord = hypot(last.x-first.x,last.y-first.y)
        let color = stroke.inkColor ?? .graphite
        let shape: PageShape
        if chord >= max(8,width*1.5), chord >= samples.length*0.91 {
            let axisX = (last.x-first.x)/chord, axisY = (last.y-first.y)/chord
            let deviation = points.reduce(0.0) { worst,p in
                let perpendicular = (p.x-first.x)*axisY - (p.y-first.y)*axisX
                return max(worst,abs(perpendicular))
            }
            guard deviation <= max(1.5,chord*0.055) else { throw unclear }
            shape = PageShape(kind:.line,start:first,end:last,color:color,lineWidth:width)
        } else {
            let fit = try closedFit(samples.points,boundsOf:points,gap:chord)
            let center = ObjectRotation(fit.angle).apply(fit.box.center,about:Point(0,0))
            let frame = fit.box.centered(at:center)
            shape = PageShape(kind:fit.kind,start:Point(frame.x,frame.y),end:Point(frame.maxX,frame.maxY),
                              color:color,lineWidth:width,rotation:fit.angle == 0 ? nil : fit.angle)
        }
        try shape.validate(on:page)
        return shape
    }

    private static var unclear: NoteError { .invalid(String(localized: "未能识别为直线、矩形或椭圆，已保留原笔迹")) }

    private static func resample(_ points:[Point]) throws -> (points:[Point],length:Double) {
        var distances = [0.0]
        for (a,b) in zip(points,points.dropFirst()) {
            distances.append(distances.last!+hypot(b.x-a.x,b.y-a.y))
        }
        guard let length = distances.last, length.isFinite, length >= 8 else { throw unclear }
        var result = [Point](), edge = 1
        for i in 0...96 {
            let target = length*Double(i)/96
            while edge < points.count-1 && distances[edge] <= target { edge += 1 }
            let span = distances[edge]-distances[edge-1]
            let fraction = span > 0 ? min(1,max(0,(target-distances[edge-1])/span)) : 1
            let a = points[edge-1], b = points[edge]
            result.append(Point(a.x+(b.x-a.x)*fraction,a.y+(b.y-a.y)*fraction))
        }
        return (result,length)
    }

    private struct Fit {
        let kind: ShapeKind
        let box: PageBox
        let angle, error: Double
    }

    private static func closedFit(_ points:[Point],boundsOf original:[Point],gap:Double) throws -> Fit {
        // Only the uniformly spaced samples enter the orientation search. Once the angle
        // is chosen, use every original point to recover the true extrema (especially corners).
        func candidate(_ degrees:Double,fullBounds:Bool = false) -> Fit? {
            let angle = degrees * .pi/180, basis = ObjectRotation(-angle), origin = Point(0,0)
            let local = points.map { basis.apply($0,about:origin) }
            let boundary = fullBounds ? original.map { basis.apply($0,about:origin) } : local
            let xs = boundary.map(\.x), ys = boundary.map(\.y)
            let l = xs.min()!, t = ys.min()!, rx = (xs.max()!-l)/2, ry = (ys.max()!-t)/2
            guard min(rx,ry) >= 3, gap <= max(3,min(rx,ry)*0.42) else { return nil }
            let unit = local.map { Point(($0.x-l)/rx-1,($0.y-t)/ry-1) }
            var travel = 0.0, winding = 0.0, rectSum = 0.0, ovalSum = 0.0, rectMax = 0.0, ovalMax = 0.0
            for (a,b) in zip(unit,unit.dropFirst()+[unit[0]]) {
                let turn = atan2(a.x*b.y-a.y*b.x,a.x*b.x+a.y*b.y)
                travel += abs(turn); winding += turn
                let rect = abs(1-max(abs(a.x),abs(a.y))), oval = abs(1-hypot(a.x,a.y))
                rectSum += rect*rect; ovalSum += oval*oval
                rectMax = max(rect,rectMax); ovalMax = max(oval,ovalMax)
            }
            guard abs(abs(winding)-2 * .pi) < 0.25, travel < 2.35 * .pi else { return nil }
            let rectangle = rectSum < ovalSum
            let best = min(rectSum,ovalSum), other = max(rectSum,ovalSum)
            guard best < other*0.64, (rectangle ? rectMax : ovalMax) <= 0.26 else { return nil }
            return Fit(kind:rectangle ? .rectangle : .ellipse,box:PageBox(x:l,y:t,width:2*rx,height:2*ry),
                       angle:angle,error:sqrt(best/Double(points.count)))
        }
        let horizontal = candidate(0)
        var best = horizontal
        func consider(_ degrees:Double) {
            if let fit = candidate(degrees), fit.error < (best?.error ?? .infinity) { best = fit }
        }
        for degrees in stride(from:-45,through:45,by:3) { consider(Double(degrees)) }
        guard let rough = best else { throw unclear }
        let seed = rough.angle*180 / .pi
        for offset in -6...6 { consider(seed+Double(offset)/4) }
        if let horizontal, horizontal.error <= (best?.error ?? 0)+0.006 { best = horizontal }
        guard let best, let final = candidate(best.angle*180 / .pi,fullBounds:true), final.error <= 0.10 else { throw unclear }
        return final
    }
}
