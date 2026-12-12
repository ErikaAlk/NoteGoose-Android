import DocumentCore
import Foundation
import PDFEngine
import Persistence

public struct LibraryTextHit: Identifiable, Sendable {
    public enum Source: Sendable {
        case pdf(PDFTextHit)
        case handwriting(PDFTextHit)
        case text(UUID)
        case bookmark(UUID)
    }

    public let document, page: UUID
    public let number: Int
    public let excerpt: String
    public let source: Source
    public var id: String {
        switch source {
        case .handwriting(let hit): return document.uuidString+"/ink/"+hit.id
        case .pdf(let hit): return document.uuidString+"/pdf/"+hit.id
        case .text(let id): return document.uuidString+"/text/"+id.uuidString
        case .bookmark(let id): return document.uuidString+"/bookmark/"+id.uuidString
        }
    }
    public var label: String {
        switch source { case .handwriting: return String(localized: "手写笔记"); case .pdf: return String(localized: "PDF 正文"); case .text: return String(localized: "文字框"); case .bookmark: return String(localized: "书签") }
    }
}

public struct LibrarySearchDestination: Sendable {
    public let page: UUID
    public let boxes: [PageBox]
    public let bookmark: ReadingPosition?
}

public actor LibrarySearch {
    private let store: NotebookStore
    private let native: SourceTextReader
    private let scan: ScanTextReader

    // A query change never re-reads stroke blobs for an unchanged notebook.
    // Keep only hashes here, avoiding an open SQLite connection for every book.
    private var inkKeys = [UUID:(revision:Int64,keys:[UUID:String])]()

    private func inkIndex(for note:Notebook,revision:Int64,rights:PDFPermissions,
                          progress:@Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> PDFTextIndex? {
        let keys: [UUID:String]
        if let saved = inkKeys[note.id], saved.revision == revision {
            keys = saved.keys
        } else {
            keys = try await HandwritingSearch.digests(store:store,document:note)
            guard try await store.searchRevision(of:note.id) == revision else { throw NoteError.invalid("笔迹已变化，请重新搜索") }
            inkKeys[note.id] = (revision,keys)
        }
        guard !keys.isEmpty else { return nil }
        return try await HandwritingSearch.prepare(store:store,document:note,root:rights.encrypted ? nil : store.root,
                                                   keys:keys,progress:progress)
    }

    public init(store: NotebookStore) {
        self.store = store
        native = SourceTextReader(asset:{ store.asset($0) })
        scan = ScanTextReader(asset:{ store.asset($0) })
    }

    private func permissions(_ note: Notebook) throws -> PDFPermissions {
        var rights = PDFPermissions.unrestricted
        for hash in Set(note.pages.compactMap(note.hash(for:))) {
            try Task.checkCancellation()
            rights = try rights.combined(with:PDFProtection.permissions(store.asset(hash)))
        }
        return rights
    }

    public func findHandwriting(in id:UUID,query:String,limit:Int) async throws -> [LibraryTextHit] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty,limit > 0 else { return [] }
        let (note,revision) = try await store.searchDocument(id)
        let rights = try permissions(note)
        guard rights.copy else { return [] }
        let hits = try await handwritingMatches(in:note,revision:revision,rights:rights,term:term,limit:limit)
        try await validate(id,revision:revision)
        return hits
    }

    private func validate(_ id:UUID,revision:Int64) async throws {
        try Task.checkCancellation()
        guard try await store.searchRevision(of:id) == revision else { throw NoteError.invalid("此结果已变化，请重新搜索") }
    }

    private func handwritingMatches(in note:Notebook,revision:Int64,rights:PDFPermissions,term:String,limit:Int,
                                    progress:@Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> [LibraryTextHit] {
        guard let ink = try await inkIndex(for:note,revision:revision,rights:rights,progress:progress) else { return [] }
        return try await ink.find(term,limit:limit).map {
            LibraryTextHit(document:note.id,page:$0.pageID,number:$0.number,excerpt:$0.excerpt,source:.handwriting($0))
        }
    }

    public func find(in id: UUID, query: String, scans: Bool = true, handwriting:Bool = false, limit: Int,
                     progress: @Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> [LibraryTextHit] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !term.isEmpty, limit > 0 else { return [] }
        let (note,revision) = try await store.searchDocument(id)
        let rights = try permissions(note)
        let numbers = Dictionary(uniqueKeysWithValues:note.pages.enumerated().map { ($1.id,$0+1) })
        var hits = [LibraryTextHit]()
        for (i,page) in note.pages.enumerated() {
            try Task.checkCancellation()
            for b in page.bookmarks ?? [] where b.title.range(of:term,options:[.caseInsensitive,.widthInsensitive]) != nil {
                hits.append(LibraryTextHit(document:id,page:page.id,number:i+1,excerpt:b.title,source:.bookmark(b.id)))
                if hits.count == limit {
                    try await validate(id,revision:revision)
                    return hits
                }
            }
        }
        let boxes = try await store.searchTextBoxes(in:id,matching:term,limit:limit-hits.count)
        for (page,box) in boxes {
            guard let number = numbers[page],
                  let match = box.text.range(of:term,options:[.caseInsensitive,.widthInsensitive]) else { continue }
            let start = box.text.index(match.lowerBound,offsetBy:-18,limitedBy:box.text.startIndex) ?? box.text.startIndex
            let end = box.text.index(match.upperBound,offsetBy:28,limitedBy:box.text.endIndex) ?? box.text.endIndex
            hits.append(LibraryTextHit(document:id,page:page,number:number,excerpt:String(box.text[start..<end]),source:.text(box.id)))
        }
        if handwriting, rights.copy, hits.count < limit {
            hits += try await handwritingMatches(in:note,revision:revision,rights:rights,term:term,limit:limit-hits.count,progress:progress)
        }
        if rights.copy, hits.count < limit, note.pages.contains(where:{ $0.sourceIndex != nil }) {
            let index = try PDFTextIndex(root:rights.encrypted ? nil : store.root,document:note,includeScans:scans)
            try await preparePDF(index,scans:scans,progress:progress)
            for h in try await index.find(term,limit:limit-hits.count) {
                hits.append(LibraryTextHit(document:id,page:h.pageID,number:h.number,excerpt:h.excerpt,source:.pdf(h)))
            }
        }
        try await validate(id,revision:revision)
        return hits
    }

    private func preparePDF(_ index:PDFTextIndex,scans:Bool,progress:@Sendable (Int,Int) async -> Void = { _,_ in }) async throws {
        if scans { try await scan.prepare(index,progress:progress) }
        else { _ = try await index.build(extract:{ [native] in try await native.text(hash:$0,index:$1) },progress:progress) }
    }

    public func locate(_ hit: LibraryTextHit, query: String, scans: Bool = true) async throws -> LibrarySearchDestination {
        let (note,revision) = try await store.searchDocument(hit.document)
        let rights = try permissions(note)
        let stale = NoteError.invalid("此结果已变化，请重新搜索")
        guard let i = note.pages.firstIndex(where:{ $0.id == hit.page }) else { throw stale }
        let page = note.pages[i]
        switch hit.source {
        case .bookmark(let id):
            guard let b = page.bookmarks?.first(where:{ $0.id == id }),
                  b.title.range(of:query,options:[.caseInsensitive,.widthInsensitive]) != nil else { throw stale }
            return LibrarySearchDestination(page:page.id,boxes:[],bookmark:b.position(on:page))
        case .text(let id):
            guard let box = try await store.textBoxes(on:page.id).first(where:{ $0.id == id }),
                  box.text.range(of:query,options:[.caseInsensitive,.widthInsensitive]) != nil else { throw stale }
            try await validate(note.id,revision:revision)
            return LibrarySearchDestination(page:page.id,boxes:[box.frame.rotatedBounds(box.rotation)],bookmark:nil)
        case .handwriting(let h):
            guard rights.copy else { throw stale }
            guard let index = try await inkIndex(for:note,revision:revision,rights:rights) else { throw stale }
            let current = PDFTextHit(pageID:page.id,number:i+1,hash:h.hash,sourceIndex:h.sourceIndex,
                                     range:NSRange(location:h.start,length:h.length),excerpt:h.excerpt)
            let boxes = try await HandwritingSearch.locate(current,in:note.id,store:store,index:index)
            try await validate(note.id,revision:revision)
            return LibrarySearchDestination(page:page.id,boxes:boxes,bookmark:nil)
        case .pdf(let h):
            guard rights.copy, note.hash(for:page)==h.hash, page.sourceIndex==h.sourceIndex else { throw stale }
            let index = try PDFTextIndex(root:rights.encrypted ? nil : store.root,document:note,includeScans:scans)
            if rights.encrypted {
                // Encrypted text and recognition regions live only for this operation.
                try await preparePDF(index,scans:scans)
            }
            let current = PDFTextHit(pageID:page.id,number:i+1,hash:h.hash,sourceIndex:h.sourceIndex,
                                     range:NSRange(location:h.start,length:h.length),excerpt:h.excerpt)
            let boxes = try await index.boxes(for:current) { [native] in try await native.rectangles(for:$0) }
            try await validate(note.id,revision:revision)
            return LibrarySearchDestination(page:page.id,boxes:boxes,bookmark:nil)
        }
    }
}
