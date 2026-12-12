import CSQLite
import DocumentCore
import Foundation

/// One connection per search session. The TEMP table follows this notebook while the content index is shared.
public actor PDFTextIndex {
    private let db: Database
    private let pages: [NotePage]
    private let isHandwriting: Bool
    public init(root: URL?, document: Notebook,includeScans:Bool = false, handwriting:[UUID:String]? = nil) throws {
        pages = document.pages
        isHandwriting = handwriting != nil
        let name = handwriting != nil ? "ink-search-v3.sqlite" : (includeScans ? "pdf-search-ocr-v1.sqlite" : "pdf-search-v1.sqlite")
        let db = try Database(root?.appendingPathComponent(name))
        if root != nil { try db.run("PRAGMA journal_mode=WAL") }
        else { try db.run("PRAGMA temp_store=MEMORY") }
        try db.transaction {
            try db.run("CREATE TABLE IF NOT EXISTS source_text(id INTEGER PRIMARY KEY,hash TEXT NOT NULL,source INTEGER NOT NULL,body BLOB NOT NULL,UNIQUE(hash,source))")
            try db.run("CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(grams,content='',tokenize='ascii')")
            try db.run("CREATE TABLE IF NOT EXISTS hit_rects(hash TEXT,source INTEGER,start INTEGER,length INTEGER,rects BLOB NOT NULL,PRIMARY KEY(hash,source,start,length))")
            try db.run("CREATE TABLE IF NOT EXISTS ocr_regions(hash TEXT,source INTEGER,spans BLOB NOT NULL,PRIMARY KEY(hash,source))")
            try db.run("CREATE TEMP TABLE selected(position INTEGER PRIMARY KEY,hash TEXT NOT NULL,source INTEGER NOT NULL)")
            try db.run("CREATE INDEX temp.selected_source ON selected(hash,source)")
            for (index,page) in document.pages.enumerated() {
                let hash: String?, source: Int?
                if let handwriting { hash = handwriting[page.id]; source = 0 }
                else { hash = document.hash(for:page); source = page.sourceIndex }
                if let hash, let source {
                    try db.run("INSERT INTO selected VALUES(?,?,?)",[.int(Int64(index)),.text(hash),.int(Int64(source))])
                }
            }
        }
        self.db = db
    }

    private static func grams(_ text: String) -> (singles: Set<String>, pairs: Set<String>) {
        let folded = text.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
        var singles = Set<String>(), pairs = Set<String>(), previous: String?
        for scalar in folded.unicodeScalars {
            let hex = String(scalar.value,radix:16)
            singles.insert("u"+hex)
            if let previous { pairs.insert("g"+previous+"z"+hex) }
            previous = hex
        }
        return (singles,pairs)
    }

    @discardableResult
    public func build(extract: @Sendable (String,Int) async throws -> String,
                      progress: @Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> Int {
        try await buildContent(extract:{ hash,index in IndexedPageText(try await extract(hash,index)) },progress:progress)
    }

    @discardableResult
    public func buildContent(nativeFirst:(@Sendable (String,Int) async throws -> IndexedPageText?)? = nil,
                             extract: @Sendable (String,Int) async throws -> IndexedPageText,
                             progress: @Sendable (Int,Int) async -> Void = { _,_ in }) async throws -> Int {
        let missing = try db.query("""
            SELECT DISTINCT p.hash,p.source FROM selected p LEFT JOIN source_text t
            ON t.hash=p.hash AND t.source=p.source WHERE t.id IS NULL ORDER BY p.hash,p.source
            """) { (String(cString:sqlite3_column_text($0,0)),Int(sqlite3_column_int64($0,1))) }
        await progress(0,missing.count)
        var remaining = missing
        var completed = 0
        func commit(_ content:IndexedPageText,hash:String,page:Int) async throws {
            let body = content.text
            let tokens = Self.grams(body)
            try Task.checkCancellation()
            try db.transaction {
                let ref: [Value] = [.text(hash),.int(Int64(page))]
                if try db.query("SELECT 1 FROM source_text WHERE hash=? AND source=?",ref,read:{ _ in true }).isEmpty {
                    // Data() binds as SQL NULL on some SQLite builds. UTF-8 plus a terminator also represents empty scan pages.
                    try db.run("INSERT INTO source_text(hash,source,body) VALUES(?,?,?)",ref+[.blob(Data(body.utf8)+Data([0]))])
                    let rowID = try db.query("SELECT last_insert_rowid()") { sqlite3_column_int64($0,0) }[0]
                    if !content.regions.isEmpty {
                        try db.run("INSERT INTO ocr_regions VALUES(?,?,?)",ref+[.blob(try PropertyListEncoder().encode(content.regions))])
                    }
                    let terms = tokens.singles.union(tokens.pairs).joined(separator:" ")
                    try db.run("INSERT INTO terms(rowid,grams) VALUES(?,?)",[.int(rowID),.text(terms)])
                }
            }
            completed += 1
            if !content.regions.isEmpty || completed.isMultiple(of:16) || completed == missing.count {
                await progress(completed,missing.count)
            }
        }
        if let nativeFirst {
            remaining = []
            for (hash,page) in missing {
                try Task.checkCancellation()
                if let content = try await nativeFirst(hash,page) {
                    try await commit(content,hash:hash,page:page)
                } else { remaining.append((hash,page)) }
            }
            await progress(completed,missing.count)
        }
        for (hash,page) in remaining {
            try Task.checkCancellation()
            let content = try await extract(hash,page)
            try await commit(content,hash:hash,page:page)
        }
        return missing.count
    }

    public func find(_ query: String, limit: Int = 200) throws -> [PDFTextHit] {
        let needle = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !needle.isEmpty, limit > 0 else { return [] }
        let grams = Self.grams(needle)
        let tokens = grams.pairs.isEmpty ? grams.singles : grams.pairs
        let match = tokens.sorted().prefix(12).joined(separator:" AND ")
        guard !match.isEmpty else { return [] }
        var hits = [PDFTextHit](), position = -1
        while hits.count < limit {
            try Task.checkCancellation()
            let batch = try db.query("""
                SELECT p.position,t.hash,t.source,t.body FROM terms JOIN source_text t ON t.id=terms.rowid
                JOIN selected p ON p.hash=t.hash AND p.source=t.source WHERE terms MATCH ? AND p.position>?
                ORDER BY p.position LIMIT 24
                """,[.text(match),.int(Int64(position))]) { row in
                    (Int(sqlite3_column_int64(row,0)),String(cString:sqlite3_column_text(row,1)),Int(sqlite3_column_int64(row,2)),
                     String(decoding:Database.data(row,3).dropLast(),as:UTF8.self) as NSString)
                }
            if batch.isEmpty { break }
            for (slot,hash,index,body) in batch {
                position = slot
                var spans = [SearchTextRegion]()
                if isHandwriting, let data = try db.query("SELECT spans FROM ocr_regions WHERE hash=? AND source=?",
                        [.text(hash),.int(Int64(index))],read:{ Database.data($0) }).first {
                    spans = try PropertyListDecoder().decode([SearchTextRegion].self,from:data)
                }
                var matchedLines = Set<PageBox>()
                var offset = 0
                while hits.count < limit, offset < body.length {
                    let range = body.range(of:needle,options:[.caseInsensitive,.widthInsensitive],range:NSRange(location:offset,length:body.length-offset))
                    guard range.location != NSNotFound, range.length > 0 else { break }
                    let line = body.lineRange(for:range)
                    let start = max(line.location,range.location-32)
                    let end = min(NSMaxRange(line),NSMaxRange(range)+72)
                    let context = body.rangeOfComposedCharacterSequences(for:NSRange(location:start,length:end-start))
                    let span = spans.first { $0.start <= range.location && NSMaxRange(range) <= $0.start+$0.length }
                    if isHandwriting, span.map({ !matchedLines.insert($0.source).inserted }) ?? true {
                        offset = NSMaxRange(range)
                        continue
                    }
                    let excerpt = span.map { body.substring(with:NSRange(location:$0.start,length:$0.length)) } ?? body.substring(with:context).trimmingCharacters(in:.whitespacesAndNewlines)
                    hits.append(PDFTextHit(pageID:pages[slot].id,number:slot+1,hash:hash,sourceIndex:index,
                                           range:range,excerpt:excerpt,confidence:span?.confidence,alternate:span?.alternate == true))
                    offset = NSMaxRange(range)
                }
                if hits.count == limit { break }
            }
        }
        return hits
    }

    public func boxes(for hit: PDFTextHit, load: @Sendable (PDFTextHit) async throws -> [PageBox]) async throws -> [PageBox] {
        try Task.checkCancellation()
        // Editing can preserve both page UUID and position while changing its recognition digest.
        guard hit.number > 0, hit.number <= pages.count, pages[hit.number-1].id == hit.pageID,
              hit.start >= 0, hit.length > 0, hit.length <= Int.max - hit.start,
              try db.query("SELECT 1 FROM selected WHERE position=? AND hash=? AND source=?",
                           [.int(Int64(hit.number-1)),.text(hit.hash),.int(Int64(hit.sourceIndex))],
                           read:{ _ in true }).first == true else { throw NoteError.invalid("搜索结果的页面已变化") }
        let key: [Value] = [.text(hit.hash),.int(Int64(hit.sourceIndex)),.int(Int64(hit.start)),.int(Int64(hit.length))]
        let query = "SELECT rects FROM hit_rects WHERE hash=? AND source=? AND start=? AND length=?"
        let cached = try db.query(query,key,read:{ Database.data($0) }).first.flatMap {
            try? PropertyListDecoder().decode([PageBox].self,from:$0)
        }
        let boxes: [PageBox]
        if let cached, !cached.isEmpty { boxes = cached }
        else {
            let encoded = try db.query("SELECT spans FROM ocr_regions WHERE hash=? AND source=?",Array(key.prefix(2)),read:{ Database.data($0) }).first
            let spans = try encoded.map { try PropertyListDecoder().decode([SearchTextRegion].self,from:$0) } ?? []
            let matches = spans.filter { $0.start < hit.start+hit.length && hit.start < $0.start+$0.length }.map(\.source)
            if matches.isEmpty { boxes = try await load(hit) } else { boxes = matches }
            try Task.checkCancellation()
            if !boxes.isEmpty {
                try db.run("INSERT OR REPLACE INTO hit_rects VALUES(?,?,?,?,?)",key+[.blob(try PropertyListEncoder().encode(boxes))])
            }
        }
        return isHandwriting ? boxes : boxes.map(pages[hit.number-1].mapping.canonical)
    }
}
