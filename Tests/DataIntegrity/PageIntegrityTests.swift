// SPDX-License-Identifier: MPL-2.0
import CoreGraphics
import DocumentCore
import DocumentThumbnail
import ExportEngine
import Foundation
import InkEngine
import InkGeometry
import NativeDocumentIO
import PDFEngine
import Persistence
import XCTest

final class PageIntegrityTests: XCTestCase {
    // The fourth byte of an RGBX pixel and any row padding are unspecified.
    private func visibleRGB(_ image: CGImage) throws -> Data {
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
        guard image.alphaInfo == .noneSkipLast, image.bitsPerPixel == 32,
              bytes.count >= image.bytesPerRow * image.height else {
            throw NoteError.invalid("Expected an RGBX thumbnail")
        }
        var rgb = Data(capacity: image.width * image.height * 3)
        for row in 0..<image.height {
            for column in 0..<image.width {
                let index = row * image.bytesPerRow + column * 4
                rgb.append(contentsOf: bytes[index..<(index + 3)])
            }
        }
        return rgb
    }

    private func redInkPixels(_ image: CGImage, pageHeight: Double) throws -> Int {
        let pixels = try XCTUnwrap(image.dataProvider?.data as Data?)
        guard image.bitsPerPixel == 32, pixels.count >= image.bytesPerRow * image.height else {
            XCTFail("Unexpected thumbnail format")
            return 0
        }
        var red = 0, misplaced = 0
        let scale = CGFloat(image.height) / CGFloat(pageHeight)
        for row in 0..<image.height {
            for column in 0..<image.width {
                let offset = row * image.bytesPerRow + column * 4
                if Int(pixels[offset]) > Int(pixels[offset+1]) + 50 && Int(pixels[offset]) > Int(pixels[offset+2]) + 50 {
                    red += 1
                    if !(70...205).contains(CGFloat(column)/scale) || !(50...70).contains(CGFloat(row)/scale) {
                        misplaced += 1
                    }
                }
            }
        }
        XCTAssertEqual(misplaced,0)
        return red
    }

    func testPageIdentityCoverAndVectorExportAfterColdDeleteUndoRedo() async throws {
        let root = try NativePackage.directory()
        defer { try? FileManager.default.removeItem(at:root) }
        let folder = root.appendingPathComponent("index")
        let file = try NotebookStore.blankWorkingFile(in:root.appendingPathComponent("Files"),paper:.grid)
        var brush = Brush()
        brush.width = 6
        let samples = [Sample(Point(80,60),0,pressure:0.75), Sample(Point(195,60),0.12,pressure:0.75)]
        let ink = try HardPen().stroke(samples,brush:brush).recolored(.red)
        let store = try NotebookStore(root:folder)
        let book = try await store.openWorkingFile(file) { try PDFSource.pages($0) }
        let originalPage = try XCTUnwrap(book.pages.first)
        let original = originalPage.id
        let pageHeight = originalPage.mapping.height
        try await store.append(ink,to:original)
        let rule = try await store.edit(book,.insert(relativeTo:original,side:.before,template:.ruled))
        let quick = try await store.edit(rule.notebook,.insert(relativeTo:original,side:.after,template:.grid))
        let copy = try await store.edit(quick.notebook,.duplicate(original))
        let moved = try await store.edit(copy.notebook,.move(original,to:3))
        try await store.perform(.setCover(book.id,page:original))
        let deleted = try await store.edit(moved.notebook,.delete(original))
        try await store.saveWorkingFile(book.id)
        let fallback = try await DocumentThumbnail.render(file,pixels:512)
        XCTAssertEqual(try redInkPixels(fallback, pageHeight: pageHeight),0)

        // Undo and redo must still work when a different store reopens the deletion.
        let cold = try NotebookStore(root:folder)
        let first = try await cold.openWorkingFile(file) { try PDFSource.pages($0) }
        XCTAssertEqual(first,deleted.notebook)
        let undo = try await cold.edit(first,.undo)
        let redo = try await cold.edit(undo.notebook,.redo)
        XCTAssertEqual(redo.notebook,first)
        _ = try await cold.edit(redo.notebook,.undo)
        try await cold.saveWorkingFile(book.id)

        // Rebuild from the working document so a stale local index cannot hide lost edits.
        let fresh = try NotebookStore(root:root.appendingPathComponent("rebuilt"))
        let imported = try await fresh.openWorkingFile(file) { try PDFSource.pages($0) }
        let snapshot = try await fresh.snapshot(imported.id)
        XCTAssertEqual(snapshot.revision,10)
        XCTAssertEqual(imported.pages.map(\.id),[rule.focus,copy.focus,quick.focus,original])
        XCTAssertEqual(imported.pages.map(\.paper),[.ruled,.grid,.grid,.grid])
        XCTAssertEqual(imported.coverPageID,original)
        XCTAssertEqual(snapshot.pages.map { $0.strokes.count },[0,1,0,1])
        guard snapshot.pages.count == 4 else { return XCTFail("Expected four pages after undo") }
        let clone = try XCTUnwrap(snapshot.pages[1].strokes.first)
        XCTAssertNotEqual(clone.id,ink.id)
        XCTAssertEqual(clone.frozenPath,ink.frozenPath)
        XCTAssertEqual(snapshot.pages[3].strokes,[ink])

        let output = root.appendingPathComponent("ordered.pdf")
        try VectorPDF.write(snapshot,original:nil,to:output)
        let pages = try PDFSource.pages(output)
        guard pages.count == snapshot.pages.count else { return XCTFail("Expected four exported pages") }
        let renderer = ThumbnailRenderer()
        let cover = try await DocumentThumbnail.render(file,pixels:512)
        for (i,record) in snapshot.pages.enumerated() {
            let preview = try await renderer.image(page:record.page,url:nil,strokes:record.strokes,longestSide:512)
            let exported = try await renderer.image(page:pages[i],url:output,strokes:[],longestSide:512)
            let visible = [1,3].contains(i)
            XCTAssertEqual(try redInkPixels(preview, pageHeight: pageHeight) > 50,visible)
            XCTAssertEqual(try redInkPixels(exported, pageHeight: pageHeight) > 50,visible)
            if record.page.id == original {
                XCTAssertEqual(cover.width, preview.width)
                XCTAssertEqual(cover.height, preview.height)
                XCTAssertEqual(try visibleRGB(cover), try visibleRGB(preview))
            }
        }
    }
}
