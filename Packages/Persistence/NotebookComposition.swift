import DocumentCore
import Foundation

extension NotebookStore {
    /// Both split results must share the same page map so that links crossing the partition remain usable.
    public func compose(_ request:NotebookComposition,expected:[Notebook],folder:UUID?) throws -> [Notebook] {
        try db.transaction {
            let books = try request.sources.map(notebook)
            guard books == expected, Set(request.sources).count == books.count else {
                throw NoteError.invalid("所选笔记本已改变，请重新选择")
            }
            typealias SourcePage = (book:Notebook,page:NotePage)
            let parts:[(title:String,pages:[SourcePage])]
            switch request {
            case let .merge(_,title):
                guard books.count > 1 else { throw NoteError.invalid("请至少选择两本笔记") }
                parts = [(title,books.flatMap { book in book.pages.map { (book,$0) } })]
            case let .split(_,selected,first,second):
                let source = books[0], ids = Set(selected)
                let picked = source.pages.filter { ids.contains($0.id) }
                let rest = source.pages.filter { !ids.contains($0.id) }
                guard !picked.isEmpty,!rest.isEmpty,picked.count == selected.count else { throw NoteError.invalid("拆分后的两本笔记都需要页面") }
                parts = [(first,picked.map { (source,$0) }),(second,rest.map { (source,$0) })]
            }
            let pageMap = Dictionary(uniqueKeysWithValues:books.flatMap { $0.pages.map { ($0.id,UUID()) } })
            var checked = Set<URL>()
            func verify(_ url:URL,hash:String) throws {
                if checked.insert(url).inserted, try Self.hash(url) != hash { throw NoteError.invalid(String(localized: "原件 SHA-256 不符：\(url.lastPathComponent)")) }
            }
            var results:[Notebook] = []
            for part in parts {
                let title = part.title.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !title.isEmpty,!title.contains("\0") else { throw NoteError.invalid("请输入笔记本名称") }
                let pages = try part.pages.map { book,original in
                    let hash = book.hash(for:original)
                    if let hash { try verify(asset(hash),hash:hash) }
                    return NotePage(id:pageMap[original.id]!,mapping:original.mapping,sourceIndex:original.sourceIndex,
                        hasSourceAnnotations:original.hasSourceAnnotations,template:original.template,assetHash:hash,
                        originalMapping:original.originalMapping,retainedCrop:original.retainedCrop).withBookmarks((original.bookmarks ?? []).map { $0.withID(UUID()) })
                }
                var combined:NotebookContents?
                let included = Set(part.pages.map { $0.page.id })
                for book in books {
                    guard let contents = book.contents,book.pages.contains(where:{ included.contains($0.id) }) else { continue }
                    let selection = contents.projected(onto:included,remapping:pageMap)
                    if combined == nil { combined = selection }
                    else if var accumulated = combined {
                        let complete = accumulated.sources.subtracting((accumulated.sourcePages ?? [:]).keys)
                            .union(selection.sources.subtracting((selection.sourcePages ?? [:]).keys))
                        var indices = accumulated.sourcePages ?? [:]
                        indices.merge(selection.sourcePages ?? [:]) { $0.union($1) }
                        for hash in complete { indices.removeValue(forKey:hash) }
                        accumulated.headings += selection.headings
                        accumulated.sources.formUnion(selection.sources)
                        accumulated.sourcePages = indices
                        combined = accumulated
                    }
                }
                let result = Notebook(title:title,sourceHash:nil,pages:pages,contents:combined)
                try insert(result,folder:folder)
                for hash in Set(pages.compactMap(\.assetHash)) {
                    try db.run("INSERT INTO document_assets(doc,hash) VALUES(?,?)",[.text(result.id.uuidString),.text(hash)])
                }
                var objectMap:[UUID:UUID] = [:]
                for (source,copy) in zip(part.pages,pages) {
                    try Task.checkCancellation()
                    for image in try images(on:source.page.id) { try verify(imageURL(image.resource.hash),hash:image.resource.hash) }
                    let ids = try copyObjects(from:source.page.id,to:copy.id,pageMap:pageMap)
                    objectMap.merge(ids) { first,_ in first }
                }
                let includedPages = Set(part.pages.map { $0.page.id })
                for book in books {
                    for tag in try tags(for:book.id) { try insertTag(tag,into:result.id) }
                    for clip in try audioClips(in:book.id) {
                        let all = try audioCues(for:clip.id)
                        let included = all.filter { includedPages.contains($0.page) }
                        guard all.isEmpty || !included.isEmpty else { continue }
                        try verify(audioURL(clip.resource.hash),hash:clip.resource.hash)
                        let clone = DocumentAudio(name:clip.name,resource:clip.resource)
                        try insertClip(clone,in:result.id)
                        for cue in included {
                            let stroke = cue.stroke.flatMap { objectMap[$0] }
                            try insertCue(AudioCue(id:UUID(),page:pageMap[cue.page]!,stroke:stroke,
                                time:AudioStamp(clip:clone.id,offsetMS:cue.time.offsetMS)))
                        }
                    }
                }
                results.append(result)
            }
            return results
        }
    }
}
