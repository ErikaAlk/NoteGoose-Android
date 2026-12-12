// SPDX-License-Identifier: MPL-2.0

import CoreGraphics
import DocumentCore
import ImageEngine
import ImageIO
import InkEngine
import NativeDocumentIO
import PDFEngine
import Persistence
import XCTest

final class DocumentSaveTests: XCTestCase {
    private let fm = FileManager.default
    private func mark(_ x: Double) throws -> Stroke {
        try HardPen().stroke([Sample(Point(x,20),0),Sample(Point(x+15,26),0.05)],brush:Brush())
    }

    private func makeAttachment(in directory: URL) throws -> ImageSource {
        let url = directory.appendingPathComponent("attachment.png")
        let canvas = try XCTUnwrap(CGContext(data:nil,width:32,height:20,bitsPerComponent:8,
            bytesPerRow:128,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        canvas.setFillColor(red:0.1,green:0.4,blue:0.9,alpha:1)
        canvas.fill(CGRect(x:0,y:0,width:32,height:20))
        let png = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil))
        CGImageDestinationAddImage(png,try XCTUnwrap(canvas.makeImage()),nil)
        XCTAssertTrue(CGImageDestinationFinalize(png))
        let image = try ImageSource.fromProvider(url)
        // Recovery must use the saved bytes even if the import source disappears.
        try fm.removeItem(at:url)
        return image
    }

    func testSimultaneousWritersPublishBothEditsExactlyOnce() async throws {
        let base = try NativePackage.directory()
        defer { try? fm.removeItem(at:base) }
        let path = base.appendingPathComponent("Index")
        let first = try NotebookStore(root:path)
        let book = try await first.createBlank(title:"Windows")
        let file = try await first.createWorkingFile(book.id,in:base.appendingPathComponent("Files"))
        let second = try NotebookStore(root:path)
        let other = try await second.openWorkingFile(file) { try PDFSource.pages($0) }
        XCTAssertEqual(book.id,other.id)
        let page = book.pages[0], marks = try (0..<12).map { try mark(Double(10+$0*6)) }
        try await withThrowingTaskGroup(of:Void.self) { group in
            for (index,stroke) in marks.enumerated() {
                let store = index.isMultiple(of:2) ? first : second
                group.addTask {
                    try await store.append(stroke,drawnOn:page,in:book.id)
                    try await store.saveWorkingFile(book.id)
                }
            }
            try await group.waitForAll()
        }
        let clean = try NotebookStore(root:base.appendingPathComponent("New"))
        let copy = try await clean.openWorkingFile(file) { try PDFSource.pages($0) }
        let published = try await clean.snapshot(copy.id)
        let local = try await first.snapshot(book.id)
        XCTAssertEqual(copy.id,book.id)
        XCTAssertEqual(published.revision,marks.count)
        XCTAssertEqual(local.revision,published.revision)
        let saved = try XCTUnwrap(published.pages.first)
        XCTAssertEqual(saved.page.id,page.id)
        XCTAssertEqual(saved.strokes.count,marks.count)
        // Commit order can vary. The file must preserve the order chosen by SQLite.
        XCTAssertEqual(saved.strokes,try XCTUnwrap(local.pages.first).strokes)
        XCTAssertEqual(Set(saved.strokes.map(\.id)),Set(marks.map(\.id)))
    }

    func testOfflineCommitRetryAndColdOpenWithAttachment() async throws {
        let base = try NativePackage.directory()
        defer { try? fm.removeItem(at:base) }
        let root = base.appendingPathComponent("Index"), home = base.appendingPathComponent("Files")
        let a = try NotebookStore(root:root), note = try await a.createBlank(title:"Offline")
        let url = try await a.createWorkingFile(note.id,in:home)
        let page = note.pages[0], first = try mark(10), last = try mark(100)
        let image = try makeAttachment(in:base)
        let picture = try PageImage.placed(image.resource,at:Point(25,25),on:page.mapping)
        _ = try await a.edit(note,.insertImage(page:page.id,object:picture),image:image)
        try await a.append(first,drawnOn:page,in:note.id)
        let peer = try NotebookStore(root:root)
        let pending = try await peer.hasUnpublishedEdits(note.id)
        XCTAssertTrue(pending)
        let archive = base.appendingPathComponent("disconnected")
        try fm.copyItem(at:url,to:archive)
        try fm.removeItem(at:url)
        for _ in 0..<2 {
            do {
                try await a.saveWorkingFile(note.id)
                XCTFail("Unavailable package reported saved")
            } catch {
                let stillPending = try await peer.hasUnpublishedEdits(note.id)
                XCTAssertTrue(stillPending)
            }
            _ = try await a.reconciledFileCatalog(in:home) { try PDFSource.pages($0) }
            try await a.append(first,drawnOn:page,in:note.id)
        }
        let before = try await a.snapshot(note.id)
        XCTAssertEqual(before.revision,2)
        let pendingPage = try XCTUnwrap(before.pages.first)
        XCTAssertEqual(pendingPage.strokes,[first])
        XCTAssertEqual(pendingPage.images,[picture])
        try fm.copyItem(at:archive,to:url)
        let cold = try NotebookStore(root:root)
        try await cold.indexWorkingFiles(in:home) { try PDFSource.pages($0) }
        let reopened = try await cold.openWorkingFile(url) { try PDFSource.pages($0) }
        XCTAssertEqual(reopened.id,note.id)
        let recovered = try await peer.hasUnpublishedEdits(note.id)
        XCTAssertFalse(recovered)
        try await cold.append(last,drawnOn:reopened.pages[0],in:reopened.id)
        for _ in 0..<3 { try await cold.saveWorkingFile(reopened.id) }
        let clean = try NotebookStore(root:base.appendingPathComponent("Independent"))
        let restored = try await clean.openWorkingFile(url) { try PDFSource.pages($0) }
        let after = try await clean.snapshot(restored.id)
        XCTAssertEqual(restored.id,note.id)
        XCTAssertEqual(restored.pages,[page])
        XCTAssertEqual(after.revision,3)
        let restoredPage = try XCTUnwrap(after.pages.first)
        XCTAssertEqual(restoredPage.strokes,[first,last])
        XCTAssertEqual(restoredPage.images,[picture])
        let resource = clean.imageURL(image.resource.hash)
        XCTAssertEqual(try NotebookStore.hash(resource),image.resource.hash)
        XCTAssertEqual(try Data(contentsOf:resource),image.data)
    }

    func testNoBindingIsNotASuccessfulFileSave() async throws {
        let base = try NativePackage.directory()
        defer { try? fm.removeItem(at:base) }
        let a = try NotebookStore(root:base), note = try await a.createBlank(title:"Unbound")
        let stroke = try mark(10)
        try await a.append(stroke,to:note.pages[0].id)
        do {
            try await a.saveWorkingFile(note.id)
            XCTFail("Missing binding reported saved")
        } catch NoteError.invalid {
            let pending = try await a.hasUnpublishedEdits(note.id)
            XCTAssertTrue(pending)
        }
        let cold = try NotebookStore(root:base)
        let recovered = try await cold.snapshot(note.id)
        XCTAssertEqual(recovered.revision,1)
        XCTAssertEqual(try XCTUnwrap(recovered.pages.first).strokes,[stroke])
    }

    func testColdScanPreservesLocalAndExternalEditsEvenAfterMove() async throws {
        for moved in [false,true] {
            let base = try NativePackage.directory()
            defer { try? fm.removeItem(at:base) }
            let root = base.appendingPathComponent("Index"), home = base.appendingPathComponent("Files")
            let a = try NotebookStore(root:root), b = try NotebookStore(root:base.appendingPathComponent("Remote"))
            let note = try await a.createBlank(title:"Both"), page = note.pages[0]
            let source = try await a.createWorkingFile(note.id,in:home)
            let imported = try await b.openWorkingFile(source) { try PDFSource.pages($0) }
            let local = try mark(10), remote = try mark(125)
            try await a.append(local,to:page.id)
            try await b.append(remote,to:imported.pages[0].id)
            try await b.saveWorkingFile(imported.id)
            let file = moved ? home.appendingPathComponent("Moved.notegoose") : source
            if moved { try fm.copyItem(at:source,to:file); try fm.removeItem(at:source) }
            let digest = try NotebookFilePackage.verifiedDigest(file)
            let cold = try NotebookStore(root:root)
            for _ in 0..<2 {
                let catalog = try await cold.reconciledFileCatalog(in:home,includingExternal:false) { try PDFSource.pages($0) }
                XCTAssertEqual(catalog.entries.count,2,"moved=\(moved)")
            }
            XCTAssertEqual(try NotebookFilePackage.verifiedDigest(file),digest)
            let clean = try NotebookStore(root:base.appendingPathComponent("Independent"))
            let opened = try await clean.openWorkingFile(file) { try PDFSource.pages($0) }
            let incoming = try await clean.strokes(on:opened.pages[0].id)
            XCTAssertEqual(incoming.map(\.raw),[remote.raw])
            try await clean.indexWorkingFiles(in:home) { try PDFSource.pages($0) }
            let books = try await clean.notebooks()
            XCTAssertEqual(books.count,2)
            XCTAssertEqual(Set(books.map(\.id)).count,2)
            var marks = [[Sample]]()
            for book in books {
                let page = try XCTUnwrap(book.pages.first)
                let strokes = try await clean.strokes(on:page.id)
                XCTAssertEqual(strokes.count,1)
                marks += strokes.map(\.raw)
            }
            XCTAssertEqual(marks.count,2)
            XCTAssertTrue(marks.contains(local.raw))
            XCTAssertTrue(marks.contains(remote.raw))
        }
    }
}
