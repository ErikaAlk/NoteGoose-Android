import CoreGraphics
import DocumentCore
import Foundation

public extension InkColor {
    var fillColor: CGColor {
        switch self {
        case .graphite:
            // Preserve the original CGContext.setFillColor(gray:alpha:) PDF color space.
            return CGColor(colorSpace:CGColorSpaceCreateDeviceGray(),components:[0.1,1])!
        case .red: return CGColor(srgbRed:214/255,green:34/255,blue:54/255,alpha:1)
        case .blue: return CGColor(srgbRed:42/255,green:76/255,blue:188/255,alpha:1)
        case .yellow: return CGColor(srgbRed:1,green:0.84,blue:0,alpha:1)
        case .green: return CGColor(srgbRed:18/255,green:124/255,blue:70/255,alpha:1)
        case let .rgb(r,g,b):
            return CGColor(srgbRed:CGFloat(r)/255,green:CGFloat(g)/255,blue:CGFloat(b)/255,alpha:1)
        }
    }
}

public extension InkColor {
    func fill(for brush: Brush) -> CGColor {
        brush.opacity == 1 ? fillColor : fillColor.copy(alpha:brush.opacity)!
    }
}

public extension Stroke {
    var frozenColor: CGColor { (inkColor ?? .graphite).fill(for:brush) }

    /// One winding fill, including any holes made by a previous erasure.
    var frozenPath: CGPath {
        let path = CGMutablePath()
        for ring in placedContours {
            guard let first = ring.first else { continue }
            path.move(to:CGPoint(x:first.x,y:first.y))
            for p in ring.dropFirst() { path.addLine(to:CGPoint(x:p.x,y:p.y)) }
            path.closeSubpath()
        }
        return path
    }
}

public struct PartialEraser {
    private let mask: CGPath
    private let trail: [Point]

    public init(trail: [Point], radius: Double = StrokeHitTarget.eraserRadius) throws {
        guard radius.isFinite, radius > 0, let start = trail.first, trail.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
            throw NoteError.invalid("局部橡皮轨迹无效")
        }
        self.trail = trail
        let line = CGMutablePath()
        line.move(to:CGPoint(x:start.x,y:start.y))
        var last = start
        for point in trail.dropFirst() where point != last {
            line.addLine(to:CGPoint(x:point.x,y:point.y))
            last = point
        }
        let sweep: CGPath
        if line.isEmpty || trail.allSatisfy({ $0 == start }) {
            sweep = CGPath(ellipseIn:CGRect(x:start.x-radius,y:start.y-radius,width:2*radius,height:2*radius),transform:nil)
        } else {
            sweep = line.copy(strokingWithWidth:2*radius,lineCap:.round,lineJoin:.round,miterLimit:1)
        }
        mask = sweep.flattened(threshold:0.01)
    }

    /// Text erasure uses the contact center in the object's original coordinate space.
    /// A sparse drag still visits every character between successive touch samples.
    public func textFragments(of stroke:Stroke,glyphs:[HighlightGlyph]) -> [Stroke]? {
        guard let text = stroke.highlightedText, !glyphs.isEmpty,
              stroke.frozenPath.boundingBoxOfPath.intersects(mask.boundingBoxOfPath) else { return nil }
        let points = trail.map(stroke.localPoint)
        let body = text as NSString
        var retained = [[HighlightGlyph]](), run = [HighlightGlyph]()
        var changed = false
        for glyph in glyphs {
            guard glyph.offset >= 0, glyph.offset < body.length else { return nil }
            var previous = points[0]
            let hit = points.contains { point in
                defer { previous = point }
                return Self.crosses(glyph.box,from:previous,to:point)
            }
            if hit {
                changed = true
                if !run.isEmpty { retained.append(run); run.removeAll(keepingCapacity:true) }
            } else { run.append(glyph) }
        }
        guard changed else { return nil }
        if !run.isEmpty { retained.append(run) }
        return retained.compactMap { group in
            guard let first = group.first, let last = group.last, last.offset >= first.offset else { return nil }
            let end = NSMaxRange(body.rangeOfComposedCharacterSequence(at:last.offset))
            let range = NSRange(location:first.offset,length:end-first.offset)
            var boxes = [CGRect](), local = [HighlightGlyph]()
            var line: Int?
            for glyph in group {
                let b = glyph.box
                let rect = CGRect(x:b.x,y:b.y,width:b.width,height:b.height)
                if line == glyph.line { boxes[boxes.count-1] = boxes[boxes.count-1].union(rect) }
                else { boxes.append(rect); line = glyph.line }
                local.append(HighlightGlyph(offset:glyph.offset-first.offset,line:boxes.count-1,box:b))
            }
            let rings = boxes.map { r in [Point(r.minX,r.minY),Point(r.maxX,r.minY),Point(r.maxX,r.maxY),Point(r.minX,r.maxY)] }
            return Stroke(raw:[],center:[],outline:rings[0],brush:stroke.brush,fragmentOf:stroke.fragmentOf ?? stroke.id,
                          additionalContours:rings.count > 1 ? Array(rings.dropFirst()) : nil,link:stroke.link,
                          highlightedText:body.substring(with:range),highlightGlyphs:local)
                .withPlacement(of:stroke).recolored(stroke.inkColor ?? .graphite)
        }
    }

    private static func crosses(_ box:PageBox,from a:Point,to b:Point) -> Bool {
        var enter = 0.0, exit = 1.0
        func clip(_ start:Double,_ end:Double,_ lower:Double,_ upper:Double) -> Bool {
            if start == end { return start >= lower && start < upper }
            let t0 = (lower-start)/(end-start), t1 = (upper-start)/(end-start)
            enter = max(enter,min(t0,t1)); exit = min(exit,max(t0,t1))
            return enter <= exit
        }
        return clip(a.x,b.x,box.x,box.maxX) && clip(a.y,b.y,box.y,box.maxY)
    }

    public var bounds: CGRect { mask.boundingBoxOfPath }

    public func remainder(of shape:CGPath) -> CGPath? {
        guard shape.boundingBoxOfPath.intersects(bounds), !shape.intersection(mask).isEmpty else { return nil }
        return shape.subtracting(mask)
    }

    /// nil means no area was cut. An empty array means the entire fill was removed.
    public func fragments(of stroke: Stroke) -> [Stroke]? {
        if stroke.highlightedText != nil { return textFragments(of:stroke,glyphs:stroke.highlightGlyphs ?? []) }
        guard let remainder = remainder(of:stroke.frozenPath) else { return nil }
        let components = remainder.componentsSeparated()
        return components.compactMap { component -> Stroke? in
            var rings = [[Point]](), ring = [Point]()
            component.applyWithBlock { element in
                switch element.pointee.type {
                case .moveToPoint, .addLineToPoint:
                    let p = element.pointee.points[0]
                    ring.append(stroke.localPoint(Point(p.x,p.y)))
                case .closeSubpath:
                    if ring.count >= 3 { rings.append(ring) }
                    ring.removeAll(keepingCapacity:true)
                default: break // Both operands consist exclusively of line segments.
                }
            }
            guard let outer = rings.first else { return nil }
            func contains(_ p: Point) -> Bool {
                let q = stroke.placed(p)
                return component.contains(CGPoint(x:q.x,y:q.y))
            }
            let raw = stroke.raw.enumerated().compactMap { i, sample in
                contains(stroke.raw.count == stroke.center.count ? stroke.center[i] : sample.point) ? sample : nil
            }
            return Stroke(raw:raw,center:stroke.center.filter(contains),outline:outer,brush:stroke.brush,
                          translation:stroke.translation,fragmentOf:stroke.fragmentOf ?? stroke.id,
                          additionalContours:rings.count > 1 ? Array(rings.dropFirst()) : nil,link:stroke.link)
                .withPlacement(of:stroke).recolored(stroke.inkColor ?? .graphite)
        }
    }
}
