import DocumentCore
import Foundation

/// Owns the immutable selection preview, including while its original file provider is offline.
public final class PreparedPDF: Sendable, Identifiable {
    public let id = UUID()
    public let url: URL
    public let name: String
    public let hash: String
    public let pages: [NotePage]

    public init(_ original: URL, inspect: (URL) throws -> [NotePage]) throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        do {
            try FileManager.default.copyItem(at:original,to:copy)
            pages = try inspect(copy)
            guard !pages.isEmpty else { throw NoteError.invalid("外部 PDF 没有页面") }
            hash = try NotebookStore.hash(copy)
        } catch {
            try? FileManager.default.removeItem(at:copy)
            throw error
        }
        name = original.lastPathComponent
        url = copy
    }
    deinit { try? FileManager.default.removeItem(at:url) }
}

extension NotebookStore {
    /// Called under the same write lock used by startup recovery.
    func retain(_ external: PreparedPDF, for document: UUID) throws {
        try retainPDF(external)
        try db.run("INSERT OR IGNORE INTO document_assets(doc,hash) VALUES(?,?)",
                   [.text(document.uuidString),.text(external.hash)])
    }

    func retainPDF(_ external: PreparedPDF) throws {
        let destination = asset(external.hash)
        if FileManager.default.fileExists(atPath:destination.path) {
            guard try Self.hash(destination) == external.hash else { throw NoteError.invalid("库中原件哈希不符") }
        } else {
            let temp = root.appendingPathComponent(UUID().uuidString + ".import")
            defer { try? FileManager.default.removeItem(at:temp) }
            try FileManager.default.copyItem(at:external.url,to:temp)
            guard try Self.hash(temp) == external.hash else { throw NoteError.invalid("选页后 PDF 内容发生改变") }
            try FileManager.default.moveItem(at:temp,to:destination)
        }

    }
}
