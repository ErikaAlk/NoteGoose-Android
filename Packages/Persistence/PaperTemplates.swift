import CSQLite
import DocumentCore
import Foundation
import NativeDocumentIO

public struct PDFPaperTemplate: Identifiable, Sendable {
    public let id: UUID
    public let name, hash: String
    public let page: NotePage
}

extension NotebookStore {
    private func readTemplate(_ row: OpaquePointer) throws -> PDFPaperTemplate {
        guard let id = UUID(uuidString:String(cString:sqlite3_column_text(row,0))) else { throw NoteError.invalid("模板标识无效") }
        let hash = String(cString:sqlite3_column_text(row,2))
        let page = try decoder.decode(NotePage.self,from:Database.data(row,3))
        guard NativePackage.validHash(hash), let source = page.sourceIndex, source >= 0 else {
            throw NoteError.invalid("模板原件或源页号无效")
        }
        return PDFPaperTemplate(id:id,name:String(cString:sqlite3_column_text(row,1)),hash:hash,page:page)
    }

    public func pdfTemplates() throws -> [PDFPaperTemplate] {
        try db.query("SELECT id,name,hash,page FROM pdf_templates ORDER BY name COLLATE NOCASE,rowid",read:readTemplate)
    }

    func pdfTemplate(_ id:UUID) throws -> PDFPaperTemplate {
        guard let item = try db.query("SELECT id,name,hash,page FROM pdf_templates WHERE id=?",[.text(id.uuidString)],read:readTemplate).first else {
            throw NoteError.invalid("模板已移除")
        }
        return item
    }

    public func savePDFTemplate(named input:String,file:PreparedPDF,index:Int) throws -> PDFPaperTemplate {
        let name = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty,file.pages.indices.contains(index),file.pages[index].sourceIndex == index else {
            throw NoteError.invalid("请选择一个 PDF 源页并输入模板名称")
        }
        return try db.transaction {
            try retainPDF(file)
            let item = PDFPaperTemplate(id:UUID(),name:name,hash:file.hash,page:file.pages[index])
            try db.run("INSERT INTO pdf_templates(id,name,hash,page) VALUES(?,?,?,?)",
                       [.text(item.id.uuidString),.text(name),.text(file.hash),.blob(try encoder.encode(item.page))])
            return item
        }
    }

    public func removePDFTemplate(_ id:UUID) throws {
        try db.run("DELETE FROM pdf_templates WHERE id=?",[.text(id.uuidString)])
    }
}
