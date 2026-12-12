import CSQLite
import DocumentCore
import Foundation

extension NotebookStore {
    func layerSlots(_ page: UUID) throws -> [LayerRef] {
        try db.query("SELECT kind,object FROM page_layers WHERE page=? ORDER BY position",[.text(page.uuidString)]) { row in
            guard let kind = LayerRef.Kind(rawValue:String(cString:sqlite3_column_text(row,0))),
                  let id = UUID(uuidString:String(cString:sqlite3_column_text(row,1))) else { throw NoteError.invalid("图层记录无效") }
            return LayerRef(kind,id)
        }
    }

    func setLayerSlots(_ slots: [LayerRef], on page: UUID) throws {
        let key = Value.text(page.uuidString)
        try db.run("DELETE FROM page_layers WHERE page=?",[key])
        for (index,ref) in slots.enumerated() {
            try db.run("INSERT INTO page_layers VALUES(?,?,?,?)",[key,.text(ref.kind.rawValue),.text(ref.id.uuidString),.int(Int64(index))])
        }
    }

    func readContent(on page: UUID) throws -> PageContent {
        PageContent(strokes:try strokes(on:page),textBoxes:try textBoxes(on:page),images:try images(on:page),
                    shapes:try shapes(on:page),layerOrder:try layerSlots(page),lockedRefs:try objectLocks(on:page))
    }

    @discardableResult
    func copyObjects(from page: UUID, to destination: UUID, pageMap: [UUID:UUID] = [:]) throws -> [UUID:UUID] {
        let content = try readContent(on:page)
        var refs = [LayerRef]()
        for object in content.objects {
            switch object.linked(to:object.link?.remapped(using:pageMap)) {
            case .shape(let source):
                let clone = source.duplicate()
                try insertShape(clone,on:destination)
                refs.append(LayerRef(.shape,clone.id))
            case .image(let source):
                let clone = source.duplicate()
                try insertImage(clone,on:destination)
                refs.append(LayerRef(.image,clone.id))
            case .text(let source):
                let clone = source.duplicate()
                try insertText(clone,on:destination)
                refs.append(LayerRef(.text,clone.id))
            case .ink(let source):
                let clone = source.duplicate()
                try db.run("INSERT INTO strokes(id,page,payload) VALUES(?,?,?)",
                           [.text(clone.id.uuidString),.text(destination.uuidString),.blob(try encoder.encode(clone))])
                refs.append(LayerRef(.ink,clone.id))
            }
        }
        let locks = zip(content.objects,refs).compactMap { content.lockedRefs.contains($0.0.ref) ? $0.1 : nil }
        if !locks.isEmpty { try setObjectLocks(Set(locks),on:destination) }
        if !content.layerOrder.isEmpty { try setLayerSlots(refs,on:destination) }
        return Dictionary(uniqueKeysWithValues:zip(content.objects.map { $0.ref.id },refs.map(\.id)))
    }
}
