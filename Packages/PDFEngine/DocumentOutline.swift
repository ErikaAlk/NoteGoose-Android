import DocumentCore
import Foundation
import PDFKit

public struct NotebookOutline: Sendable {
    public struct Item: Identifiable, Sendable {
        public let id: Int
        public let title: String
        public let depth: Int
        public let pageID: UUID?
        public let pageNumber: Int?
        public let point: Point?
    }
    public struct Source: Identifiable, Sendable {
        public let id: String
        public let firstPage: Int
        public let primary: Bool
        public let items: [Item]
    }

    public static func contents(_ notebook:Notebook,near current:Int,asset:(String)throws->URL) throws -> NotebookContents {
        let pages = Dictionary(uniqueKeysWithValues:notebook.pages.map { ($0.id,$0) })
        var result = notebook.contents?.projected(onto:Set(pages.keys)) ?? NotebookContents(headings:[],sources:[])
        let covered = result.sourcePages ?? [:]
        let completeSources = result.sources.subtracting(covered.keys)
        let sources = try read(notebook,near:current,excluding:completeSources,covered:covered,asset:asset)
        for source in sources {
            for row in source.items {
                result.headings.append(NotebookHeading(title:row.title,depth:row.depth,pageID:row.pageID,
                    point:row.point,mapping:row.pageID.flatMap { pages[$0]?.mapping }))
            }
        }
        var known = covered
        for page in notebook.pages {
            if let hash = notebook.hash(for:page),let index = page.sourceIndex,!completeSources.contains(hash) {
                known[hash,default:[]].insert(index)
            }
        }
        result.sourcePages = known
        result.sources.formUnion(known.keys)
        return result
    }

    public static func read(_ notebook: Notebook, near current: Int, excluding:Set<String> = [], covered:[String:Set<Int>] = [:], asset: (String)throws->URL) throws -> [Source] {
        var keys = [String](), first = [String:Int](), positions = [String:[Int:Int]]()
        for (index,page) in notebook.pages.enumerated() {
            guard let hash = notebook.hash(for:page), let original = page.sourceIndex,!excluding.contains(hash),covered[hash]?.contains(original) != true else { continue }
            if first[hash] == nil { keys.append(hash); first[hash] = index }
            if let other = positions[hash]?[original], abs(other-current) <= abs(index-current) { continue }
            positions[hash,default:[:]][original] = index
        }
        return try keys.compactMap { hash -> Source? in
            try Task.checkCancellation()
            let document = try PDFProtection.semanticDocument(asset(hash))
            guard let root = document.outlineRoot else { return nil }
            var visited = [ObjectIdentifier:PDFOutline](), items = [Item]()
            func visit(_ node: PDFOutline, depth: Int) throws {
                try Task.checkCancellation()
                guard depth < 256, visited[ObjectIdentifier(node)] == nil else { throw NoteError.invalid("PDF 目录过深或包含循环") }
                visited[ObjectIdentifier(node)] = node
                let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination
                let index = destination?.page.flatMap { positions[hash]?[document.index(for:$0)] }
                let page = index.map { notebook.pages[$0] }
                let point = page.flatMap { page in destination.flatMap { page.mapping.destinationPoint($0) } }
                let start = items.count
                let title = node.label?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                items.append(Item(id:start,title:title.isEmpty ? String(localized: "未命名条目") : title,depth:depth,
                                  pageID:page?.id,pageNumber:index.map { $0+1 },point:point))
                for index in 0..<node.numberOfChildren {
                    if let child = node.child(at:index) { try visit(child,depth:depth+1) }
                }
                if page == nil, items.count == start+1 { items.removeLast() }
            }
            for index in 0..<root.numberOfChildren {
                if let child = root.child(at:index) { try visit(child,depth:0) }
            }
            guard !items.isEmpty else { return nil }
            return Source(id:hash,firstPage:(first[hash] ?? 0)+1,primary:hash==notebook.sourceHash,items:items)
        }
    }
}

extension PageMapping {
    func destinationPoint(_ destination: PDFDestination) -> Point? {
        let p = destination.point
        let x = p.x == kPDFDestinationUnspecifiedValue ? crop.x : p.x
        let y = p.y == kPDFDestinationUnspecifiedValue ? crop.y+crop.height : p.y
        let upright = canonical(Point(x,y))
        guard upright.x.isFinite, upright.y.isFinite else { return nil }
        return Point(min(width,max(0,upright.x)),min(height,max(0,upright.y)))
    }
}
