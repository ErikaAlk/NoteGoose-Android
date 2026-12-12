import Foundation

public struct LayerRef: Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case image, shape, ink, text }
    public let kind: Kind
    public let id: UUID
    public init(_ kind: Kind, _ id: UUID) { self.kind = kind; self.id = id }
}

public enum PageObject: Codable, Equatable, Sendable {
    case image(PageImage), shape(PageShape), ink(Stroke), text(TextBox)

    public var ref: LayerRef {
        switch self {
        case .image(let value): return LayerRef(.image,value.id)
        case .shape(let value): return LayerRef(.shape,value.id)
        case .ink(let value): return LayerRef(.ink,value.id)
        case .text(let value): return LayerRef(.text,value.id)
        }
    }

    public var title: String {
        switch self {
        case .image: return String(localized: "图片")
        case .shape(let shape): return shape.kind.title
        case .ink: return String(localized: "笔迹")
        case .text(let box): return String(localized: "文字 · ") + String(box.text.prefix(16)).replacingOccurrences(of:"\n",with:" ")
        }
    }
}

public enum LayerMove: String, CaseIterable, Codable, Sendable {
    case up, down, front, back
    public var title: String {
        switch self { case .up: return String(localized: "上移一层"); case .down: return String(localized: "下移一层"); case .front: return String(localized: "置顶"); case .back: return String(localized: "置底") }
    }
    public func destination(from index: Int, count: Int) -> Int {
        switch self {
        case .up: return min(count-1,index+1)
        case .down: return max(0,index-1)
        case .front: return count-1
        case .back: return 0
        }
    }
}

extension PageContent {
    public var objects: [PageObject] {
        let legacy = images.map(PageObject.image) + shapes.map(PageObject.shape) + strokes.map(PageObject.ink) + textBoxes.map(PageObject.text)
        guard !layerOrder.isEmpty else { return legacy }
        var remaining = Dictionary(uniqueKeysWithValues:legacy.map { ($0.ref,$0) })
        let ordered = layerOrder.compactMap { remaining.removeValue(forKey:$0) }
        return ordered + legacy.filter { remaining[$0.ref] != nil }
    }
}
