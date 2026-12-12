// SPDX-License-Identifier: MPL-2.0
import DocumentCore
import Foundation
import InkEngine
import NativeDocumentIO
import PDFEngine
import Persistence
import XCTest

final class WindowPublicationTests: XCTestCase {
    func testOpeningSecondWindowWhileFirstPublishesReadingPositions() async throws {
        let base = try NativePackage.directory()
        defer { try? FileManager.default.removeItem(at:base) }
        let root = base.appendingPathComponent("Index"), files = base.appendingPathComponent("Files")
        let first = try NotebookStore(root:root)
        let note = try await first.createBlank(title:"Two windows")
        let file = try await first.createWorkingFile(note.id,in:files)
        let firstPage = try XCTUnwrap(note.pages.first).id
        let book = try await first.edit(note,.insert(relativeTo:firstPage,side:.after,template:.grid)).notebook
        let secondPage = try XCTUnwrap(book.pages.dropFirst().first).id
        let ink = try HardPen().stroke([Sample(Point(23,45),0),Sample(Point(76,82),0.1)],brush:Brush())
        try await first.append(ink,to:secondPage)
        try await first.saveWorkingFile(book.id)
        let before = try NotebookFilePackage.read(file)
        let other = try NotebookStore(root:root)
        let start = ReadingPosition(pageID:firstPage,point:Point(100,160),alignment:Point(0.5,0.5),zoom:1)
        let end = ReadingPosition(pageID:secondPage,point:Point(140,280),alignment:Point(0.5,0.5),zoom:2)
        try await other.saveReadingPosition(start,for:book.id,session:"other")

        // Backgrounding the first scene republishes only the reading anchor.
        // Each new manifest has a different digest but the same notebook revision.
        try await withThrowingTaskGroup(of:Void.self) { group in
            group.addTask {
                for i in 0..<40 {
                    try await first.saveReadingPosition(i.isMultiple(of:2) ? start : end,for:book.id,session:"first")
                    try await first.saveWorkingFile(book.id)
                }
            }
            group.addTask {
                for _ in 0..<80 {
                    let opened = try await other.openWorkingFile(file,preservingConflictsIn:files) { try PDFSource.pages($0) }
                    XCTAssertEqual(opened,book)
                }
            }
            try await group.waitForAll()
        }
        let after = try NotebookFilePackage.read(file)
        XCTAssertNotEqual(after.digest,before.digest)
        XCTAssertEqual(after.manifest.revision,before.manifest.revision)
        XCTAssertEqual(after.manifest.readingPosition,end)
        XCTAssertEqual(after.manifest.entries.map(\.sha256),before.manifest.entries.map(\.sha256))
        let cold = try NotebookStore(root:root)
        let all = try await cold.notebooks()
        XCTAssertEqual(all,[book])
        XCTAssertEqual(try LocalDocuments.workingPackages(in:files).count,1)
        let left = try await cold.readingPosition(for:book.id,session:"first")
        let right = try await cold.readingPosition(for:book.id,session:"other")
        XCTAssertEqual(left,end)
        XCTAssertEqual(right,start)
        let fresh = try NotebookStore(root:base.appendingPathComponent("NoIndex"))
        let actual = try await fresh.openWorkingFile(file) { try PDFSource.pages($0) }
        let snapshot = try await fresh.snapshot(actual.id)
        XCTAssertEqual(actual,book)
        XCTAssertEqual(snapshot.revision,2)
        XCTAssertEqual(snapshot.pages.last?.strokes,[ink])
    }
}
