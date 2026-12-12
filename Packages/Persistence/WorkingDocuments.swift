import CSQLite
import DocumentCore
import Foundation
import NativeDocumentIO
import NativeDocumentReader

private actor DocumentOpenQueue {
    static let shared = DocumentOpenQueue()
    private struct Key: Hashable { let library, file: URL }
    private var pending = [Key:Task<Notebook,Error>]()
    private var last = [URL:(UUID,Task<Notebook,Error>)]()

    func open(library: URL, file: URL, ownedImport: Bool = false,
              perform: @escaping @Sendable () async throws -> Notebook) async throws -> Notebook {
        let key = Key(library:library,file:file.standardizedFileURL)
        if let task = pending[key] { return try await task.value }
        // Identical packages at distinct URLs may be opened by two scenes
        // while rebuilding the same index. Only one may adopt the original ID.
        let previous = last[library]?.1, token = UUID()
        let task = Task {
            _ = try? await previous?.value
            try Task.checkCancellation()
            return try await perform()
        }
        last[library] = (token,task)
        pending[key] = task
        defer {
            pending[key] = nil
            if last[library]?.0 == token { last[library] = nil }
        }
        // A Files import owns its newly published target. An ordinary window or
        // a later waiter must not cancel a different owner's shared open.
        if ownedImport {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
        }
        return try await task.value
    }
}

extension NotebookStore {
    private struct FileLink: Codable {
        var bookmark: Data
        let writer: UUID
        var digest: Data
        var revision: Int
        var fileRevision: Int?
        var path: String? = nil
        // Private to this writer. Never trust an imported package to name files to remove.
        var retired: [NativePackage.Entry]? = nil

        func accepts(_ state: NotebookFilePackage.State, localRevision: Int) -> Bool {
            if digest == state.digest { return true }
            // A crash may leave a fully published manifest but the previous
            // binding, including when only its reading position changed.
            return state.manifest.fileWriter == writer && state.manifest.revision >= (fileRevision ?? revision)
                && state.manifest.revision <= localRevision
        }

        func url() throws -> URL {
            var stale = false
            return try URL(resolvingBookmarkData:bookmark,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
        }
    }

    private var linksDirectory: URL { root.appendingPathComponent("DocumentLinks",isDirectory:true) }
    private func linkURL(_ id: UUID) -> URL { linksDirectory.appendingPathComponent(id.uuidString) }
    private func link(_ id: UUID) throws -> FileLink? {
        let url = linkURL(id)
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        return try decoder.decode(FileLink.self,from:Data(contentsOf:url))
    }
    private func bind(_ id: UUID, at url: URL, writer: UUID, digest: Data, revision: Int,
                      fileRevision: Int? = nil, retired:[NativePackage.Entry]? = nil) throws {
        let bookmark = try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let link = FileLink(bookmark:bookmark,writer:writer,digest:digest,revision:revision,fileRevision:fileRevision ?? revision,
                            path:path,retired:retired)
        try FileManager.default.createDirectory(at:linksDirectory,withIntermediateDirectories:true)
        try encoder.encode(link).write(to:linkURL(id),options:.atomic)
    }

    public func workingFile(for id: UUID) throws -> URL? { try link(id)?.url() }

    /// A window can resume from SQLite without opening the Files item again.
    /// Read the shared publication checkpoint, including commits by other scenes.
    public func hasUnpublishedEdits(_ id:UUID) throws -> Bool {
        guard let binding = try link(id) else { return true }
        return try revision(id) != binding.revision
    }

    private func existingBinding(at url: URL, preferred: UUID) throws -> (UUID,FileLink)? {
        guard FileManager.default.fileExists(atPath:linksDirectory.path) else { return nil }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        func matching(_ id:UUID) throws -> (UUID,FileLink)? {
            guard let value = try link(id), let current = try? value.url(),
                  current.standardizedFileURL.resolvingSymlinksInPath().path == path else { return nil }
            return (id,value)
        }
        if let match = try matching(preferred) { return match }
        let hint = workingPathHints[path]
        if let hint, hint != preferred, let match = try matching(hint) { return match }
        workingPathHints.removeValue(forKey:path)
        let ids = try FileManager.default.contentsOfDirectory(atPath:linksDirectory.path).compactMap(UUID.init(uuidString:))
        for id in ids where id != preferred && id != hint {
            if let match = try matching(id) { workingPathHints[path] = id; return match }
        }
        return nil
    }

    private func revision(_ id: UUID) throws -> Int {
        guard let n = try db.query("SELECT revision FROM docs WHERE id=?",[.text(id.uuidString)],read:{ Int(sqlite3_column_int64($0,0)) }).first else {
            throw NoteError.invalid("找不到文稿的本机编辑记录")
        }
        return n
    }

    private static func coordinatedWrite<T>(_ url: URL, _ write: (URL) throws -> T) throws -> T {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?, result: Result<T,Error>?
        NSFileCoordinator().coordinate(writingItemAt:url,options:[],error:&error) { actual in result = Result { try write(actual) } }
        if let error { throw error }
        guard let result else { throw NoteError.invalid("文件提供者未允许写入文稿") }
        return try result.get()
    }

    /// Publish the package first, then its rebuildable local binding. Never
    /// replace an unrelated file, including a name collision during migration.
    public func createWorkingFile(_ id: UUID, in folder: URL) throws -> URL {
        if let existing = try workingFile(for:id) { try saveWorkingFile(id); return existing }
        let snapshot = try snapshot(id), position = try readingPosition(for:id)
        let fm = FileManager.default
        let stem = Self.documentFilename(snapshot.document.title)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        return try Self.coordinatedWrite(folder) { directory in
            // Another window may have published while the coordinator waited.
            if let existing = try workingFile(for:id) { return existing }
            try fm.createDirectory(at:linksDirectory,withIntermediateDirectories:true)
            let intent = linksDirectory.appendingPathComponent(id.uuidString+".creating")
            let writer: UUID
            if fm.fileExists(atPath:intent.path) {
                guard let saved = UUID(uuidString:try String(contentsOf:intent,encoding:.utf8)) else { throw NoteError.invalid("文稿创建记录损坏") }
                writer = saved
            } else {
                writer = UUID(); try Data(writer.uuidString.utf8).write(to:intent,options:.atomic)
            }
            var name = stem, suffix = 1
            // Resume an interrupted publication without claiming another document.
            while true {
                let file = directory.appendingPathComponent(name + NotebookFileKind.working.suffix,isDirectory:true)
                if !fm.fileExists(atPath:file.path) { break }
                if let state = try? NotebookFilePackage.read(file), state.manifest.document.id == id,
                   state.manifest.fileWriter == writer {
                    try NotebookFilePackage.verifyObjects(state,in:file)
                    try bind(id,at:file,writer:writer,digest:state.digest,revision:state.manifest.revision)
                    try? fm.removeItem(at:intent)
                    return file
                }
                suffix += 1; name = "\(stem) (\(suffix))"
            }
            let file = directory.appendingPathComponent(name + NotebookFileKind.working.suffix,isDirectory:true)
            let temp = directory.appendingPathComponent("."+UUID().uuidString,isDirectory:true)
            defer { try? fm.removeItem(at:temp) }
            let state = try NotebookFilePackage.write(snapshot,at:temp,replacing:nil,writer:writer,position:position,pdf:asset,image:imageURL,audio:audioURL)
            try fm.moveItem(at:temp,to:file)
            try bind(id,at:file,writer:writer,digest:state.digest,revision:snapshot.revision)
            try? fm.removeItem(at:intent)
            return file
        }
    }

    public nonisolated static func documentFilename(_ title: String) -> String {
        let excluded = CharacterSet(charactersIn:"/:").union(.controlCharacters)
        let clean = title.components(separatedBy:excluded).joined(separator:"-")
            .trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:".")))
        var stem = ""
        for c in clean {
            guard stem.utf8.count + String(c).utf8.count <= 200 else { break }
            stem.append(c)
        }
        return stem.isEmpty ? String(localized: "笔记") : stem
    }

    public func saveWorkingFile(_ id: UUID) throws {
        guard let binding = try link(id) else { throw NoteError.invalid("工作文稿未发布") }
        let url = try binding.url()
        // Don't notify Files of a replacement just for leaving a reader at
        // the already published position. A real update rechecks inside the write.
        if try revision(id) == binding.revision, try Self.readSelectedFile(url, { file in
            let published = try NotebookFilePackage.read(file)
            guard let current = try link(id), current.digest == binding.digest,
                  current.revision == (try revision(id)), published.digest == current.digest else { return false }
            let position = try positionInUnchangedPackage(id,published:published)
            guard position == published.manifest.readingPosition else { return false }
            try NotebookFilePackage.verifyObjects(published,in:file)
            return true
        }) { return }
        try Self.coordinatedWrite(url) { file in
            guard let link = try self.link(id), link.writer == binding.writer,
                  try link.url().standardizedFileURL.resolvingSymlinksInPath().path == file.standardizedFileURL.resolvingSymlinksInPath().path else {
                throw NoteError.invalid("工作文稿未发布")
            }
            let old = try NotebookFilePackage.read(file)
            let localRevision = try revision(id)
            guard link.accepts(old,localRevision:localRevision) else {
                throw NoteError.invalid("文件中的版本已改变，本机编辑仍保留。请从「文件」重开以查看外部版本。")
            }
            let state: NotebookFilePackage.State
            if localRevision == link.revision {
                let filePosition = try positionInUnchangedPackage(id,published:old)
                if filePosition == old.manifest.readingPosition {
                    try NotebookFilePackage.verifyObjects(old,in:file)
                    state = old
                }
                else {
                    state = try NotebookFilePackage.update(old,at:file,pages:[],revision:old.manifest.revision,cues:old.manifest.cues,
                                                           writer:link.writer,position:filePosition)
                }
            } else {
                let position = try readingPosition(for:id)
                if old.manifest.document.id == id, let result = try updateWrittenPages(id,in:file,old:old,writer:link.writer,position:position) {
                    state = result
                } else {
                    state = try NotebookFilePackage.write(snapshot(id),at:file,replacing:old,writer:link.writer,position:position,pdf:asset,image:imageURL,audio:audioURL)
                }
            }
            if state.digest != link.digest || localRevision != link.revision {
                // Files outside our Documents tree may be replicated object-by-object.
                // Keep the preceding object generation through anchor-only writes and restarts.
                var pending = link.digest == old.digest ? link.retired : nil
                var expired: [NativePackage.Entry] = []
                if !old.manifest.entries.elementsEqual(state.manifest.entries,by:{ $0.sha256 == $1.sha256 }) {
                    let live = Set(state.manifest.entries.map(\.sha256))
                    let removed = old.manifest.entries.filter { !live.contains($0.sha256) }
                    if !removed.isEmpty {
                        expired = pending ?? []
                        if LocalDocuments.contains(file,in:LocalDocuments.home(for:root)) {
                            expired.append(contentsOf:removed)
                            pending = nil
                        } else {
                            pending = removed
                        }
                    }
                }
                try bind(id,at:file,writer:link.writer,digest:state.digest,revision:localRevision == link.revision ? localRevision : state.manifest.revision,
                         fileRevision:state.manifest.revision,retired:pending)
                NotebookFilePackage.retire(expired,after:state,in:file)
            }
        }
    }

    private func positionInUnchangedPackage(_ id:UUID,published:NotebookFilePackage.State) throws -> ReadingPosition? {
        let original = published.manifest.document
        if original.id == id { return try readingPosition(for:original) }
        let copy = try notebook(id)
        guard let position = try readingPosition(for:copy) else { return nil }
        guard let index = copy.pages.firstIndex(where:{ $0.id == position.pageID }), original.pages.indices.contains(index) else {
            throw NoteError.invalid("文稿的阅读页已改变")
        }
        return ReadingPosition(pageID:original.pages[index].id,point:position.point,alignment:position.alignment,zoom:position.zoom)
    }

    private func updateWrittenPages(_ id: UUID, in file: URL, old: NotebookFilePackage.State, writer: UUID,
                                    position: ReadingPosition?) throws -> NotebookFilePackage.State? {
        try db.transaction(write:false) {
            let current = try revision(id), previous = old.manifest.revision
            guard current >= previous else { throw NoteError.invalid("本机内容早于文件，未覆盖文稿") }
            if current == previous && position == old.manifest.readingPosition {
                try NotebookFilePackage.verifyObjects(old,in:file)
                return old
            }
            // Read the actual committed revisions. A second window may have
            // edited another page before the first window reaches publication.
            let added = try db.query("""
                SELECT s.page FROM operations o JOIN strokes s ON s.id=o.target
                WHERE o.doc=? AND o.revision>? AND o.command='addStroke'
                """,[.text(id.uuidString),.int(Int64(previous))]) { String(cString:sqlite3_column_text($0,0)) }
            guard added.count == current-previous else { return nil }
            let ids = Set(added)
            let pages = try old.manifest.document.pages.filter { ids.contains($0.id.uuidString) }.map(committedPage)
            guard pages.count == ids.count else { return nil }
            // Ink can arrive from a window that was still showing a rotated page.
            // Let the full writer choose the format when the old one cannot encode it.
            let version = old.manifest.version
            if version < 5 && pages.contains(where: { page in
                page.strokes.contains { $0.link != nil || (version < 2 && $0.rotation != nil) }
            }) { return nil }
            // As in snapshot(), keep deleted pages' cues in SQLite for undo only.
            let cues = try old.manifest.audio.map { clips in
                let included = Set(old.manifest.document.pages.map(\.id))
                return try clips.flatMap { try audioCues(for:$0.id) }.filter { included.contains($0.page) }
            }
            return try NotebookFilePackage.update(old,at:file,pages:pages,revision:current,cues:cues?.isEmpty == true ? nil : cues,
                                                  writer:writer,position:position)
        }
    }

    /// Resolve by file location, not embedded UUID: a Files duplicate initially
    /// has identical bytes but must receive independent editable identities.
    public nonisolated func openWorkingFile(_ url: URL, preservingConflictsIn folder: URL? = nil,
                                           inspectPDF: @escaping @Sendable (URL)throws->[NotePage]) async throws -> Notebook {
        try await DocumentOpenQueue.shared.open(library:root,file:url) { try await self.readWorkingFile(url,recoveryFolder:folder,inspectPDF:inspectPDF) }
    }

    nonisolated func openImportedPackage(_ url:URL, destination:URL,
                                        inspectPDF:@escaping @Sendable (URL)throws->[NotePage]) async throws -> Notebook {
        try Task.checkCancellation()
        return try await DocumentOpenQueue.shared.open(library:root,file:url,ownedImport:true) {
            try await self.readWorkingFile(url,recoveryFolder:destination,inspectPDF:inspectPDF)
        }
    }

    private func readWorkingFile(_ url: URL, recoveryFolder: URL?, inspectPDF: @escaping @Sendable (URL)throws->[NotePage]) async throws -> Notebook {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // Another scene can publish a new anchor without changing the document
        // revision. Read the manifest, local binding and objects under one grant.
        let (state,old,acceptedRevision) = try Self.readSelectedFile(url) { file -> (NotebookFilePackage.State,(UUID,FileLink)?,Int?) in
            let state = try NotebookFilePackage.read(file)
            let preferred = state.manifest.document.id
            let location = try existingBinding(at:url,preferred:preferred)
            // A provider can implement a move as copy + delete, invalidating the
            // bookmark. Compare the original digest BEFORE trusting the new path.
            var old = location
            if old == nil, let previous = try self.link(preferred),
               let path = (try? previous.url().path) ?? previous.path,
               !FileManager.default.fileExists(atPath:path) || path == url.standardizedFileURL.resolvingSymlinksInPath().path {
                old = (preferred,previous)
            }
            guard let (id,link) = old, let local = try? revision(id), link.accepts(state,localRevision:local) else {
                return (state,old,nil)
            }
            try NotebookFilePackage.verifyObjects(state,in:file)
            // A provider that bypasses coordination can still replace the manifest.
            guard try NotebookFilePackage.verifiedDigest(file) == state.digest else {
                throw NoteError.invalid("文稿在打开期间改变，请重新打开")
            }
            if location == nil {
                try bind(id,at:url,writer:link.writer,digest:link.digest,revision:link.revision,fileRevision:link.fileRevision,retired:link.retired)
            }
            return (state,old,local)
        }
        if let (id,link) = old, let local = acceptedRevision {
            // Never request a coordinated write while still inside the read.
            if local != link.revision || state.digest != link.digest { try saveWorkingFile(id) }
            return try adoptFileName(id,at:url)
        }
        if old == nil, let recovered = try recoverFileLink(at:url,state:state) { return recovered }
        let imported = try await importNative(url,copyIfPresent:true,inspectPDF:inspectPDF)
        // Preserve the old local working copy (including its history) if a
        // provider delivered different content. Never publish it over the new file.
        let installed = try Self.readSelectedFile(url,NotebookFilePackage.read)
        guard installed.digest == state.digest else { throw NoteError.invalid("文稿在打开期间改变，请重新打开") }
        if let (id,link) = old, id != imported.id {
            if try revision(id) != link.revision {
                // Publish the dirty local branch before handing the external
                // file to its incoming version. Keep both notebook histories.
                let folder = (recoveryFolder ?? url.deletingLastPathComponent()).appendingPathComponent(String(localized:"冲突副本"),isDirectory:true)
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let copy = folder.appendingPathComponent(Self.documentFilename(try notebook(id).title)+"-"+UUID().uuidString + NotebookFileKind.working.suffix,isDirectory:true)
                let temp = folder.appendingPathComponent("."+UUID().uuidString,isDirectory:true)
                defer { try? FileManager.default.removeItem(at:temp) }
                let saved = try NotebookFilePackage.write(snapshot(id),at:temp,replacing:nil,writer:link.writer,
                                                          position:readingPosition(for:id),pdf:asset,image:imageURL,audio:audioURL)
                try FileManager.default.moveItem(at:temp,to:copy)
                try bind(id,at:copy,writer:link.writer,digest:saved.digest,revision:saved.manifest.revision)
            } else { try FileManager.default.removeItem(at:linkURL(id)) }
        }
        try bind(imported.id,at:url,writer:UUID(),digest:state.digest,revision:state.manifest.revision)
        if let anchor = state.manifest.readingPosition, anchor.isValid,
           let index = state.manifest.document.pages.firstIndex(where:{ $0.id == anchor.pageID }) {
            let restored = ReadingPosition(pageID:imported.pages[index].id,point:anchor.point,alignment:anchor.alignment,zoom:anchor.zoom)
            try saveReadingPosition(restored,for:imported.id)
        }
        return try adoptFileName(imported.id,at:url)
    }

    /// Losing only the file-link index must not manufacture a second copy of
    /// every existing notebook or discard its undo history. Reattach only if
    /// every independently validated file record matches the local checkpoint.
    private func recoverFileLink(at url: URL, state: NotebookFilePackage.State) throws -> Notebook? {
        let manifest = state.manifest, id = manifest.document.id
        guard try link(id) == nil, let local = try? snapshot(id), local.document == manifest.document,
              local.revision == manifest.revision, local.audio == manifest.audio ?? [],
              local.cues == manifest.cues ?? [], local.tags == manifest.tags ?? [] else { return nil }
        let matches = try Self.readSelectedFile(url) { file in
            let directory = try NativePackage.directory()
            defer { try? FileManager.default.removeItem(at:directory) }
            let verified = try NativePackage.unpack(file,in:directory)
            let pages = verified.entries.enumerated().filter { $0.element.kind == .page }
            guard pages.count == local.pages.count, try NotebookFilePackage.read(file).digest == state.digest else { return false }
            for ((index,entry),page) in zip(pages,local.pages) {
                let data = try Data(contentsOf:directory.appendingPathComponent(String(index)),options:.mappedIfSafe)
                guard entry.key == page.page.id.uuidString, verified.supportsColors(of:page),
                      try decoder.decode(CommittedPage.self,from:data) == page else { return false }
            }
            return true
        }
        guard matches else { return nil }
        try bind(id,at:url,writer:UUID(),digest:state.digest,revision:local.revision)
        return try adoptFileName(id,at:url)
    }

    private func adoptFileName(_ id: UUID, at url: URL) throws -> Notebook {
        let name = url.deletingPathExtension().lastPathComponent
        let current = try notebook(id)
        if current.title == name { return current }
        if let link = try link(id) {
            let before = try revision(id)
            try perform(.rename(id,title:name))
            // Only the rename is already represented by the file name. Never
            // acknowledge another window's intervening, unpublished edit.
            if before == link.revision, try revision(id) == before + 1 {
                try bind(id,at:url,writer:link.writer,digest:link.digest,revision:before+1,fileRevision:link.fileRevision ?? before,retired:link.retired)
            }
        }
        return try notebook(id)
    }

    // Only a previously validated binding at the same location can qualify.
    // An unbound Files duplicate with identical bytes still needs its own ID.
    struct IndexedWorkingFile {
        let id:UUID, revision:Int, digest:Data
    }

    func indexedWorkingFiles() throws -> [URL:IndexedWorkingFile] {
        var result = [URL:IndexedWorkingFile]()
        var seen = Set<URL>()
        let rows = try db.query("""
            SELECT library.doc,library.title,docs.revision FROM library JOIN docs ON docs.id=library.doc
            WHERE library.trashed=0
            """) { row in
                (UUID(uuidString:String(cString:sqlite3_column_text(row,0))),
                 String(cString:sqlite3_column_text(row,1)),Int(sqlite3_column_int64(row,2)))
            }
        for (id,title,revision) in rows {
            guard let id, let binding = try link(id), let url = try? binding.url() else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath()
            guard seen.insert(path).inserted else { result.removeValue(forKey:path); continue }
            if binding.revision == revision, title == url.deletingPathExtension().lastPathComponent {
                result[path] = IndexedWorkingFile(id:id,revision:revision,digest:binding.digest)
            }
        }
        workingPathHints = Dictionary(result.map { ($0.key.path,$0.value.id) },uniquingKeysWith:{ first,_ in first })
        return result
    }

    func matchesIndexedFile(_ file:URL,entry:IndexedWorkingFile) throws -> Bool {
        try Self.readSelectedFile(file) { coordinated in
            // Another window can change the SQLite revision while the directory is scanned.
            try revision(entry.id) == entry.revision && NotebookFilePackage.verifiedDigest(coordinated) == entry.digest
        }
    }

    /// Hide unavailable files, but retain the publication checkpoint for
    /// unsaved revisions so a temporary outage cannot detach local edits.
    public func discardUnavailableWorkingLinks() throws {
        _ = try liveWorkingDocumentIDs()
    }

    func liveWorkingDocumentIDs(checked:[UUID:URL] = [:]) throws -> Set<UUID> {
        var present = Set<UUID>()
        let fm = FileManager.default
        guard fm.fileExists(atPath:linksDirectory.path) else { return [] }
        for name in try fm.contentsOfDirectory(atPath:linksDirectory.path) {
            guard let id = UUID(uuidString:name) else { continue }
            if let url = checked[id],fm.fileExists(atPath:url.path) {
                present.insert(id)
                continue
            }
            guard let link = try link(id) else { continue }
            guard let url = try? link.url(),fm.fileExists(atPath:url.path) else {
                if try revision(id) == link.revision { try fm.removeItem(at:linkURL(id)) }
                continue
            }
            present.insert(id)
        }
        return present
    }

    /// The UI uses only documents that still exist as files. The SQLite rows
    /// remain a rebuildable cache; a deleted/moved file must not appear as a
    /// ghost entry in search, tabs or recent documents.
    public func fileCatalog(in home:URL? = nil) throws -> LibraryCatalog {
        let raw = try catalog()
        let present = Set(raw.entries.compactMap { entry -> UUID? in
            guard !entry.trashed,let url = try? workingFile(for:entry.id),
                  FileManager.default.fileExists(atPath:url.path) else { return nil }
            if let home, !LocalDocuments.contains(url,in:home) { return nil }
            return entry.id
        })
        return LibraryCatalog(folders:[],entries:raw.entries.filter { present.contains($0.id) })
    }

    /// Remove link records whose file was deleted from the app's working
    /// folder. Files outside that folder stay linked so a provider that is
    /// temporarily offline is not mistaken for a deletion.
    public func pruneMissingWorkingFiles(in folder: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath:linksDirectory.path) else { return }
        let links = try fm.contentsOfDirectory(atPath:linksDirectory.path)
        let prefix = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        for name in links {
            guard let id = UUID(uuidString:name),let link = try link(id) else { continue }
            let path = (try? link.url())?.standardizedFileURL.resolvingSymlinksInPath().path ?? link.path
            guard let path,path.hasPrefix(prefix),!fm.fileExists(atPath:path) else { continue }
            if try revision(id) == link.revision { try fm.removeItem(at:linkURL(id)) }
        }
    }
}
