import ObjectEngine
import ImageEngine
import TextEngine
import CoreGraphics
import DocumentCore
import Foundation
import PDFEngine

public enum EditablePDFContent:Sendable { case none, shapes, objects }

public enum VectorPDF {
    public static func write(_ snapshot: DocumentSnapshot, original: URL?, to output: URL, assets: [String:URL] = [:], imageURLs: [String:URL] = [:], editableShapes:Bool = false) throws {
        try write(snapshot,original:original,to:output,assets:assets,imageURLs:imageURLs,editable:editableShapes ? .shapes : .none)
    }

    public static func write(_ snapshot:DocumentSnapshot,original:URL?,to output:URL,assets:[String:URL] = [:],
                             imageURLs:[String:URL] = [:],editable mode:EditablePDFContent) throws {
        var appearanceSource = SourceAnnotationAppearances()
        var lastSource: (URL, CGPDFDocument)?
        func originalPage(for page: NotePage) throws -> CGPDFPage? {
            guard let index = page.sourceIndex else { return nil }
            let hash = snapshot.document.hash(for:page)
            let url = hash.flatMap { assets[$0] } ?? (hash == snapshot.document.sourceHash ? original : nil)
            guard let url else { throw NoteError.invalid("导出缺少对应的 PDF 原件") }
            if lastSource?.0 != url {
                let rights = try PDFProtection.permissions(url)
                guard rights.exportVisual && (mode == .none || rights.copy) else { throw NoteError.invalid("原件权限禁止导出页面内容") }
                lastSource = (url,try PDFSource.open(url))
            }
            guard let result = lastSource?.1.page(at:index+1), try PDFSource.mapping(result) == page.physicalMapping else {
                throw NoteError.invalid("原始 PDF 缺失或页面映射不匹配")
            }
            return result
        }
        guard !snapshot.pages.isEmpty else { throw NoteError.invalid("没有可导出的页面") }
        let temp = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let ctx = CGContext(temp as CFURL, mediaBox: nil, nil) else { throw NoteError.invalid("无法创建导出文件") }
        let includedPages = Set(snapshot.pages.map { $0.page.id })
        let destinations = Set(snapshot.pages.flatMap(\.objectLinks).compactMap { link -> UUID? in
            if case .page(let id) = link, includedPages.contains(id) { return id }
            return nil
        })
        var annotations:[EditablePDFAnnotations.Page] = []
        for (index,committed) in snapshot.pages.enumerated() {
            try Task.checkCancellation()
            let page = committed.page, mapping = page.mapping
            let background = try originalPage(for:page)
            var box = CGRect(x: 0, y: 0, width: mapping.width, height: mapping.height)
            let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: data] as CFDictionary)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: mapping.height)
            ctx.scaleBy(x: 1, y: -1)
            if let background,let url = lastSource?.0 {
                try appearanceSource.draw(background,at:url,mapping:mapping,in:ctx,printing:true)
            } else { PaperRuling.draw(page, in:ctx) }
            let content = PageContent(strokes:committed.strokes,textBoxes:committed.textBoxes,images:committed.images,
                                      shapes:committed.shapes,layerOrder:committed.layerOrder)
            let objects = content.objects
            let editable = mode == .none ? [] : EditablePDFAnnotations.editableSuffix(objects,locked:committed.lockedRefs ?? [],mode:mode)
            if !editable.isEmpty { annotations.append(.init(index:index,height:mapping.height,objects:editable)) }
            try PageObjectDrawing.draw(Array(objects.dropLast(editable.count)),in:ctx,imageURLs:imageURLs)
            ctx.restoreGState()
            if destinations.contains(page.id) {
                ctx.addDestination(page.id.uuidString as CFString,at:CGPoint(x:0,y:mapping.height))
            }
            for object in content.objects {
                guard let link = object.link else { continue }
                try link.validate()
                let bounds = object.visualBounds
                let rect = CGRect(x:bounds.x,y:mapping.height-bounds.maxY,width:bounds.width,height:bounds.height).intersection(box)
                guard !rect.isNull, !rect.isEmpty else { continue }
                switch link {
                case .web(let url): ctx.setURL(url as CFURL,for:rect)
                case .page(let id) where destinations.contains(id): ctx.setDestination(id.uuidString as CFString,for:rect)
                case .page: break
                }
            }
            ctx.endPDFPage()
        }
        let contents = try NotebookOutline.contents(snapshot.document,near:0) { hash in
            guard let url = assets[hash] ?? (hash == snapshot.document.sourceHash ? original : nil) else {
                throw NoteError.invalid("目录引用的 PDF 原件缺失")
            }
            return url
        }
        let outputPages = snapshot.pages.map(\.page)
        try writeOutline(contents.projected(onto:includedPages),pages:outputPages,context:ctx)
        ctx.closePDF()
        try QuartzXRef.finalize(temp)
        guard try PDFSource.open(temp).numberOfPages == snapshot.pages.count else { throw NoteError.invalid("导出页数校验失败") }
        if annotations.isEmpty { try FileManager.default.moveItem(at:temp,to:output) }
        else {
            let annotated = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:annotated) }
            try EditablePDFAnnotations.write(annotations,in:temp,to:annotated)
            try QuartzXRef.finalize(annotated)
            try PDFKitFontLengths.repair(annotated)
            try FileManager.default.moveItem(at:annotated,to:output)
        }
    }
    private static func writeOutline(_ contents:NotebookContents,pages:[NotePage],context:CGContext) throws {
        guard !contents.headings.isEmpty else { return }
        try contents.validate()
        let indices = Dictionary(uniqueKeysWithValues:pages.enumerated().map { ($0.element.id,$0.offset) })
        let childrenKey = kCGPDFOutlineChildren as String, targetKey = kCGPDFOutlineDestination as String
        var index = 0
        func children(at depth:Int) throws -> [[String:Any]] {
            var result = [[String:Any]]()
            while index < contents.headings.count && contents.headings[index].depth == depth {
                try Task.checkCancellation()
                let item = contents.headings[index]
                index += 1
                let nested = try children(at:depth+1)
                var row:[String:Any] = [kCGPDFOutlineTitle as String:item.title]
                if !nested.isEmpty { row[childrenKey] = nested }
                if let id = item.pageID,let n = indices[id] {
                    row[targetKey] = n+1
                    if let p = item.position(on:pages[n]) {
                        // Quartz emits an XYZ destination with inherited zoom for a zero-size destination rectangle.
                        row[kCGPDFOutlineDestinationRect as String] = CGRect(x:p.x,y:pages[n].mapping.height-p.y,width:0,height:0).dictionaryRepresentation
                    }
                } else if let child = nested.first { row[targetKey] = child[targetKey] }
                if row[targetKey] != nil { result.append(row) }
            }
            return result
        }
        CGPDFContextSetOutline(context,[childrenKey:try children(at:0)] as CFDictionary)
    }

}
