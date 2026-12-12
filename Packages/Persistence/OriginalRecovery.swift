import CSQLite
import Darwin
import DocumentCore
import Foundation

public struct OriginalIssue: Identifiable, Equatable, Sendable {
    public enum Problem: Equatable, Sendable {
        case missing
        case mismatch(actual: String)
        case unreadable(String)
    }
    public let id: String
    public let isPrimary: Bool
    public let pageNumbers: [Int]
    public let problem: Problem
}

extension NotebookStore {
    private func originalHashes(_ note: Notebook, includeHistory: Bool) throws -> [String] {
        var hashes = Set(note.pages.compactMap(note.hash(for:)))
        if includeHistory {
            let retained = try db.query("""
                SELECT hash FROM document_assets WHERE doc=?
                UNION SELECT a.hash FROM version_assets a JOIN notebook_versions v ON v.id=a.version WHERE v.doc=? AND a.kind='pdf'
                """, [.text(note.id.uuidString),.text(note.id.uuidString)]) {
                String(cString: sqlite3_column_text($0, 0))
            }
            hashes.formUnion(retained)
        }
        if let primary = note.sourceHash { hashes.insert(primary) }
        guard hashes.allSatisfy({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } })
        else { throw NoteError.invalid("笔记本记录了无效的原件 SHA-256") }
        return hashes.sorted()
    }

    private func problem(with hash: String) -> OriginalIssue.Problem? {
        let url = asset(hash)
        do {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular else { return .unreadable(String(localized: "路径不是普通文件")) }
            let actual = try Self.hash(url)
            return actual == hash ? nil : .mismatch(actual: actual)
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return .missing
        } catch { return .unreadable(error.localizedDescription) }
    }

    public func originalIssues(for note: Notebook, includeHistory: Bool = true) throws -> [OriginalIssue] {
        try originalHashes(note, includeHistory: includeHistory).compactMap { hash in
            guard let problem = problem(with: hash) else { return nil }
            let numbers = note.pages.enumerated().compactMap { note.hash(for: $0.element) == hash ? $0.offset + 1 : nil }
            return OriginalIssue(id: hash, isPrimary: note.sourceHash == hash, pageNumbers: numbers, problem: problem)
        }.sorted { $0.isPrimary && !$1.isPrimary }
    }

    func verifyUndoSource(_ page: NotePage, in note: Notebook) throws {
        guard let hash = note.hash(for: page) else { return }
        guard try originalHashes(note, includeHistory: true).contains(hash) else { throw NoteError.invalid("撤销记录引用了未知的原件") }
        if problem(with: hash) != nil { throw UndoSourceUnavailable() }
    }

    public func restoreOriginal(for document: UUID, hash: String, from selection: URL) throws {
        let access = selection.startAccessingSecurityScopedResource()
        defer { if access { selection.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: selection, options: [], error: &coordinationError) { url in
            result = Result {
                try db.transaction {
                    let note = try notebook(document)
                    guard try originalHashes(note, includeHistory: true).contains(hash) else { throw NoteError.invalid("此笔记本未引用所选原件") }
                    let temp = root.appendingPathComponent(UUID().uuidString + ".import")
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try FileManager.default.copyItem(at: url, to: temp)
                    let attrs = try FileManager.default.attributesOfItem(atPath: temp.path)
                    guard attrs[.type] as? FileAttributeType == .typeRegular else { throw NoteError.invalid("请选择 PDF 文件") }
                    let actual = try Self.hash(temp)
                    guard actual == hash else { throw NoteError.invalid(String(localized: "所选文件的 SHA-256 不匹配。\n期望：\(hash)\n实际：\(actual)")) }
                    guard problem(with: hash) != nil else { return }
                    let file = try FileHandle(forReadingFrom: temp)
                    defer { try? file.close() }
                    try file.synchronize()
                    guard rename(temp.path, asset(hash).path) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw NoteError.invalid("文件提供者未返回可读文件") }
        try result.get()
    }
}

public struct UndoSourceUnavailable: LocalizedError {
    public var errorDescription: String? { String(localized: "恢复此页需先修复 PDF 原件") }
}
