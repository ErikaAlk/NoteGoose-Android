package click.erikaalk.notegoose

import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import androidx.sqlite.driver.bundled.SQLITE_OPEN_READONLY
import java.io.File

internal fun SQLiteStatement.string(index: Int) = if (isNull(index)) null else getText(index)

internal fun <T> SQLiteConnection.query(sql: String, vararg args: Any?, read: SQLiteStatement.() -> T): List<T> =
    prepare(sql).use { statement ->
        args.forEachIndexed { i, v ->
            val index = i + 1
            when (v) {
                null -> statement.bindNull(index)
                is String -> statement.bindText(index, v)
                is ByteArray -> statement.bindBlob(index, v)
                is Long -> statement.bindLong(index, v)
                is Int -> statement.bindInt(index, v)
                else -> error("不支持的参数类型")
            }
        }
        buildList { while (statement.step()) add(statement.read()) }
    }

internal fun SQLiteConnection.exec(sql: String, vararg args: Any?) {
    query(sql, *args) { Unit }
}

internal fun <T> SQLiteConnection.transaction(action: () -> T): T {
    exec("BEGIN IMMEDIATE")
    try {
        val result = action()
        exec("COMMIT")
        return result
    } finally {
        if (inTransaction()) exec("ROLLBACK")
    }
}

// 与 Packages/Persistence 和 docs/format/BACKUP.md 的 v32/v3 定义一致。
// 原版使用 sqlite_schema 全文指纹检查，缩进也是格式的一部分。
internal object Schema {
    private val notes = listOf(
        "CREATE TABLE docs(id TEXT PRIMARY KEY, metadata BLOB NOT NULL, hash TEXT, revision INTEGER NOT NULL DEFAULT 0)",
        "CREATE TABLE pages(id TEXT PRIMARY KEY, doc TEXT NOT NULL REFERENCES docs(id))",
        "CREATE TABLE strokes(id TEXT PRIMARY KEY, page TEXT NOT NULL REFERENCES pages(id), payload BLOB NOT NULL)",
        "CREATE INDEX strokes_page ON strokes(page)",
        "CREATE TABLE operations(id TEXT PRIMARY KEY, doc TEXT REFERENCES docs(id), revision INTEGER, command TEXT, target TEXT, inverse TEXT, audioID TEXT, offsetMs INTEGER, detail BLOB, undoneBy TEXT, UNIQUE(doc,revision))",
        "CREATE TABLE document_assets(doc TEXT NOT NULL REFERENCES docs(id), hash TEXT NOT NULL, PRIMARY KEY(doc,hash))",
        "CREATE TABLE folders(id TEXT PRIMARY KEY, parent TEXT REFERENCES folders(id), name TEXT NOT NULL)",
        "CREATE UNIQUE INDEX folder_names ON folders(COALESCE(parent,''), name COLLATE NOCASE)",
        "CREATE TABLE library(doc TEXT PRIMARY KEY REFERENCES docs(id), folder TEXT REFERENCES folders(id), title TEXT NOT NULL, trashed INTEGER NOT NULL DEFAULT 0, copiedFrom TEXT)",
        "CREATE INDEX pages_doc ON pages(doc)",
        "CREATE TABLE stroke_order(sequence INTEGER PRIMARY KEY, stroke TEXT NOT NULL UNIQUE)",
        """CREATE TRIGGER assign_stroke_order AFTER INSERT ON strokes BEGIN
    INSERT OR IGNORE INTO stroke_order(stroke) VALUES(NEW.id);
END""",
        """CREATE TABLE redo_stack(
    doc TEXT NOT NULL REFERENCES docs(id), undoRevision INTEGER NOT NULL,
    operation TEXT NOT NULL UNIQUE REFERENCES operations(id), forward BLOB NOT NULL,
    PRIMARY KEY(doc,undoRevision))""",
        """CREATE TRIGGER clear_redo_branch AFTER INSERT ON operations
WHEN NEW.command NOT IN ('undo','redo') BEGIN
    DELETE FROM redo_stack WHERE doc=NEW.doc;
END""",
        "CREATE INDEX operations_undo ON operations(doc,revision DESC) WHERE undoneBy IS NULL AND command NOT IN ('undo','redo')",
        """CREATE TABLE fragment_order(
    child TEXT PRIMARY KEY REFERENCES stroke_order(stroke),
    rootSequence INTEGER NOT NULL, branch TEXT NOT NULL)""",
        """CREATE VIEW ordered_ink AS
SELECT id,page,payload,COALESCE(rootSequence,sequence) AS paintOrder,COALESCE(branch,'') AS branchOrder
FROM strokes JOIN stroke_order ON stroke=id LEFT JOIN fragment_order ON child=id""",
        """CREATE TABLE ink_clipboard(slot INTEGER PRIMARY KEY CHECK(slot=1),
    page TEXT NOT NULL, token TEXT NOT NULL, payload BLOB NOT NULL, kind TEXT NOT NULL DEFAULT 'ink')""",
        "CREATE TABLE text_boxes(id TEXT PRIMARY KEY,page TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE,payload BLOB NOT NULL)",
        "CREATE INDEX text_boxes_page ON text_boxes(page)",
        "CREATE TABLE image_resources(hash TEXT PRIMARY KEY, width INTEGER NOT NULL, height INTEGER NOT NULL)",
        "CREATE TABLE page_images(id TEXT PRIMARY KEY, page TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE, hash TEXT NOT NULL REFERENCES image_resources(hash), payload BLOB NOT NULL)",
        "CREATE INDEX page_images_page ON page_images(page)",
        "CREATE TABLE page_shapes(id TEXT PRIMARY KEY,page TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE,payload BLOB NOT NULL)",
        "CREATE INDEX page_shapes_page ON page_shapes(page)",
        "CREATE TABLE page_layers(page TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE, kind TEXT NOT NULL, object TEXT NOT NULL, position INTEGER NOT NULL, PRIMARY KEY(page,kind,object), UNIQUE(page,position))",
        "CREATE TABLE element_favorites(id TEXT PRIMARY KEY,name TEXT NOT NULL,count INTEGER NOT NULL CHECK(count>0),payload BLOB NOT NULL)",
        "CREATE TABLE object_locks(page TEXT NOT NULL REFERENCES pages(id) ON DELETE CASCADE,kind TEXT NOT NULL,object TEXT NOT NULL,PRIMARY KEY(page,kind,object))",
        "CREATE TABLE audio_resources(hash TEXT PRIMARY KEY NOT NULL)",
        "CREATE TABLE doc_audio(id TEXT PRIMARY KEY NOT NULL,doc TEXT NOT NULL REFERENCES docs(id),hash TEXT NOT NULL REFERENCES audio_resources(hash),payload BLOB NOT NULL)",
        "CREATE TABLE audio_cues(id TEXT PRIMARY KEY NOT NULL,clip TEXT NOT NULL REFERENCES doc_audio(id) ON DELETE CASCADE,offsetMS INTEGER NOT NULL,payload BLOB NOT NULL)",
        "CREATE INDEX audio_cues_time ON audio_cues(clip,offsetMS)",
        "CREATE TABLE recording_drafts(id TEXT PRIMARY KEY NOT NULL,doc TEXT NOT NULL REFERENCES docs(id),payload BLOB NOT NULL)",
        "CREATE TABLE recording_cues(id TEXT PRIMARY KEY NOT NULL,draft TEXT NOT NULL REFERENCES recording_drafts(id) ON DELETE CASCADE,payload BLOB NOT NULL)",
        "CREATE TABLE library_favorites(doc TEXT PRIMARY KEY NOT NULL REFERENCES docs(id))",
        "CREATE TABLE library_tags(doc TEXT NOT NULL REFERENCES docs(id),key TEXT NOT NULL,title TEXT NOT NULL,PRIMARY KEY(doc,key))",
        "CREATE INDEX library_tags_key ON library_tags(key)",
        "CREATE TABLE pdf_templates(id TEXT PRIMARY KEY NOT NULL,name TEXT NOT NULL,hash TEXT NOT NULL,page BLOB NOT NULL)",
        """CREATE TRIGGER clear_transfer_branches BEFORE INSERT ON operations
WHEN NEW.command NOT IN ('undo','redo') BEGIN
    DELETE FROM redo_stack WHERE operation IN (
        WITH RECURSIVE discarded(operation) AS (
            SELECT operation FROM redo_stack WHERE doc=NEW.doc
            UNION
            SELECT dependent.operation FROM discarded
            JOIN operations op ON op.id=discarded.operation AND op.command='transferPages'
            JOIN redo_stack peer ON peer.operation=op.target
            JOIN redo_stack dependent ON dependent.doc=peer.doc AND dependent.undoRevision<=peer.undoRevision
        ) SELECT operation FROM discarded
    );
END""",
        """CREATE TABLE notebook_versions(
    id TEXT PRIMARY KEY, doc TEXT NOT NULL REFERENCES docs(id), label TEXT NOT NULL, created INTEGER NOT NULL,
    revision INTEGER NOT NULL, pageCount INTEGER NOT NULL, digest TEXT NOT NULL, metadata BLOB NOT NULL)""",
        "CREATE INDEX notebook_versions_by_doc ON notebook_versions(doc,created DESC)",
        "CREATE TABLE version_payloads(hash TEXT PRIMARY KEY,content BLOB NOT NULL)",
        """CREATE TABLE version_pages(
    version TEXT NOT NULL REFERENCES notebook_versions(id) ON DELETE CASCADE,
    position INTEGER NOT NULL, hash TEXT NOT NULL REFERENCES version_payloads(hash),PRIMARY KEY(version,position))""",
        """CREATE TABLE version_assets(
    version TEXT NOT NULL REFERENCES notebook_versions(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,hash TEXT NOT NULL,PRIMARY KEY(version,kind,hash))""",
        "CREATE TABLE shared_deliveries(id TEXT PRIMARY KEY, hash TEXT NOT NULL, doc TEXT NOT NULL REFERENCES docs(id))"
    ) + Kind.entries.map {
        val table = it.table
        val kind = it.key
        """CREATE TRIGGER track_${table}_layer AFTER INSERT ON $table
WHEN EXISTS(SELECT 1 FROM page_layers WHERE page=NEW.page)
BEGIN
  INSERT OR IGNORE INTO page_layers(page,kind,object,position)
  SELECT NEW.page,'$kind',NEW.id,MAX(position)+1 FROM page_layers WHERE page=NEW.page;
END"""
    }

    private val reading = listOf(
        "CREATE TABLE positions(document TEXT PRIMARY KEY, anchor BLOB NOT NULL)",
        "CREATE TABLE visits(document TEXT PRIMARY KEY,sequence INTEGER NOT NULL UNIQUE)",
        "CREATE TABLE workspaces(session TEXT PRIMARY KEY,tabs BLOB NOT NULL)",
        "CREATE TABLE window_positions(session TEXT NOT NULL,document TEXT NOT NULL,anchor BLOB NOT NULL,PRIMARY KEY(session,document))"
    )

    fun open(dir: File, main: Boolean, verify: Boolean = false): SQLiteConnection {
        val file = File(dir, if (main) "notes.sqlite" else "reading.sqlite")
        val version = if (main) 32 else 3
        val driver = BundledSQLiteDriver()
        val db = if (verify) driver.open(file.path, SQLITE_OPEN_READONLY) else driver.open(file.path)
        db.exec("PRAGMA trusted_schema=OFF")
        db.exec("PRAGMA foreign_keys=ON")
        val current = db.query("PRAGMA user_version") { getInt(0) }.single()
        if (!verify && current == 0) db.transaction {
            for (statement in if (main) notes else reading) db.exec(statement)
            db.exec("PRAGMA user_version=$version")
        } else require(current == version) { "资料库版本不受支持" }
        val sql = db.query("""SELECT type || ':' || name || ':' || sql FROM sqlite_schema
            WHERE sql IS NOT NULL AND name NOT GLOB 'sqlite_*' ORDER BY type, name""") { getText(0) }
        val hash = sql.joinToString("\u0000").toByteArray().digest().hex()
        val expected = if (main) "6b95a9416f4f06744e1dee5a2e67755e5b2eb17ed603f5530ba648025c4db4f4"
            else "05c2c67b12d390944b6dfc2bebba520a91bf5e525bd2e2ccb346169893d7212f"
        check(hash == expected) { "资料库结构不匹配 $hash" }
        if (verify) {
            require(db.query("PRAGMA integrity_check(1)") { getText(0) } == listOf("ok"))
            require(db.query("PRAGMA foreign_key_check") { getText(0) }.isEmpty())
        }
        return db
    }
}
