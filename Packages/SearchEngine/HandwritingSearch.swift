import DocumentCore
import Foundation
import Persistence

public enum HandwritingSearch {
    /// Keep spaces in English words and phrases. Vision sometimes inserts spaces between Han characters.
    static func searchableLine(_ line:String) -> String {
        var result = "", whitespace = ""
        func han(_ c:Character?) -> Bool { c?.unicodeScalars.first?.properties.isIdeographic == true }
        for c in line {
            if c.isWhitespace { whitespace.append(c); continue }
            if !(han(result.last) && han(c)) { result += whitespace }
            whitespace = ""
            result.append(c)
        }
        return result
    }

    public static func prepare(store:NotebookStore, document:Notebook, root:URL?,
                               progress:@Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> PDFTextIndex {
        let (current,revision) = try await store.searchDocument(document.id)
        guard current.pages == document.pages else { throw NoteError.invalid("搜索结果的页面已变化") }
        let keys = try await digests(store:store,document:document)
        let index = try await prepare(store:store,document:document,root:root,keys:keys,progress:progress)
        guard try await store.searchRevision(of:document.id) == revision else { throw NoteError.invalid("笔迹已变化，请重新搜索") }
        return index
    }

    static func digests(store:NotebookStore,document:Notebook) async throws -> [UUID:String] {
        let populated = try await store.pagesWithInk(in:document.id)
        var keys = [UUID:String]()
        for page in document.pages where populated.contains(page.id) {
            try Task.checkCancellation()
            keys[page.id] = try await store.handwritingDigest(on:page)
        }
        return keys
    }

    static func prepare(store:NotebookStore,document:Notebook,root:URL?,keys:[UUID:String],
                        progress:@Sendable (Int,Int) async -> Void) async throws -> PDFTextIndex {
        let snapshot = Dictionary(document.pages.compactMap { page in keys[page.id].map { ($0,page) } },
                                  uniquingKeysWith:{ first,_ in first })
        let index = try PDFTextIndex(root:root,document:document,handwriting:keys)
        let reader = HandwritingReader()
        try await index.buildContent(extract:{ digest,_ in
            guard let page = snapshot[digest] else { throw NoteError.invalid("笔迹索引缺少源页") }
            let strokes = try await store.strokesForRecognition(on:page,digest:digest)
            let lines = try await reader.lines(in:strokes,mapping:page.mapping)
            var text = "", regions = [SearchTextRegion](), offset = 0
            func append(_ reading:String,box:PageBox,confidence:Float,alternate:Bool = false) {
                let value = searchableLine(reading)
                guard !value.isEmpty else { return }
                if !text.isEmpty { text.append("\n"); offset += 1 }
                let length = value.utf16.count
                regions.append(SearchTextRegion(start:offset,length:length,source:box,confidence:confidence,alternate:alternate))
                text += value
                offset += length
            }
            for line in lines {
                append(line.text,box:line.box,confidence:line.confidence)
                if let alt = line.alternate { append(alt.text,box:line.box,confidence:alt.confidence,alternate:true) }
            }
            return IndexedPageText(text,regions:regions)
        },progress:progress)
        return index
    }

    public static func locate(_ hit:PDFTextHit, in document:UUID,store:NotebookStore,index:PDFTextIndex) async throws -> [PageBox] {
        let note = try await store.notebook(document)
        guard let page = note.pages.first(where:{ $0.id == hit.pageID }),
              try await store.handwritingDigest(on:page) == hit.hash else { throw NoteError.invalid("笔迹已变化，请重新搜索") }
        return try await index.boxes(for:hit) { _ in throw NoteError.invalid("识别结果缺少页内位置") }
    }
}
