import Foundation

public struct PDFTextHit: Identifiable, Sendable {
    public let pageID: UUID
    public let number, sourceIndex, start, length: Int
    public let alternate: Bool
    public let confidence: Float?
    public let hash, excerpt: String
    public var id: String { pageID.uuidString+"/"+String(start) }
    public init(pageID: UUID, number: Int, hash: String, sourceIndex: Int, range: NSRange, excerpt: String, confidence:Float? = nil,alternate:Bool = false) {
        self.alternate = alternate
        self.confidence = confidence
        self.pageID = pageID; self.number = number; self.hash = hash; self.sourceIndex = sourceIndex
        start = range.location; length = range.length; self.excerpt = excerpt
    }
}

public extension PageMapping {
    func canonical(_ box: PageBox) -> PageBox {
        let a = canonical(Point(box.x,box.y)), b = canonical(Point(box.x+box.width,box.y+box.height))
        return PageBox(x:min(a.x,b.x),y:min(a.y,b.y),width:abs(b.x-a.x),height:abs(b.y-a.y))
    }
}
