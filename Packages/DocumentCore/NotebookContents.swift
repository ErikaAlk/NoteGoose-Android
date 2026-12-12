import Foundation

public struct NotebookHeading: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var depth: Int
    public var pageID: UUID?
    public var point: Point?
    public var mapping: PageMapping?

    public init(id:UUID = UUID(),title:String,depth:Int,pageID:UUID?,point:Point? = nil,mapping:PageMapping? = nil) {
        self.id = id; self.title = title; self.depth = depth; self.pageID = pageID
        self.point = point; self.mapping = mapping
    }

    public func position(on page:NotePage) -> Point? {
        guard page.id == pageID,let point else { return nil }
        let p = mapping.map { page.mapping.canonical($0.source(point)) } ?? point
        return Point(max(0,min(page.mapping.width,p.x)),max(0,min(page.mapping.height,p.y)))
    }
}

public struct NotebookContents: Codable, Equatable, Sendable {
    public var headings: [NotebookHeading]
    public var sources: Set<String>
    public var sourcePages: [String:Set<Int>]?
    public init(headings:[NotebookHeading],sources:Set<String>,sourcePages:[String:Set<Int>]? = nil) {
        self.headings = headings; self.sources = sources; self.sourcePages = sourcePages
    }

    public func validate() throws {
        var ids = Set<UUID>(),lastDepth = -1
        for item in headings {
            guard ids.insert(item.id).inserted, (0..<256).contains(item.depth),item.depth <= lastDepth+1,
                  !item.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  !item.title.contains("\0"),item.point.map({ $0.x.isFinite && $0.y.isFinite }) ?? true else {
                throw NoteError.invalid("目录标题、层级或位置无效")
            }
            if let mapping = item.mapping { _ = try PageMapping(crop:mapping.crop,rotation:mapping.rotation) }
            lastDepth = item.depth
        }
    }

    /// Keep group headings above surviving descendants and discard unreachable leaves.
    public func projected(onto pageIDs:Set<UUID>,remapping:[UUID:UUID]? = nil) -> Self {
        var available = [NotebookHeading]()
        for var row in headings.reversed() {
            let hasChildren = (available.last?.depth ?? -1) > row.depth
            if let id = row.pageID,pageIDs.contains(id) {
                if let remapping { row.pageID = remapping[id] }
            } else {
                guard hasChildren else { continue }
                row.pageID = nil; row.point = nil; row.mapping = nil
            }
            if remapping != nil { row.id = UUID() }
            available.append(row)
        }
        return Self(headings:available.reversed(),sources:sources,sourcePages:sourcePages)
    }

    public func parent(of id:UUID) -> UUID? {
        guard let i = headings.firstIndex(where:{ $0.id == id }),headings[i].depth > 0 else { return nil }
        return headings[..<i].last(where:{ $0.depth == headings[i].depth-1 })?.id
    }

    public func children(of parent:UUID?) -> [UUID] {
        guard let parent else { return headings.filter { $0.depth == 0 }.map(\.id) }
        guard let i = headings.firstIndex(where:{ $0.id == parent }) else { return [] }
        return headings[subtree(at:i)].filter { $0.depth == headings[i].depth+1 }.map(\.id)
    }

    public mutating func move(_ id:UUID,under parent:UUID?,at slot:Int) throws {
        guard let i = headings.firstIndex(where:{ $0.id == id }) else { throw NoteError.invalid("目录条目已不存在") }
        let range = subtree(at:i)
        let block = Array(headings[range])
        var remaining = self
        remaining.headings.removeSubrange(range)
        let nextDepth:Int, end:Int
        if let parent {
            guard let p = remaining.headings.firstIndex(where:{ $0.id == parent }) else { throw NoteError.invalid("不能将章节移入自身或子章节") }
            nextDepth = remaining.headings[p].depth+1
            end = remaining.subtree(at:p).upperBound
        } else { nextDepth = 0; end = remaining.headings.count }
        let siblings = remaining.children(of:parent)
        guard (0...siblings.count).contains(slot) else { throw NoteError.invalid("同级位置无效") }
        let destination = slot == siblings.count ? end : remaining.headings.firstIndex(where:{ $0.id == siblings[slot] })!
        let shifted = block.map { item in
            var moved = item; moved.depth += nextDepth-block[0].depth; return moved
        }
        remaining.headings.insert(contentsOf:shifted,at:destination)
        try remaining.validate()
        self = remaining
    }

    public func subtree(at i:Int) -> Range<Int> {
        var end = i+1
        while end < headings.count && headings[end].depth > headings[i].depth { end += 1 }
        return i..<end
    }
}
