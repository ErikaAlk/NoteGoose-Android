import DocumentCore
import Foundation

// The enclosing edit transaction owns both the content rows and their layer slots.
extension NotebookStore {
    func selectionSlots(_ content: PageContent) -> [LayerRef] {
        let explicit = Set(content.layerOrder)
        return content.layerOrder + content.objects.map(\.ref).filter { !explicit.contains($0) }
    }

    func exchangeObjects(on page: UUID, remove: [LayerRef], install: [PageObject], order: [LayerRef], preserveSlots: Bool = false) throws
        -> (objects: [PageObject], order: [LayerRef]) {
        let before = try readContent(on:page)
        let visible = before.objects
        let removing = Set(remove), installing = Set(install.map(\.ref))
        let replaced = visible.filter { removing.contains($0.ref) }
        let remaining = Set(visible.map(\.ref)).subtracting(removing)
        guard replaced.count == remove.count, removing.count == remove.count, installing.count == install.count,
              remaining.isDisjoint(with:installing), Set(order).count == order.count,
              remaining.union(installing).isSubset(of:Set(order)) else { throw NoteError.invalid("对象或图层已变化") }
        let previousOrder = selectionSlots(before)
        func table(_ kind: LayerRef.Kind) -> String {
            switch kind {
            case .ink: return "strokes"
            case .image: return "page_images"
            case .shape: return "page_shapes"
            case .text: return "text_boxes"
            }
        }
        for ref in removing.subtracting(installing) {
            try db.run("DELETE FROM "+table(ref.kind)+" WHERE id=? AND page=?",[.text(ref.id.uuidString),.text(page.uuidString)])
        }
        for object in install {
            let ref = object.ref
            if removing.contains(ref) {
                let data: Data
                switch object {
                case .ink(let s): data = try encoder.encode(s)
                case .shape(let s): data = try encoder.encode(s)
                case .image(let i): data = try encoder.encode(i)
                case .text(let t): data = try encoder.encode(t)
                }
                try db.run("UPDATE "+table(ref.kind)+" SET payload=? WHERE id=? AND page=?",[.blob(data),.text(ref.id.uuidString),.text(page.uuidString)])
            } else {
                switch object {
                case .ink(let stroke):
                    try db.run("INSERT INTO strokes(id,page,payload) VALUES(?,?,?)",[.text(stroke.id.uuidString),.text(page.uuidString),.blob(try encoder.encode(stroke))])
                case .image(let image): try insertImage(image,on:page)
                case .shape(let shape): try insertShape(shape,on:page)
                case .text(let text): try insertText(text,on:page)
                }
            }
        }
        if !preserveSlots { try setLayerSlots(order,on:page) }
        return (replaced,previousOrder)
    }
}
