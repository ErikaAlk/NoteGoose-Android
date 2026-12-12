import AudioEngine
import CSQLite
import DocumentCore
import Foundation

extension NotebookStore {
    public nonisolated func audioURL(_ hash:String) -> URL { root.appendingPathComponent("audio").appendingPathComponent(hash) }

    public func audioClips(in document:UUID) throws -> [DocumentAudio] {
        try db.query("SELECT payload FROM doc_audio WHERE doc=? ORDER BY rowid",[.text(document.uuidString)]) {
            try decoder.decode(DocumentAudio.self,from:Database.data($0))
        }
    }

    public func audioCues(for clip:UUID) throws -> [AudioCue] {
        try db.query("SELECT payload FROM audio_cues WHERE clip=? ORDER BY offsetMS,rowid",[.text(clip.uuidString)]) {
            try decoder.decode(AudioCue.self,from:Database.data($0))
        }
    }

    public func visibleStroke(for cue:AudioCue) throws -> Stroke? {
        guard let id = cue.stroke else { return nil }
        return try db.query("SELECT payload FROM ordered_ink WHERE id=? AND page=?",
                            [.text(id.uuidString),.text(cue.page.uuidString)]) {
            try decoder.decode(Stroke.self,from:Database.data($0))
        }.first
    }

    func retainAudioFile(_ clip:DocumentAudio,from file:URL) throws {
        let hash = clip.resource.hash, target = audioURL(hash)
        guard try Self.hash(file) == hash else { throw NoteError.invalid("音频原件校验失败") }
        if FileManager.default.fileExists(atPath:target.path) {
            guard try Self.hash(target) == hash else { throw NoteError.invalid("已有音频原件校验失败") }
        } else {
            let temp = root.appendingPathComponent(UUID().uuidString+".import")
            defer { try? FileManager.default.removeItem(at:temp) }
            try FileManager.default.copyItem(at:file,to:temp)
            try FileManager.default.moveItem(at:temp,to:target)
        }
        try db.run("INSERT OR IGNORE INTO audio_resources(hash) VALUES(?)",[.text(hash)])
    }

    func insertClip(_ clip:DocumentAudio,in doc:UUID) throws {
        try db.run("INSERT INTO doc_audio(id,doc,hash,payload) VALUES(?,?,?,?)",
            [.text(clip.id.uuidString),.text(doc.uuidString),.text(clip.resource.hash),.blob(try encoder.encode(clip))])
    }

    func insertCue(_ cue:AudioCue) throws {
        try db.run("INSERT INTO audio_cues(id,clip,offsetMS,payload) VALUES(?,?,?,?)",
            [.text(cue.id.uuidString),.text(cue.time.clip.uuidString),.int(Int64(cue.time.offsetMS)),.blob(try encoder.encode(cue))])
    }

    func linkOperation(_ id:UUID,on page:UUID,stroke:UUID?,time:AudioStamp?) throws {
        guard let time else { return }
        let clip = try db.query("SELECT payload FROM doc_audio WHERE id=? AND doc=(SELECT doc FROM operations WHERE id=?)",
            [.text(time.clip.uuidString),.text(id.uuidString)],read:{ try decoder.decode(DocumentAudio.self,from:Database.data($0)) }).first
        let cue = AudioCue(id:id,page:page,stroke:stroke,time:time)
        if let clip, (0...clip.resource.durationMS).contains(time.offsetMS) {
            try insertCue(cue)
        } else if time.offsetMS >= 0, try !db.query("SELECT 1 FROM recording_drafts WHERE id=? AND doc=(SELECT doc FROM operations WHERE id=?)",
            [.text(time.clip.uuidString),.text(id.uuidString)],read:{ _ in true }).isEmpty {
            try db.run("INSERT INTO recording_cues VALUES(?,?,?)",[.text(id.uuidString),.text(time.clip.uuidString),.blob(try encoder.encode(cue))])
        } else { throw AudioLinkError.missing }
        try db.run("UPDATE operations SET audioID=?,offsetMs=? WHERE id=?",
            [.text(time.clip.uuidString),.int(Int64(time.offsetMS)),.text(id.uuidString)])
    }
}
