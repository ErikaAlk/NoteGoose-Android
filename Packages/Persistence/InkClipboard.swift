import CSQLite
import DocumentCore
import Foundation

public struct InkClipboardReference: Equatable, Sendable {
    public let page: UUID
    public let token: UUID
}

extension NotebookStore {
    public func inkClipboard() throws -> InkClipboardReference? { try clipboard(onlyInk:true) }
    public func objectClipboard() throws -> InkClipboardReference? { try clipboard(onlyInk:false) }

    private func clipboard(onlyInk: Bool) throws -> InkClipboardReference? {
        let filter = onlyInk ? " AND kind='ink'" : ""
        return try db.query("SELECT page,token FROM ink_clipboard WHERE slot=1"+filter) { row in
            guard let page = UUID(uuidString:String(cString:sqlite3_column_text(row,0))),
                  let token = UUID(uuidString:String(cString:sqlite3_column_text(row,1))) else {
                throw NoteError.invalid("笔迹剪贴板记录无效")
            }
            return InkClipboardReference(page:page,token:token)
        }.first
    }

    public func copyInk(document: UUID, page: UUID, ids: [UUID]) throws -> InkClipboardReference {
        try db.transaction {
            let keys = [Value.text(page.uuidString), .text(document.uuidString)]
            guard try db.query("SELECT 1 FROM pages JOIN library USING(doc) WHERE pages.id=? AND doc=? AND trashed=0",
                               keys,read:{ _ in true }).first == true else { throw NoteError.invalid("找不到选区页面") }
            let selected = Set(ids)
            guard !selected.isEmpty, selected.count == ids.count else { throw NoteError.invalid("选区无效") }
            let ink = try readContent(on:page).objects.compactMap { object -> Stroke? in
                guard case .ink(let stroke) = object, selected.contains(stroke.id) else { return nil }
                return stroke
            }
            guard ink.count == ids.count else { throw NoteError.invalid("选区已改变，请重新圈选") }
            let ref = InkClipboardReference(page:page,token:UUID())
            try db.run("INSERT OR REPLACE INTO ink_clipboard(slot,page,token,payload) VALUES(1,?,?,?)",
                       [.text(page.uuidString),.text(ref.token.uuidString),.blob(try encoder.encode(ink))])
            return ref
        }
    }

    func selectedObjects(_ refs: [LayerRef],on page: UUID) throws -> [PageObject] {
        let chosen = Set(refs)
        let objects = try readContent(on:page).objects.filter { chosen.contains($0.ref) }
        guard !refs.isEmpty, chosen.count == refs.count, objects.count == refs.count else { throw NoteError.invalid("选区对象已变化") }
        return objects
    }

    public func copyObjects(document: UUID,page: UUID,refs: [LayerRef]) throws -> InkClipboardReference {
        try db.transaction {
            guard try notebook(document).pages.contains(where:{ $0.id == page }) else { throw NoteError.invalid("选区页面已变化") }
            let objects = try selectedObjects(refs,on:page)
            let strokes = objects.compactMap { if case .ink(let s) = $0 { return s }; return nil as Stroke? }
            let onlyInk = strokes.count == objects.count
            let payload = try onlyInk ? encoder.encode(strokes) : encoder.encode(objects)
            let ref = InkClipboardReference(page:page,token:UUID())
            try db.run("INSERT OR REPLACE INTO ink_clipboard(slot,page,token,payload,kind) VALUES(1,?,?,?,?)",
                       [.text(page.uuidString),.text(ref.token.uuidString),.blob(payload),.text(onlyInk ? "ink" : "objects")])
            return ref
        }
    }

    func objectCopies(on page: NotePage,token: UUID) throws -> [PageObject] {
        guard let (kind,payload) = try db.query("SELECT kind,payload FROM ink_clipboard WHERE slot=1 AND token=?",[.text(token.uuidString)],read:{
            (String(cString:sqlite3_column_text($0,0)),Database.data($0,1))
        }).first else { throw NoteError.invalid("剪贴板已变化，请重新复制") }
        switch kind {
        case "ink": return try pastedInk(on:page,token:token).map(PageObject.ink)
        case "objects": return try ObjectSelection(decoder.decode([PageObject].self,from:payload)).copies(on:page.mapping)
        default: throw NoteError.invalid("剪贴板版本不受支持")
        }
    }

    func pastedInk(on page: NotePage, token: UUID) throws -> [Stroke] {
        guard let (source,bytes) = try db.query("SELECT page,payload FROM ink_clipboard WHERE slot=1 AND token=? AND kind='ink'",
                                                [.text(token.uuidString)],read:{ row in
            (String(cString:sqlite3_column_text(row,0)),Database.data(row,1))
        }).first else { throw NoteError.invalid("笔迹剪贴板已改变，请重新复制") }
        let ink = try decoder.decode([Stroke].self,from:bytes)
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        for stroke in ink {
            for point in stroke.placedContours.joined() {
                minX = min(minX,point.x); minY = min(minY,point.y)
                maxX = max(maxX,point.x); maxY = max(maxY,point.y)
            }
        }
        guard [minX,minY,maxX,maxY].allSatisfy(\.isFinite) else { throw NoteError.invalid("剪贴板缺少有效笔迹轮廓") }
        let width = page.mapping.width, height = page.mapping.height
        if source == page.id.uuidString {
            let offset = Point(min(12,max(0,width-maxX)),min(12,max(0,height-maxY)))
            return try ink.map { try $0.duplicate().translated(by:offset) }
        }
        let spanX = maxX-minX, spanY = maxY-minY
        let scale = min(1,spanX > 0 ? width/spanX : 1,spanY > 0 ? height/spanY : 1)
        let x = max(0,min(minX+12,width-spanX*scale))
        let y = max(0,min(minY+12,height-spanY*scale))
        return try ink.map { stroke in
            let clone = stroke.duplicate()
            let placed = scale == 1 ? clone : try clone.scaled(by:scale,around:Point(minX,minY))
            return try placed.translated(by:Point(x-minX,y-minY))
        }
    }
}
