import Foundation

public extension PageObject {
    var visualBounds: PageBox {
        switch self {
        case .text(let box): return box.frame.rotatedBounds(box.rotation)
        case .image(let image): return image.frame.rotatedBounds(image.rotation)
        case .shape(let shape): return shape.visualBounds
        case .ink(let stroke):
            var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
            for point in stroke.placedContours.joined() {
                minX = min(minX,point.x); maxX = max(maxX,point.x)
                minY = min(minY,point.y); maxY = max(maxY,point.y)
            }
            return PageBox(x:minX,y:minY,width:maxX-minX,height:maxY-minY)
        }
    }

    func transformed(scale: Double, about pivot: Point, delta: Point, copy: Bool) throws -> Self {
        guard scale.isFinite, scale > 0, delta.x.isFinite, delta.y.isFinite else { throw NoteError.invalid("对象变换无效") }
        func point(_ p: Point) -> Point {
            if scale == 1 { return Point(p.x+delta.x,p.y+delta.y) }
            return Point((p.x-pivot.x)*scale+pivot.x+delta.x,(p.y-pivot.y)*scale+pivot.y+delta.y)
        }
        func box(_ f: PageBox) -> PageBox {
            let origin = point(Point(f.x,f.y))
            return PageBox(x:origin.x,y:origin.y,width:f.width*scale,height:f.height*scale)
        }
        switch self {
        case .image(let image):
            return .image(PageImage(id:copy ? UUID() : image.id,resource:image.resource,frame:box(image.frame),rotation:image.rotation,link:image.link))
        case .shape(let shape):
            return .shape(PageShape(id:copy ? UUID() : shape.id,kind:shape.kind,start:point(shape.start),end:point(shape.end),
                                    color:shape.color,lineWidth:shape.lineWidth*scale,rotation:shape.rotation,link:shape.link))
        case .text(let text):
            let originalWidth = scale == 1 ? text.originalLayoutWidth : (text.originalLayoutWidth ?? text.frame.width)
            return .text(TextBox(id:copy ? UUID() : text.id,text:text.text,frame:box(text.frame),
                                 layoutVersion:text.layoutVersion == 4 ? 4 : (originalWidth == nil ? 1 : 2),originalLayoutWidth:originalWidth,inkColor:text.inkColor,rotation:text.rotation,link:text.link,styleRuns:text.styleRuns))
        case .ink(let stroke):
            let instance = copy ? stroke.duplicate() : stroke
            return try .ink((scale == 1 ? instance : instance.scaled(by:scale,around:pivot)).translated(by:delta))
        }
    }
}

public struct ObjectSelection {
    public let objects: [PageObject]
    public let bounds: PageBox
    public init(_ objects: [PageObject]) throws {
        guard !objects.isEmpty, Set(objects.map(\.ref)).count == objects.count else { throw NoteError.invalid("对象选区为空或重复") }
        var l = Double.infinity, t = Double.infinity, r = -Double.infinity, b = -Double.infinity
        for object in objects {
            let f = object.visualBounds
            guard [f.x,f.y,f.maxX,f.maxY].allSatisfy(\.isFinite), f.width >= 0, f.height >= 0 else { throw NoteError.invalid("对象几何无效") }
            l = min(l,f.x); t = min(t,f.y); r = max(r,f.maxX); b = max(b,f.maxY)
        }
        self.objects = objects
        bounds = PageBox(x:l,y:t,width:r-l,height:b-t)
    }
    public func moved(by delta: Point,on page: PageMapping) throws -> [PageObject] {
        guard delta != Point(0,0), delta.x >= min(0,-bounds.x), delta.x <= max(0,page.width-bounds.maxX),
              delta.y >= min(0,-bounds.y), delta.y <= max(0,page.height-bounds.maxY) else {
            throw NoteError.invalid("选区位移为空或超出页面")
        }
        return try objects.map { try $0.transformed(scale:1,about:Point(0,0),delta:delta,copy:false) }
    }
    public func scaled(by factor: Double,on page: PageMapping) throws -> [PageObject] {
        guard factor.isFinite, factor > 0, factor != 1 else { throw NoteError.invalid("请输入有效的缩放比例") }
        let center = Point(bounds.x+bounds.width/2,bounds.y+bounds.height/2)
        let scaled = try objects.map { try $0.transformed(scale:factor,about:center,delta:Point(0,0),copy:false) }
        let frame = try ObjectSelection(scaled).bounds
        guard frame.width > 0, frame.height > 0,
              frame.x >= min(0,bounds.x), frame.y >= min(0,bounds.y),
              frame.maxX <= max(page.width,bounds.maxX), frame.maxY <= max(page.height,bounds.maxY) else {
            throw NoteError.invalid("缩放将超出页面或使选区过小")
        }
        for object in scaled {
            guard object.visualBounds.width > 0, object.visualBounds.height > 0 else { throw NoteError.invalid("对象缩放后过小") }
            if case .shape(let shape) = object { try shape.validate(on:page) }
        }
        return scaled
    }

    public func copies(on page: PageMapping) throws -> [PageObject] {
        let scale = min(1,bounds.width > 0 ? page.width/bounds.width : 1,bounds.height > 0 ? page.height/bounds.height : 1)
        let x = max(0,min(bounds.x+12,page.width-bounds.width*scale))
        let y = max(0,min(bounds.y+12,page.height-bounds.height*scale))
        return try objects.map { try $0.transformed(scale:scale,about:Point(bounds.x,bounds.y),
                                                    delta:Point(x-bounds.x,y-bounds.y),copy:true) }
    }
}
