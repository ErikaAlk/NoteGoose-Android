import Foundation

public struct SearchTextRegion: Codable, Sendable {
    public let start,length: Int
    public let source: PageBox
    public let alternate: Bool?
    public let confidence: Float?
    public init(start:Int,length:Int,source:PageBox,confidence:Float? = nil,alternate:Bool? = nil) {
        self.alternate = alternate; self.confidence = confidence; self.start = start; self.length = length; self.source = source }
}

public struct IndexedPageText: Sendable {
    public let text: String
    public let regions: [SearchTextRegion]
    public init(_ text:String,regions:[SearchTextRegion] = []) { self.text = text; self.regions = regions }
}
