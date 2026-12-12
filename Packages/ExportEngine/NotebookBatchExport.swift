import DocumentCore
import Foundation
import NativeDocumentIO
import PDFEngine
import Persistence

public enum NotebookExportFormat: String, Sendable { case pdf, ngexport }

public enum NotebookBatchExport {
    public static func filenameStem(_ title:String) -> String {
        NotebookStore.documentFilename(title)
    }

    /// A successful return transfers ownership of the staging directory to the caller.
    /// Any failure discards the whole set, including files completed for earlier notebooks.
    public static func write(_ ids:[UUID],format:NotebookExportFormat,store:NotebookStore,
                             parent:URL = FileManager.default.temporaryDirectory) async throws -> [URL] {
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw NoteError.invalid("导出选择为空或重复") }
        let fm = FileManager.default
        let directory = parent.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:directory,withIntermediateDirectories:false)
        do {
            var files = [URL](), names = Set<String>()
            for id in ids {
                try Task.checkCancellation()
                let snapshot = try await store.snapshot(id)
                let note = snapshot.document, stem = filenameStem(note.title)
                var name = stem, suffix = 2
                while !names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                    name = "\(stem) (\(suffix))"
                    suffix += 1
                }
                let url = directory.appendingPathComponent(name).appendingPathExtension(format.rawValue)
                switch format {
                case .ngexport:
                    try NativePackage.write(snapshot,pdf:store.asset,image:store.imageURL,audio:store.audioURL,to:url)
                case .pdf:
                    guard try await store.originalIssues(for:note,includeHistory:false).isEmpty else {
                        throw NoteError.invalid(String(localized: "《\(note.title)》的 PDF 原件需要恢复"))
                    }
                    let hashes = Set(note.pages.compactMap(note.hash(for:)))
                    let assets = Dictionary(uniqueKeysWithValues:hashes.map { ($0,store.asset($0)) })
                    try VectorPDF.write(snapshot,original:note.sourceHash.map(store.asset),to:url,
                                        assets:assets,imageURLs:store.imageURLs(snapshot.pages.flatMap(\.images)))
                }
                files.append(url)
            }
            try Task.checkCancellation()
            return files
        } catch {
            try fm.removeItem(at:directory)
            throw error
        }
    }
}
