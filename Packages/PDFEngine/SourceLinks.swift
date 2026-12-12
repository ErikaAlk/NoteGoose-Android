import DocumentCore
import Foundation
import PDFKit

public enum NotebookLink: Equatable, Sendable {
    case page(UUID,Point?)
    case web(URL)

    public static func at(_ point: Point, on pageID: UUID, in book: Notebook, asset: (String)->URL) throws -> Self? {
        guard let current = book.pages.firstIndex(where:{ $0.id == pageID }) else { return nil }
        let page = book.pages[current]
        guard let hash = book.hash(for:page), let sourceIndex = page.sourceIndex else { return nil }
        let document = try PDFProtection.semanticDocument(asset(hash))
        guard let source = document.page(at:sourceIndex) else {
            throw NoteError.invalid("无法读取原件的链接")
        }
        let p = page.mapping.source(point)
        guard let annotation = source.annotation(at:CGPoint(x:p.x,y:p.y)), annotation.type == "Link" else { return nil }
        if let dest = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination, let target = dest.page {
            let index = document.index(for:target)
            let candidates = book.pages.indices.filter { book.pages[$0].sourceIndex == index && book.hash(for:book.pages[$0]) == hash }
            guard let i = candidates.min(by:{ abs($0-current)<abs($1-current) }) else {
                throw NoteError.invalid("链接的目标页不在当前笔记本中")
            }
            return .page(book.pages[i].id,book.pages[i].mapping.destinationPoint(dest))
        }
        if let url = (annotation.action as? PDFActionURL)?.url ?? annotation.url,
           let scheme = url.scheme?.lowercased(), ["https","http"].contains(scheme), url.host?.isEmpty == false {
            return .web(url)
        }
        throw NoteError.invalid("此 PDF 链接使用了尚不支持的动作")
    }
}
