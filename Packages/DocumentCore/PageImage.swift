import Foundation

public struct ImageResource: Codable, Equatable, Sendable {
    public let hash: String
    public let pixelWidth, pixelHeight: Int
    public init(hash: String, pixelWidth: Int, pixelHeight: Int) {
        self.hash = hash
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public struct PageImage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let resource: ImageResource
    public var link: ObjectLink?
    public let rotation: Double?
    public let frame: PageBox

    public init(id: UUID = UUID(), resource: ImageResource, frame: PageBox, rotation: Double? = nil, link: ObjectLink? = nil) {
        self.link = link
        self.rotation = rotation
        self.id = id
        self.resource = resource
        self.frame = frame
    }
    public static func placed(_ resource: ImageResource, at point: Point, on m: PageMapping) throws -> PageImage {
        guard resource.pixelWidth > 0, resource.pixelHeight > 0 else { throw NoteError.invalid("图片尺寸无效") }
        let w = Double(resource.pixelWidth), h = Double(resource.pixelHeight)
        let k = min(1,160/max(w,h),m.width/w,m.height/h)
        let f = PageBox(x:max(0,min(point.x,m.width-w*k)),y:max(0,min(point.y,m.height-h*k)),width:w*k,height:h*k)
        return PageImage(resource:resource,frame:f)
    }
    public func moved(to point: Point) -> PageImage {
        PageImage(id:id,resource:resource,frame:PageBox(x:point.x,y:point.y,width:frame.width,height:frame.height),rotation:rotation,link:link)
    }
    public func scaled(by factor: Double) throws -> PageImage {
        guard factor.isFinite, factor>0 else { throw NoteError.invalid("缩放比例无效") }
        let w = frame.width*factor, h = frame.height*factor
        return PageImage(id:id,resource:resource,frame:PageBox(x:frame.x+(frame.width-w)/2,y:frame.y+(frame.height-h)/2,width:w,height:h),rotation:rotation,link:link)
    }
    public func duplicate() -> PageImage { PageImage(resource:resource,frame:frame,rotation:rotation,link:link) }
}
