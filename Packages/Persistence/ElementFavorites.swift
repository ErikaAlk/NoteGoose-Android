import CSQLite
import DocumentCore
import Foundation

public struct ElementFavorite: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let count: Int
}

extension NotebookStore {
    public func elementFavorites() throws -> [ElementFavorite] {
        try db.query("SELECT id,name,count FROM element_favorites ORDER BY rowid DESC") { row in
            guard let id = UUID(uuidString:String(cString:sqlite3_column_text(row,0))) else {
                throw NoteError.invalid("元素收藏标识无效")
            }
            return ElementFavorite(id:id,name:String(cString:sqlite3_column_text(row,1)),count:Int(sqlite3_column_int64(row,2)))
        }
    }

    public func saveElement(named input: String,document: UUID,page: UUID,refs: [LayerRef]) throws -> ElementFavorite {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { throw NoteError.invalid("请输入元素名称") }
        return try db.transaction {
            guard try db.query("SELECT 1 FROM pages JOIN library USING(doc) WHERE pages.id=? AND doc=? AND trashed=0",
                               [.text(page.uuidString),.text(document.uuidString)],read:{ _ in true }).first == true else {
                throw NoteError.invalid("收藏来源页面已变化")
            }
            let objects = try selectedObjects(refs,on:page)
            let favorite = ElementFavorite(id:UUID(),name:name,count:objects.count)
            try db.run("INSERT INTO element_favorites(id,name,count,payload) VALUES(?,?,?,?)",
                       [.text(favorite.id.uuidString),.text(name),.int(Int64(objects.count)),.blob(try encoder.encode(objects))])
            return favorite
        }
    }

    public func removeElement(_ id: UUID) throws {
        try db.run("DELETE FROM element_favorites WHERE id=?",[.text(id.uuidString)])
    }

    public func elementObjects(_ id: UUID) throws -> [PageObject] {
        guard let data = try db.query("SELECT payload FROM element_favorites WHERE id=?",[.text(id.uuidString)],
                                      read:{ Database.data($0) }).first else { throw NoteError.invalid("收藏的元素已移除") }
        return try decoder.decode([PageObject].self,from:data)
    }

    func elementCopies(_ id: UUID,on mapping: PageMapping) throws -> [PageObject] {
        try ObjectSelection(elementObjects(id)).copies(on:mapping)
    }
}
