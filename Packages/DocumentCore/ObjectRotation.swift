import Foundation

/// Clockwise in upright page coordinates. All four object types use this convention.
public struct ObjectRotation {
    public let cosine, sine: Double
    public init(_ radians: Double) {
        let c = cos(radians), s = sin(radians)
        cosine = abs(c) < 1e-14 ? 0 : c
        sine = abs(s) < 1e-14 ? 0 : s
    }
    public func apply(_ point: Point,about center: Point) -> Point {
        let x = point.x-center.x, y = point.y-center.y
        return Point(center.x+cosine*x-sine*y,center.y+sine*x+cosine*y)
    }
    public static func adding(_ angle: Double,to prior: Double?) -> Double? {
        let radians = ((prior ?? 0)+angle).truncatingRemainder(dividingBy:2 * .pi)
        return abs(radians) < 1e-14 ? nil : radians
    }
}

public extension PageBox {
    var center: Point { Point(x+width/2,y+height/2) }
    func centered(at p:Point) -> PageBox { PageBox(x:p.x-width/2,y:p.y-height/2,width:width,height:height) }

    /// Reflow around the opposite top corner, including when the box is rotated.
    func reflowed(width newWidth:Double,height newHeight:Double,rotation:Double?,keepingRight:Bool) -> PageBox {
        let basis = ObjectRotation(rotation ?? 0)
        let along = (newWidth-width)*(keepingRight ? -0.5 : 0.5), down = (newHeight-height)*0.5
        return PageBox(width:newWidth,height:newHeight).centered(at:Point(center.x+basis.cosine*along-basis.sine*down,
                                                                          center.y+basis.sine*along+basis.cosine*down))
    }

    func rotatedBounds(_ radians: Double?, ellipse: Bool = false) -> PageBox {
        guard let radians, radians != 0 else { return self }
        let r = ObjectRotation(radians)
        let w = ellipse ? hypot(width*r.cosine,height*r.sine) : abs(width*r.cosine)+abs(height*r.sine)
        let h = ellipse ? hypot(width*r.sine,height*r.cosine) : abs(width*r.sine)+abs(height*r.cosine)
        return PageBox(width:w,height:h).centered(at:center)
    }
    func draggedOrigin(by delta: Point,rotation: Double?,width limitX:Double,height limitY:Double) -> Point {
        let visible = rotatedBounds(rotation)
        let dx = min(max(0,limitX-visible.maxX),max(min(0,-visible.x),delta.x))
        let dy = min(max(0,limitY-visible.maxY),max(min(0,-visible.y),delta.y))
        return Point(x+dx,y+dy)
    }
    func fits(_ page: PageMapping) -> Bool {
        fits(PageBox(width:page.width,height:page.height))
    }
    func fits(_ bounds: PageBox) -> Bool {
        x >= bounds.x-1e-8 && y >= bounds.y-1e-8 && maxX <= bounds.maxX+1e-8 && maxY <= bounds.maxY+1e-8
    }
}

public extension PageObject {
    func rotated(by radians: Double,around pivot: Point) throws -> PageObject {
        let rotation = ObjectRotation(radians)
        switch self {
        case .ink(let stroke): return try .ink(stroke.rotated(by:radians,around:pivot))
        case .shape(let shape): return .shape(shape.rotated(by:radians,around:pivot))
        case .text(let box):
            let f = box.frame.centered(at:rotation.apply(box.frame.center,about:pivot))
            return .text(TextBox(id:box.id,text:box.text,frame:f,layoutVersion:box.layoutVersion,
                originalLayoutWidth:box.originalLayoutWidth,inkColor:box.inkColor,rotation:ObjectRotation.adding(radians,to:box.rotation),link:box.link,styleRuns:box.styleRuns))
        case .image(let image):
            let f = image.frame.centered(at:rotation.apply(image.frame.center,about:pivot))
            return .image(PageImage(id:image.id,resource:image.resource,frame:f,rotation:ObjectRotation.adding(radians,to:image.rotation),link:image.link))
        }
    }
}

public extension ObjectSelection {
    func rotated(radians: Double,on page:PageMapping) throws -> [PageObject] {
        guard radians.isFinite, ObjectRotation.adding(radians,to:nil) != nil else { throw NoteError.invalid("旋转角度无效") }
        let pivot = bounds.center
        let result = try objects.map { try $0.rotated(by:radians,around:pivot) }
        guard try ObjectSelection(result).bounds.fits(page) else { throw NoteError.invalid("旋转后的对象超出本页") }
        return result
    }
}

public extension CommittedPage {
    var hasRotatedObjects: Bool {
        strokes.contains { $0.rotation != nil } || shapes.contains { $0.rotation != nil } ||
        images.contains { $0.rotation != nil } || textBoxes.contains { $0.rotation != nil }
    }
}
