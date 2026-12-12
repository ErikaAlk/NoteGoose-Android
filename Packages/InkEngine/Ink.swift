import CoreGraphics
import DocumentCore
import Foundation
import InkModel

public protocol StrokeModeling {
    func stroke(_ raw: [Sample], brush: Brush, finished: Bool) throws -> Stroke
}

public typealias HardPen = NativePenModel

public struct NativePenModel: StrokeModeling {
    public init() {}
    public func stroke(_ raw: [Sample], brush: Brush, finished: Bool = true) throws -> Stroke {
        try stroke(raw,brush:brush,finished:finished,window:nil)
    }

    func stroke(_ raw: [Sample], brush: Brush, finished: Bool, window: FountainWindow?) throws -> Stroke {
        let knots = try Self.modeledKnots(raw,brush:brush,finished:finished,window:window)
        let center: [Point]
        if brush.usesEndpointLine, let first = raw.first?.point, let last = raw.last?.point {
            center = first == last ? [first] : [first,last]
        } else if brush.kind == .highlighter, brush.markerAutoStraight == true,
           ink_marker_is_straight(knots,knots.count,brush.width) != 0, let first = raw.first, let last = raw.last {
            center = [first.point,last.point]
        } else {
            center = knots.map { Point($0.x,$0.y) }
        }
        if brush.kind == .highlighter {
            let rings = markerContours(center, radius:knots[0].radius)
            guard let outer = rings.first else { throw NoteError.invalid("荧光笔轮廓为空") }
            return Stroke(raw:raw,center:center,outline:outer,brush:brush,
                          additionalContours:rings.count > 1 ? Array(rings.dropFirst()) : nil)
        }
        let outline = Self.envelope(knots,brush)
        let grain = brush.kind == .pencil ? try GraphiteGrain.pores(in:outline) : []
        return Stroke(raw:raw,center:center,outline:outline,brush:brush,
                      additionalContours:grain.isEmpty ? nil : grain)
    }

    private static func modeledKnots(_ raw: [Sample], brush: Brush, finished: Bool, window: FountainWindow?) throws -> [InkKnot] {
        var knots = try Self.rawKnots(raw,brush:brush,finished:finished)
        if brush.kind == .fountain, brush.version >= 5, brush.smoothing > 0 {
            let session = try window ?? FountainWindow(smoothing:brush.smoothing)
            let radii = knots
            knots = try session.knots(samples:raw,radii:radii,finished:finished)
            if brush.version >= 6, raw[0].altitude != nil {
                // Google merges positions within 0.1 page pt. Retain the ink
                // deposited by pressure at the first contact while it is still
                // represented by a single center. Pressure needs no new position.
                let start = raw[0].point
                for i in raw.indices.dropFirst() {
                    let p = raw[i].point
                    guard FountainWindow.isAtContact(p,origin:start) else { break }
                    if raw[i].pressure != nil {
                        knots[0].radius = max(knots[0].radius,radii[i].radius)
                    }
                }
            }
        }
        return knots
    }

    package static func rawKnots(_ raw: [Sample], brush: Brush, finished: Bool) throws -> [InkKnot] {
        guard !raw.isEmpty else { throw NoteError.invalid("笔迹缺少采样") }
        let input = try Self.inputs(raw, brush:brush)
        let nib: InkNib
        switch brush.kind {
        case .highlighter: nib = InkMarker
        case .pencil: nib = InkGraphite
        case .brushPen: nib = InkBristle
        case .ballpoint: nib = InkBallpoint
        case .fountain where brush.version == 1: nib = InkFountain
        case .fountain where brush.version == 2: nib = InkWritingFountain
        case .fountain where brush.version == 3: nib = InkStabilizedFountain
        case .fountain where brush.version == 7: nib = InkMeasuredFountain
        case .fountain where brush.version == 6: nib = InkContactFountain
        case .fountain: nib = InkAveragedFountain
        case nil: nib = InkLegacy
        }
        let settings = InkSettings(width: brush.width, smoothing: brush.version >= 5 ? 0 : brush.smoothing, velocity: brush.velocity,
                                   corner: brush.corner, pressureCurve: brush.pressureCurve, taper: brush.taper, nib: nib)
        var knots = Array(repeating: InkKnot(), count: input.count)
        ink_model(input, input.count, settings, finished ? 1 : 0, &knots)
        return knots
    }

    private func markerContours(_ center: [Point], radius: Double) -> [[Point]] {
        let start = center[0]
        let line = CGMutablePath()
        line.move(to:CGPoint(x:start.x,y:start.y))
        var last = start
        for p in center.dropFirst() where p != last {
            line.addLine(to:CGPoint(x:p.x,y:p.y))
            last = p
        }
        let sweep = center.allSatisfy({ $0 == start })
            ? CGPath(ellipseIn:CGRect(x:start.x-radius,y:start.y-radius,width:2*radius,height:2*radius),transform:nil)
            : line.copy(strokingWithWidth:2*radius,lineCap:.round,lineJoin:.round,miterLimit:1)
        var rings = [[Point]](), ring = [Point]()
        sweep.flattened(threshold:0.02).applyWithBlock { element in
            switch element.pointee.type {
            case .moveToPoint, .addLineToPoint:
                let p = element.pointee.points[0]
                ring.append(Point(p.x,p.y))
            case .closeSubpath:
                if ring.count >= 3 { rings.append(ring) }
                ring.removeAll(keepingCapacity:true)
            default: break
            }
        }
        return rings
    }

    fileprivate static func inputs(_ raw: [Sample], brush: Brush) throws -> [InkInput] {
        guard brush.isValid else { throw NoteError.invalid("笔刷参数或样本无效") }
        var previous = -Double.infinity
        return try raw.map { sample -> InkInput in
            guard sample.seconds.isFinite, sample.seconds >= 0, sample.seconds >= previous,
                  sample.point.x.isFinite, sample.point.y.isFinite,
                  sample.pressure.map({ (0...1).contains($0) }) ?? true,
                  sample.altitude?.isFinite != false, sample.azimuth?.isFinite != false else {
                throw NoteError.invalid("采样坐标、时间或压力无效")
            }
            previous = sample.seconds
            return InkInput(x: sample.point.x, y: sample.point.y, t: sample.seconds, pressure: sample.pressure ?? -1, altitude:sample.altitude ?? -1)
        }
    }

    // In nib space the footprint is circular. Return one closed contour so a
    // self-crossing stroke is composited once by both raster and PDF renderers.
    package static func envelope(_ knots: [InkKnot], _ brush: Brush) -> [Point] {
        if brush.usesSweptNib { return HardPenSweep.outline(knots,brush:brush) }
        let c = cos(brush.angle), s = sin(brush.angle)
        var centers = [Point](), radii = [Double]()
        for k in knots {
            let point = Point(k.x * c + k.y * s, (-k.x * s + k.y * c) / brush.aspect)
            if centers.last == point { radii[radii.count - 1] = k.radius }
            else { centers.append(point); radii.append(k.radius) }
        }
        func boundary(_ i: Int, _ angle: Double) -> Point {
            let x = centers[i].x + radii[i] * cos(angle)
            let y = (centers[i].y + radii[i] * sin(angle)) * brush.aspect
            return Point(c * x - s * y, s * x + c * y)
        }
        let end = centers.count - 1
        guard end > 0 else { return (0..<24).map { boundary(0, Double($0) * .pi / 12) } }
        let headings = (0..<end).map { atan2(centers[$0+1].y - centers[$0].y, centers[$0+1].x - centers[$0].x) }
        if brush.kind == .pencil || brush.kind == .brushPen || (brush.kind == .fountain && brush.version >= 2) {
            // A single averaged normal cuts the outside corner at a turn. Sweep
            // the nib around that corner, keeping the contact center on the sample.
            var left = [Point](), right = [Point]()
            for i in 0...end {
                let incoming = headings[max(0,i-1)]
                let outgoing = headings[min(i,end-1)]
                let turn = atan2(sin(outgoing-incoming),cos(outgoing-incoming))
                let segments = max(1,Int(ceil(abs(turn)/(.pi/10))))
                for side in [1.0,-1.0] {
                    let normal = incoming + side * .pi/2
                    if segments > 1 && turn * side < 0 {
                        for j in 0...segments {
                            let p = boundary(i,normal+turn*Double(j)/Double(segments))
                            if side > 0 { left.append(p) } else { right.append(p) }
                        }
                    } else {
                        let p = boundary(i,normal+turn/2)
                        if side > 0 { left.append(p) } else { right.append(p) }
                    }
                }
            }
            var path = left
            let endNormal = headings[end-1] + .pi/2
            path += (1..<10).map { boundary(end,endNormal-Double($0) * .pi/10) }
            path.append(contentsOf:right.reversed())
            let startNormal = headings[0] - .pi/2
            path += (1..<10).map { boundary(0,startNormal-Double($0) * .pi/10) }
            return path
        }
        let normals = (0...end).map { i -> Double in
            let a = headings[max(0, i-1)], b = headings[min(i, end-1)]
            return a + atan2(sin(b-a), cos(b-a)) / 2 + .pi / 2
        }
        var path = (0...end).map { boundary($0, normals[$0]) }
        path += (1...10).map { boundary(end, normals[end] - Double($0) * .pi / 10) }
        path += (0..<end).reversed().map { boundary($0, normals[$0] - .pi) }
        path += (1..<10).map { boundary(0, normals[0] - .pi - Double($0) * .pi / 10) }
        return path
    }
}

public enum HandwritingFile {
    /// Handwriting import creates new IDs and applies the recording's brush to actual samples.
    /// Native package restore, which must preserve IDs and frozen geometry, is a separate contract.
    public static func load(_ url: URL) throws -> (PageMapping, [Stroke]) {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 && size <= 32 * 1024 * 1024 else { throw NoteError.invalid("笔迹文件超出 32 MiB 限制") }
        let recording = try JSONDecoder().decode(InkRecording.self, from: Data(contentsOf: url))
        let old = recording.page.mapping
        guard (1...12).contains(recording.formatVersion), old.crop.width <= 14400, old.crop.height <= 14400 else {
            throw NoteError.invalid("笔迹版本或页面尺寸不受支持")
        }
        let mapping = try PageMapping(crop: old.crop, rotation: old.rotation)
        return (mapping, try recording.strokes.map { stored in
            try stored.link?.validate()
            guard recording.formatVersion >= 9 || stored.link == nil else { throw NoteError.invalid("笔迹链接需要 v9 记录") }
            let scale = stored.uniformScale ?? 1
            guard stored.rotation?.isFinite != false, stored.rotation == nil || recording.formatVersion >= 8,
                  recording.formatVersion >= 7 || (stored.brush.kind != .brushPen && stored.brush.kind != .pencil),
                  recording.formatVersion >= 6 || (stored.brush.kind == nil && stored.inkColor != .yellow),
                  scale > 0, scale.isFinite, stored.uniformScale == nil || recording.formatVersion >= 5,
                  stored.translation?.x.isFinite != false, stored.translation?.y.isFinite != false else {
                throw NoteError.invalid("笔迹变换无效")
            }
            guard recording.formatVersion >= 12 || stored.inkColor?.isCustom != true else { throw NoteError.invalid("自定义颜色需要 v12 记录") }
            guard recording.formatVersion >= 11 || !stored.brush.usesEndpointLine else { throw NoteError.invalid("端点直线需要 v11 记录") }
            guard recording.formatVersion >= 10 || (stored.highlightedText == nil && stored.brush.markerAutoStraight != true) else {
                throw NoteError.invalid("文字高亮与自动拉直需要 v10 记录")
            }
            if let text = stored.highlightedText {
                guard !text.isEmpty, stored.raw.isEmpty, stored.brush.kind == .highlighter, stored.brush.isValid,
                      stored.placedContours.allSatisfy({ $0.count == 4 && $0.allSatisfy { $0.x.isFinite && $0.y.isFinite } }) else {
                    throw NoteError.invalid("文字高亮记录无效")
                }
                return stored.duplicate()
            }
            if stored.fragmentOf != nil {
                guard recording.formatVersion >= 3, stored.placedContours.allSatisfy({ ring in
                    ring.count >= 3 && ring.allSatisfy { $0.x.isFinite && $0.y.isFinite }
                }), stored.center.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                    throw NoteError.invalid("局部擦除片段的冻结轮廓无效")
                }
                _ = try HardPen.inputs(stored.raw, brush:stored.brush)
                return stored.duplicate()
            }
            let imported = try HardPen().stroke(stored.raw, brush:stored.brush).recolored(stored.inkColor ?? .graphite)
            var placed = imported.withPlacement(of:stored)
            placed.link = stored.link
            guard placed.placedOutline.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else {
                throw NoteError.invalid("导入的笔迹坐标无效")
            }
            return placed
        })
    }
}
