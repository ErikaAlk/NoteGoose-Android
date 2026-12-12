import CryptoKit
import CSQLite
import DocumentCore
import Foundation

extension NotebookStore {
    /// The page list and the key for the digest cache must refer to the same commit.
    package func searchDocument(_ id:UUID) throws -> (Notebook, Int64) {
        try db.transaction(write:false) {
            try (notebook(id), searchRevision(of:id))
        }
    }

    public func searchRevision(of document:UUID) throws -> Int64 {
        guard let value = try db.query("SELECT revision FROM docs JOIN library ON doc=id WHERE id=? AND trashed=0",
                                       [.text(document.uuidString)],read:{ sqlite3_column_int64($0,0) }).first else {
            throw NoteError.invalid("找不到笔记本")
        }
        return value
    }

    public func pagesWithInk(in document:UUID) throws -> Set<UUID> {
        Set(try db.query("SELECT DISTINCT pages.id FROM pages JOIN strokes ON strokes.page=pages.id WHERE doc=?",
                         [.text(document.uuidString)]) { row in
            guard let id = UUID(uuidString:String(cString:sqlite3_column_text(row,0))) else { throw NoteError.invalid("页面标识损坏") }
            return id
        })
    }

    /// Feed committed bytes directly to the digest. The recognition pass decodes
    /// those very same bytes so concurrent edits cannot poison a cache entry.
    private func readHandwriting(_ page:NotePage, decode:Bool) throws -> (String,[Stroke]) {
        var digest = SHA256(), strokes = [Stroke]()
        digest.update(data:Data("\(page.mapping.width),\(page.mapping.height);".utf8))
        _ = try db.query("SELECT payload FROM strokes WHERE page=? ORDER BY id",[.text(page.id.uuidString)]) { row in
            try Task.checkCancellation()
            let payload = Database.data(row)
            withUnsafeBytes(of:UInt64(payload.count).bigEndian) { digest.update(bufferPointer:$0) }
            digest.update(data:payload)
            if decode { strokes.append(try decoder.decode(Stroke.self,from:payload)) }
        }
        return (digest.finalize().map { String(format:"%02x",$0) }.joined(),strokes)
    }

    public func handwritingDigest(on page:NotePage) throws -> String {
        try readHandwriting(page,decode:false).0
    }

    public func strokesForRecognition(on page:NotePage, digest:String) throws -> [Stroke] {
        let (current,strokes) = try readHandwriting(page,decode:true)
        guard current == digest else { throw NoteError.invalid("笔迹已变化，请重新搜索") }
        return strokes
    }
}
