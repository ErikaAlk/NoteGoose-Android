import CSQLite
import CryptoKit
import DocumentCore
import Foundation
import NativeDocumentIO

extension NotebookStore {
    // Startup collection and backup must agree about the lifetime of a blob.
    // Use the schema version, so a missing required table aborts collection.
    static func vaultResources(in database:Database) throws -> [(LibraryArchive.Kind,String)] {
        guard let version = try database.query("PRAGMA user_version",read:{ sqlite3_column_int($0,0) }).first else {
            throw NoteError.invalid("无法读取资料库变更状态")
        }
        var resources = [(LibraryArchive.Kind,String)]()
        var pdf = "SELECT hash FROM docs WHERE hash IS NOT NULL UNION SELECT hash FROM document_assets"
        if version >= 27 {
            pdf += " UNION SELECT hash FROM pdf_templates"
        }
        var queries = [(LibraryArchive.Kind.pdf,pdf+" ORDER BY hash"),
                             (.image,"SELECT hash FROM image_resources ORDER BY hash")]
        if version >= 23 {
            queries.append((.audio,"SELECT hash FROM audio_resources ORDER BY hash"))
        }
        if version >= 31 {
            queries = queries.map { kind,query in
                (kind,"SELECT hash FROM ("+query+") UNION SELECT hash FROM version_assets WHERE kind='"+kind.rawValue+"' ORDER BY hash")
            }
        }
        for (kind,query) in queries {
            let hashes: [String] = try database.query(query) { row in
                guard let text = sqlite3_column_text(row,0) else { throw NoteError.invalid("资料库缺少资源哈希") }
                return String(cString:text)
            }
            for hash in hashes {
                guard NativePackage.validHash(hash) else { throw NoteError.invalid("资料库中的资源哈希无效") }
                resources.append((kind,hash))
            }
        }
        return resources
    }

    public func exportLibraryBackup(to destination:URL,progress:Progress? = nil) async throws {
        let temp = try NativePackage.directory()
        defer { try? FileManager.default.removeItem(at:temp) }
        let notes = temp.appendingPathComponent("notes.sqlite"), positions = temp.appendingPathComponent("reading.sqlite")
        _ = try readingDatabase()
        try await Task.detached {
            let body = try Database(self.root.appendingPathComponent("notes.sqlite"),readOnly:true)
            let reader = try Database(self.root.appendingPathComponent("reading.sqlite"),readOnly:true)
            // Pin both WAL views while taking the snapshots. Writing from this
            // store, or from another window, can continue on its own connection.
            try body.transaction(write:false) {
                try reader.transaction(write:false) {
                    if try !body.query("SELECT 1 FROM recording_drafts LIMIT 1",read:{ _ in true }).isEmpty {
                        throw NoteError.invalid("资料库中有未保存的录音，请先在对应笔记的文档音频中保存草稿")
                    }
                    try body.run("SELECT rootpage FROM sqlite_schema LIMIT 1")
                    try reader.run("SELECT rootpage FROM sqlite_schema LIMIT 1")
                    try body.backup(to:notes,progress:progress)
                    try reader.backup(to:positions,progress:progress)
                }
            }
            let resources = try Self.vaultResources(in:Database(notes,readOnly:true))
            var files = [(LibraryArchive.Entry,URL)]()
            for (kind,url) in [(LibraryArchive.Kind.notes,notes),(.reading,positions)] {
                files.append((try LibraryArchive.Entry(kind,hash:Self.hash(url),file:url),url))
            }
            for (kind,hash) in resources {
                let file: URL
                switch kind {
                case .pdf: file = self.asset(hash)
                case .image: file = self.imageURL(hash)
                case .audio: file = self.audioURL(hash)
                default: throw NoteError.invalid("无效的资料库资源类别")
                }
                files.append((try LibraryArchive.Entry(kind,hash:hash,file:file),file))
            }
            try LibraryArchive.write(files,to:destination,progress:progress)
        }.value
    }

    /// Publish a validated, independently editable copy. Existing library directories are never opened for writing.
    public static func restoreLibraryBackup(_ selection:URL,to destination:URL,progress:Progress? = nil) async throws {
        let files = FileManager.default
        let scratch = destination.deletingLastPathComponent().appendingPathComponent(".restore-"+UUID().uuidString)
        try files.createDirectory(at:scratch,withIntermediateDirectories:true)
        defer { try? files.removeItem(at:scratch) }
        try await Task.detached {
            let access = selection.startAccessingSecurityScopedResource()
            defer { if access { selection.stopAccessingSecurityScopedResource() } }
            var error: NSError?
            var result: Result<[LibraryArchive.Entry],Error>?
            NSFileCoordinator().coordinate(readingItemAt:selection,options:[],error:&error) { source in
                result = Result { try LibraryArchive.unpack(source,into:scratch,progress:progress) }
            }
            if let error { throw error }
            guard let result else { throw NoteError.invalid("无法读取资料库备份") }
            try await Self.verifyBackup(at:scratch,entries:result.get())
            if progress?.isCancelled == true { throw CancellationError() }
            try files.moveItem(at:scratch,to:destination)
        }.value
    }

    private static func verifyBackup(at scratch:URL,entries:[LibraryArchive.Entry]) async throws {
        // Keep accepting v1 archives after the live schema grows. These fingerprints
        // identify the v22 document schema and v3 reading schema shipped with the format.
        let historical: [String:[Int32:String]] = [
            "notes.sqlite":[31:"d7ee82465044823ebfae595cfb13f109ea629e0bce13fa086b4d2ec3a34b6dda",30:"b4beb7aebb82ea8e98b0fb5ce50761c38383edfb434416a38e837ac2687a8121",29:"b4beb7aebb82ea8e98b0fb5ce50761c38383edfb434416a38e837ac2687a8121",28:"b4beb7aebb82ea8e98b0fb5ce50761c38383edfb434416a38e837ac2687a8121",27:"21cbea1a1c66cf3def34f7070ff46efa3455d4634b844c97782251ba7260b538",26:"eabe91b9784878f42ae149376205a0a1eb44f0fb3f124887ac78052dae237623",25:"eabe91b9784878f42ae149376205a0a1eb44f0fb3f124887ac78052dae237623",24:"b64890fdd0979d17942b61641216ed97b03fdad5a99d6d850c3a092720c7928f",23:"229fb4fcaa82e21cbc0109a170221e1927c93918c661c9699eef657af598d905",22:"405ee83c0df119153608fb1c03914f363b85cf2c0526ab03c2612ad21c1a1edf"],
            "reading.sqlite":[3:"05c2c67b12d390944b6dfc2bebba520a91bf5e525bd2e2ccb346169893d7212f"]
        ]
        let clean = try NativePackage.directory()
        defer { try? FileManager.default.removeItem(at:clean) }
        let reference = try NotebookStore(root:clean)
        _ = try await reference.recentDocuments()
        func schema(_ db:Database) throws -> [String] {
            try db.query("SELECT type || ':' || name || ':' || sql FROM sqlite_schema WHERE sql IS NOT NULL AND name NOT GLOB 'sqlite_*' ORDER BY type,name") {
                String(cString:sqlite3_column_text($0,0))
            }
        }
        for filename in ["notes.sqlite","reading.sqlite"] {
            let candidate = try Database(scratch.appendingPathComponent(filename),readOnly:true)
            try candidate.run("PRAGMA trusted_schema=OFF")
            let baseline = try Database(clean.appendingPathComponent(filename),readOnly:true)
            func version(_ db:Database) throws -> Int32? { try db.query("PRAGMA user_version") { sqlite3_column_int($0,0) }.first }
            let statements = try schema(candidate), storedVersion = try version(candidate)
            let fingerprint = SHA256.hash(data:Data(statements.joined(separator:"\0").utf8)).map { String(format:"%02x",$0) }.joined()
            let legacy = storedVersion.flatMap { historical[filename]?[$0] } == fingerprint
            let current = try storedVersion == version(baseline) && statements == schema(baseline)
            guard legacy || current else {
                throw NoteError.invalid("备份中的数据库版本或结构无法识别")
            }
            let integrity = try candidate.query("PRAGMA integrity_check(1)") { String(cString:sqlite3_column_text($0,0)) }
            guard integrity == ["ok"], try candidate.query("PRAGMA foreign_key_check",read:{ _ in true }).isEmpty else {
                throw NoteError.invalid("备份数据库未通过完整性检查")
            }
            if filename == "notes.sqlite" {
                let required = try vaultResources(in:candidate)
                let resourceNames = Set(required.map { kind,hash in switch kind {
                    case .pdf: return "assets/"+hash+".pdf"
                    case .image: return "images/"+hash
                    case .audio: return "audio/"+hash
                    default: return ""
                    } })
                guard resourceNames == Set(entries.filter { $0.kind == .pdf || $0.kind == .image || $0.kind == .audio }.map(\.path)) else {
                    throw NoteError.invalid("备份资源与资料库快照不匹配")
                }
                if (storedVersion ?? 0) >= 23 {
                    _ = try candidate.query("SELECT id,hash,payload FROM doc_audio") { row in
                        let clip = try PropertyListDecoder().decode(DocumentAudio.self,from:Database.data(row,2))
                        guard clip.id.uuidString == String(cString:sqlite3_column_text(row,0)),
                              clip.resource.hash == String(cString:sqlite3_column_text(row,1)),
                              resourceNames.contains("audio/"+clip.resource.hash),clip.resource.durationMS > 0 else {
                            throw NoteError.invalid("备份音频元数据与原件不一致")
                        }
                    }
                }
                if (storedVersion ?? 0) >= 24, try !candidate.query("SELECT 1 FROM recording_drafts LIMIT 1",read:{ _ in true }).isEmpty {
                    throw NoteError.invalid("备份中存在未封存的录音")
                }
                if (storedVersion ?? 0) >= 31 {
                    // TEXT PRIMARY KEY alone permits NULL in a SQLite rowid table.
                    guard try candidate.query("SELECT 1 FROM notebook_versions WHERE id IS NULL LIMIT 1",read:{ _ in true }).isEmpty else {
                        throw NoteError.invalid("历史版本身份损坏")
                    }
                    try NotebookStore.validateHistory(in:candidate)
                }
                if (storedVersion ?? 0) >= 32 {
                    _ = try candidate.query("SELECT id,hash,doc FROM shared_deliveries") { row in
                        guard let id = sqlite3_column_text(row,0), UUID(uuidString:String(cString:id)) != nil,
                              NativePackage.validHash(String(cString:sqlite3_column_text(row,1))),
                              UUID(uuidString:String(cString:sqlite3_column_text(row,2))) != nil else {
                            throw NoteError.invalid("备份中的文件接收记录无效")
                        }
                    }
                }
                try validateBackupContents(candidate,resources:resourceNames)
            } else {
                _ = try candidate.query("SELECT document FROM visits") { row in
                    guard let key = sqlite3_column_text(row,0),UUID(uuidString:String(cString:key)) != nil else {
                        throw NoteError.invalid("最近访问记录无效")
                    }
                }
            }
        }
    }

    // SQLite's foreign keys do not describe the identities stored in binary
    // property lists or the inner join that determines which ink is visible.
    private static func validateBackupContents(_ db:Database,resources:Set<String>) throws {
        let invalid = NoteError.invalid("备份数据库未通过完整性检查")
        let decoder = PropertyListDecoder()
        guard try db.query("SELECT 1 FROM strokes LEFT JOIN stroke_order ON stroke=id WHERE sequence IS NULL LIMIT 1",read:{ _ in true }).isEmpty else {
            throw invalid
        }
        _ = try db.query("SELECT docs.id,metadata,library.doc,revision FROM docs LEFT JOIN library ON library.doc=docs.id") { row in
            guard let id = sqlite3_column_text(row,0),sqlite3_column_type(row,2) != SQLITE_NULL,
                  sqlite3_column_int64(row,3) >= 0 else { throw invalid }
            let book = try decoder.decode(Notebook.self,from:Database.data(row,1))
            let pages = try db.query("SELECT id FROM pages WHERE doc=?",[.text(book.id.uuidString)]) { page in
                guard let key = sqlite3_column_text(page,0) else { throw invalid }
                return String(cString:key)
            }
            guard book.id.uuidString == String(cString:id),!pages.isEmpty,pages.count == book.pages.count,
                  Set(pages) == Set(book.pages.map { $0.id.uuidString }) else { throw invalid }
            let hashes = book.pages.compactMap(book.hash(for:)) + [book.sourceHash].compactMap { $0 }
            guard hashes.allSatisfy({ resources.contains("assets/"+$0+".pdf") }) else {
                throw NoteError.invalid("备份笔记本引用了无效原件")
            }
        }
        func objects<T: Decodable & Identifiable>(_ type:T.Type,query:String) throws where T.ID == UUID {
            _ = try db.query(query) { row in
                guard let id = sqlite3_column_text(row,0),
                      let object = try? decoder.decode(type,from:Database.data(row,1)),
                      object.id.uuidString == String(cString:id) else { throw invalid }
                if let image = object as? PageImage {
                    guard let hash = sqlite3_column_text(row,2),image.resource.hash == String(cString:hash) else { throw invalid }
                }
            }
        }
        try objects(Stroke.self,query:"SELECT id,payload FROM strokes")
        try objects(TextBox.self,query:"SELECT id,payload FROM text_boxes")
        try objects(PageShape.self,query:"SELECT id,payload FROM page_shapes")
        try objects(PageImage.self,query:"SELECT id,payload,hash FROM page_images")
    }
}
