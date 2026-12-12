import Foundation

public struct ReadingBookmark: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let point,alignment: Point
    public let zoom: Double

    public init(id:UUID = UUID(),title:String,point:Point,alignment:Point,zoom:Double) {
        self.id = id; self.title = title; self.point = point; self.alignment = alignment; self.zoom = zoom
    }
    public init(title:String,at anchor:ReadingPosition,on page:NotePage) throws {
        guard anchor.pageID == page.id else { throw NoteError.invalid("书签目标页已改变") }
        let original = anchor.mapped(from:page.mapping,to:page.physicalMapping)
        self.init(title:title.trimmingCharacters(in:.whitespacesAndNewlines),point:original.point,alignment:anchor.alignment,zoom:anchor.zoom)
        try validate(on:page)
    }
    public func validate(on page:NotePage) throws {
        let bounds = page.physicalMapping.canonical(page.retainedCrop ?? page.physicalMapping.crop)
        guard !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !title.contains("\0"), zoom.isFinite,zoom > 0,
              point.x >= bounds.x,point.x <= bounds.maxX,point.y >= bounds.y,point.y <= bounds.maxY,
              (0...1).contains(alignment.x),(0...1).contains(alignment.y) else { throw NoteError.invalid("书签名称或阅读位置无效") }
    }
    public func position(on page:NotePage) -> ReadingPosition {
        ReadingPosition(pageID:page.id,point:point,alignment:alignment,zoom:zoom).mapped(from:page.physicalMapping,to:page.mapping)
    }
    public func renamed(_ name:String) -> ReadingBookmark {
        ReadingBookmark(id:id,title:name.trimmingCharacters(in:.whitespacesAndNewlines),point:point,alignment:alignment,zoom:zoom)
    }
    public func withID(_ id:UUID) -> ReadingBookmark {
        ReadingBookmark(id:id,title:title,point:point,alignment:alignment,zoom:zoom)
    }
}
