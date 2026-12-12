import CSQLite
import DocumentCore
import Foundation

extension NotebookStore {
    func objectLocks(on page:UUID) throws -> Set<LayerRef> {
        Set(try db.query("SELECT kind,object FROM object_locks WHERE page=?",[.text(page.uuidString)]) { row in
            guard let kind = LayerRef.Kind(rawValue:String(cString:sqlite3_column_text(row,0))),
                  let id = UUID(uuidString:String(cString:sqlite3_column_text(row,1))) else {
                throw NoteError.invalid("对象锁定记录已损坏")
            }
            return LayerRef(kind,id)
        })
    }

    func setObjectLocks(_ refs:Set<LayerRef>,on page:UUID) throws {
        let prior = try objectLocks(on:page)
        for ref in prior.subtracting(refs) {
            try db.run("DELETE FROM object_locks WHERE page=? AND kind=? AND object=?",
                [.text(page.uuidString),.text(ref.kind.rawValue),.text(ref.id.uuidString)])
        }
        for ref in refs.subtracting(prior) {
            try db.run("INSERT INTO object_locks(page,kind,object) VALUES(?,?,?)",
                [.text(page.uuidString),.text(ref.kind.rawValue),.text(ref.id.uuidString)])
        }
    }

    func checkLockedTargets(_ command:PageCommand) throws {
        let page: UUID, targets: [LayerRef]
        switch command {
        case let .moveObjects(p,r,_),let .scaleObjects(p,r,_),let .rotateObjects(p,r,_),let .recolorObjects(p,r,_),let .deleteObjects(p,r):
            page = p; targets = r
        case let .deleteInk(p,ids),let .translateStrokes(p,ids,_),let .scaleInk(p,ids,_),let .recolorInk(p,ids,_):
            page = p; targets = ids.map { LayerRef(.ink,$0) }
        case let .moveImage(p,i,_),let .scaleImage(p,i,_): page = p; targets = [LayerRef(.image,i.id)]
        case let .moveShape(p,s,_),let .scaleShape(p,s,_): page = p; targets = [LayerRef(.shape,s.id)]
        case let .updateTextBox(p,b,_): page = p; targets = [LayerRef(.text,b.id)]
        case let .recognizeShape(p,id): page = p; targets = [LayerRef(.ink,id)]
        case let .setObjectLink(p,ref,_),let .reorderLayer(p,ref,_,_),let .placeLayer(p,ref,_,_): page = p; targets = [ref]
        case .highlightPassage,.editContents,.updateBookmark,.attachAudio,.removeAudio,.resizePage,.rotatePage,.insert,.insertPDF,.insertTemplate,.duplicate,.delete,.move,.duplicatePages,.transferPages,.movePages,.deletePages,.insertElement,.pasteObjects,.pasteInk,
             .createShape,.insertImage,.createTextBox,.partialErase,.eraseStrokes,.setLocked,.undo,.redo: return
        }
        guard try objectLocks(on:page).isDisjoint(with:targets) else { throw NoteError.invalid("选区包含已锁定对象，请先解锁") }
    }
}
