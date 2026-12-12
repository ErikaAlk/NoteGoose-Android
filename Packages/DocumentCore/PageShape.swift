import Foundation

public enum ShapeKind: String, Codable, CaseIterable, Sendable {
    case line, rectangle, ellipse
    public var title: String {
        switch self {
        case .line: return String(localized: "直线")
        case .rectangle: return String(localized: "矩形")
        case .ellipse: return String(localized: "椭圆")
        }
    }
}

public struct PageShape: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: ShapeKind
    public let start, end: Point
    public private(set) var color: InkColor
    public var link: ObjectLink?
    public let rotation: Double?
    public let lineWidth: Double

    public init(id: UUID = UUID(), kind: ShapeKind, start: Point, end: Point,
                color: InkColor = .blue, lineWidth: Double = 2, rotation: Double? = nil, link: ObjectLink? = nil) {
        self.link = link
        self.rotation = rotation
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
        self.color = color
        self.lineWidth = lineWidth
    }

    public func validate(on page: PageMapping) throws {
        try validate(in:PageBox(width:page.width,height:page.height))
    }
    public func validate(in bounds: PageBox) throws {
        guard lineWidth.isFinite, lineWidth > 0,
              [start,end].allSatisfy({ $0.x.isFinite && $0.y.isFinite }), rotation?.isFinite != false, kind != .line || rotation == nil,
              visualBounds.fits(bounds),
              start != end, kind == .line || (start.x != end.x && start.y != end.y) else {
            throw NoteError.invalid("形状尺寸无效或描边超出页面")
        }
    }

    public var localBounds: PageBox {
        PageBox(x:min(start.x,end.x),y:min(start.y,end.y),width:abs(end.x-start.x),height:abs(end.y-start.y))
    }

    public var visualBounds: PageBox {
        let box = localBounds.rotatedBounds(rotation,ellipse:kind == .ellipse)
        return PageBox(x:box.x-lineWidth/2,y:box.y-lineWidth/2,width:box.width+lineWidth,height:box.height+lineWidth)
    }

    public func rotated(by radians: Double,around pivot: Point) -> PageShape {
        let turn = ObjectRotation(radians)
        if kind == .line {
            return PageShape(id:id,kind:kind,start:turn.apply(start,about:pivot),end:turn.apply(end,about:pivot),color:color,lineWidth:lineWidth,link:link)
        }
        let center = localBounds.center, next = turn.apply(center,about:pivot)
        let moved = moved(by:Point(next.x-center.x,next.y-center.y))
        return PageShape(id:id,kind:kind,start:moved.start,end:moved.end,color:color,lineWidth:lineWidth,
                         rotation:ObjectRotation.adding(radians,to:rotation),link:link)
    }

    public func moved(by delta: Point) -> PageShape {
        replacing(Point(start.x+delta.x,start.y+delta.y),Point(end.x+delta.x,end.y+delta.y))
    }

    public func scaled(by factor: Double) throws -> PageShape {
        guard factor.isFinite, factor > 0 else { throw NoteError.invalid("形状缩放比例无效") }
        if factor == 1 { return self }
        let cx = (start.x+end.x)/2, cy = (start.y+end.y)/2
        let dx = (end.x-start.x)*factor/2, dy = (end.y-start.y)*factor/2
        return replacing(Point(cx-dx,cy-dy),Point(cx+dx,cy+dy))
    }

    private func replacing(_ a: Point, _ b: Point) -> PageShape {
        PageShape(id:id,kind:kind,start:a,end:b,color:color,lineWidth:lineWidth,rotation:rotation,link:link)
    }

    public func recolored(_ color: InkColor) -> PageShape {
        var value = self
        value.color = color
        return value
    }

    public func duplicate() -> PageShape {
        PageShape(kind:kind,start:start,end:end,color:color,lineWidth:lineWidth,rotation:rotation,link:link)
    }
}
