import AudioToolbox
import AVFoundation
import CryptoKit
import DocumentCore
import Foundation

public enum AudioSource {
    public static func inspect(_ file:URL) throws -> AudioResource {
        var audio: AudioFileID?
        guard AudioFileOpenURL(file as CFURL,.readPermission,0,&audio) == noErr, let audio else {
            throw NoteError.invalid("无法读取所选音频文件")
        }
        defer { AudioFileClose(audio) }
        var type:AudioFileTypeID = 0, size = UInt32(MemoryLayout<AudioFileTypeID>.size)
        guard AudioFileGetProperty(audio,kAudioFilePropertyFileFormat,&size,&type) == noErr else { throw NoteError.invalid("无法读取音频格式") }
        let format: AudioContainer
        switch type {
        case kAudioFileM4AType,kAudioFileMPEG4Type: format = .m4a
        case kAudioFileWAVEType: format = .wav
        case kAudioFileAIFFType,kAudioFileAIFCType: format = .aiff
        case kAudioFileCAFType: format = .caf
        case kAudioFileMP3Type: format = .mp3
        case kAudioFileAAC_ADTSType: format = .aac
        default: throw NoteError.invalid("不支持此音频容器")
        }
        let source = try AVAudioFile(forReading:file)
        let duration = (Double(source.length)/source.processingFormat.sampleRate*1000).rounded()
        guard duration.isFinite, duration >= 1, duration < Double(Int.max) else { throw NoteError.invalid("音频时长无效") }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount:1024*1024), !data.isEmpty {
            try Task.checkCancellation(); digest.update(data:data)
        }
        let hash = digest.finalize().map { String(format:"%02x",$0) }.joined()
        return AudioResource(hash:hash,container:format,durationMS:Int(duration))
    }
}

public final class PreparedAudio: Sendable {
    public let file: URL
    public let clip: DocumentAudio

    public let recording: RecordingDraft?
    public convenience init(_ selection:URL,name:String? = nil) throws {
        try self.init(selection,name:name,recording:nil)
    }
    public convenience init(recovering draft:RecordingDraft,from file:URL) throws {
        try self.init(file,name:draft.name,recording:draft)
    }
    private init(_ selection:URL,name:String?,recording:RecordingDraft?) throws {
        self.recording = recording
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let access = selection.startAccessingSecurityScopedResource()
        defer { if access { selection.stopAccessingSecurityScopedResource() } }
        do {
            var error:NSError?, copied:Result<Void,Error>?
            NSFileCoordinator().coordinate(readingItemAt:selection,options:[],error:&error) { source in
                copied = Result { try FileManager.default.copyItem(at:source,to:temp) }
            }
            if let error { throw error }
            guard let copied else { throw NoteError.invalid("无法暂存音频") }
            try copied.get()
            let resource = try AudioSource.inspect(temp)
            let title = (name ?? selection.deletingPathExtension().lastPathComponent).trimmingCharacters(in:.whitespacesAndNewlines)
            clip = DocumentAudio(id:recording?.id ?? UUID(),name:title.isEmpty ? String(localized: "音频") : title,resource:resource)
            file = temp
        } catch { try? FileManager.default.removeItem(at:temp); throw error }
    }
    deinit { try? FileManager.default.removeItem(at:file) }
}
