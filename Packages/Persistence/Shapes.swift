import Foundation
import DocumentCore

extension NotebookStore {
    public func shapes(on page: UUID) throws -> [PageShape] {
        try db.query("SELECT payload FROM page_shapes WHERE page=? ORDER BY rowid",[.text(page.uuidString)]) {
            try decoder.decode(PageShape.self,from:Database.data($0))
        }
    }

    func shapeObject(_ id: UUID,on page: UUID) throws -> PageShape? {
        try db.query("SELECT payload FROM page_shapes WHERE id=? AND page=?",[.text(id.uuidString),.text(page.uuidString)]) {
            try decoder.decode(PageShape.self,from:Database.data($0))
        }.first
    }

    func insertShape(_ shape: PageShape,on page: UUID) throws {
        try db.run("INSERT INTO page_shapes(id,page,payload) VALUES(?,?,?)",[
            .text(shape.id.uuidString),.text(page.uuidString),.blob(try encoder.encode(shape))])
    }
}
