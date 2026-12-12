import DocumentCore
import Foundation

/// The provider can revoke its URL as soon as the file representation returns.
final class DroppedLibraryFile:Sendable {
    let file:URL
    private let directory:URL

    init(_ source:URL,extension ext:String) throws {
        let name = source.lastPathComponent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let leaf = source.pathExtension.lowercased() == ext || (ext == "jpeg" && source.pathExtension.lowercased() == "jpg") ? name : source.deletingPathExtension().lastPathComponent+"."+ext
        guard !leaf.isEmpty,leaf != ".",leaf != ".." else { throw NoteError.invalid(String(localized: "拖入的文件名称无效")) }
        directory = folder; file = folder.appendingPathComponent(leaf)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        guard try source.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else { throw NoteError.invalid(String(localized: "请拖入文件")) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        do { try FileManager.default.copyItem(at:source,to:file) }
        catch { try? FileManager.default.removeItem(at:folder); throw error }
    }

    deinit { try? FileManager.default.removeItem(at:directory) }
}
