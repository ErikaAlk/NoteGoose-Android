import CSQLite
import DocumentCore
import Foundation

extension NotebookStore {
    public nonisolated func recordingURL(_ id:UUID) -> URL {
        root.appendingPathComponent("recordings").appendingPathComponent(id.uuidString+".caf")
    }

    public func startRecordingDraft(document:UUID,page:UUID) throws -> RecordingDraft {
        let draft = RecordingDraft(document:document,page:page)
        guard try notebook(document).pages.contains(where:{ $0.id == page }) else { throw NoteError.invalid("录音起始页已移除") }
        try FileManager.default.createDirectory(at:recordingURL(draft.id).deletingLastPathComponent(),withIntermediateDirectories:true)
        try db.run("INSERT INTO recording_drafts VALUES(?,?,?)",[.text(draft.id.uuidString),.text(document.uuidString),.blob(try encoder.encode(draft))])
        return draft
    }

    public func recordingDrafts(in document:UUID) throws -> [RecordingDraft] {
        try db.query("SELECT payload FROM recording_drafts WHERE doc=? ORDER BY rowid",[.text(document.uuidString)]) {
            try decoder.decode(RecordingDraft.self,from:Database.data($0))
        }
    }

    public func discardDraft(_ draft:RecordingDraft) throws {
        try db.transaction {
            try db.run("UPDATE operations SET audioID=NULL,offsetMs=NULL WHERE doc=? AND audioID=? AND EXISTS(SELECT 1 FROM recording_drafts WHERE id=? AND doc=?)",
                       [.text(draft.document.uuidString),.text(draft.id.uuidString),.text(draft.id.uuidString),.text(draft.document.uuidString)])
            try db.run("DELETE FROM recording_drafts WHERE id=? AND doc=?",[.text(draft.id.uuidString),.text(draft.document.uuidString)])
        }
        try removeDraftFile(draft.id)
    }

    public func removeDraftFile(_ id:UUID) throws {
        let file = recordingURL(id)
        if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
    }

    func sealDraft(_ clip:DocumentAudio,in document:UUID) throws {
        let id = Value.text(clip.id.uuidString)
        guard let owner = try db.query("SELECT doc FROM recording_drafts WHERE id=?",[id],read:{ String(cString:sqlite3_column_text($0,0)) }).first else { throw NoteError.invalid("录音草稿已由其他窗口处理") }
        guard owner == document.uuidString else { throw NoteError.invalid("录音草稿属于其他笔记") }
        let cues = try db.query("SELECT payload FROM recording_cues WHERE draft=? ORDER BY rowid",[id]) {
            try decoder.decode(AudioCue.self,from:Database.data($0))
        }
        for cue in cues {
            guard cue.time.offsetMS <= clip.resource.durationMS + 100 else { throw NoteError.invalid("录音草稿缺失已标记的音频，请保留原文件") }
            let stamp = AudioStamp(clip:clip.id,offsetMS:min(cue.time.offsetMS,clip.resource.durationMS))
            try insertCue(AudioCue(id:cue.id,page:cue.page,stroke:cue.stroke,time:stamp))
            if stamp != cue.time {
                try db.run("UPDATE operations SET offsetMs=? WHERE id=?",[.int(Int64(stamp.offsetMS)),.text(cue.id.uuidString)])
            }
        }
        try db.run("DELETE FROM recording_drafts WHERE id=?",[id])
    }
}
