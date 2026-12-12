import CryptoKit
import DocumentCore
import Foundation

/// File names are derived solely from the entry kind and a verified digest.
package enum LibraryArchive {
    package enum Kind: String, Codable, Sendable { case notes, reading, pdf, image, audio }
    package struct Entry: Codable, Sendable {
        package let kind: Kind
        package let hash: String
        let size: Int
        package init(_ kind:Kind,hash:String,file:URL) throws {
            guard let length = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, length > 0,
                  NativePackage.validHash(hash) else { throw LibraryArchive.invalid }
            self.kind = kind
            self.hash = hash
            size = length
        }

        package var path: String {
            switch kind {
            case .notes: return "notes.sqlite"
            case .reading: return "reading.sqlite"
            case .pdf: return "assets/"+hash+".pdf"
            case .audio: return "audio/"+hash
            case .image: return "images/"+hash
            }
        }
    }
    private static let magic = Data("NOTEGOOSELIBRARY\u{1}".utf8)
    private static let invalid = NoteError.invalid("资料库备份的版本、目录、大小或校验和无效")
    private static let maxHeader = 16*1024*1024

    package static func write(_ files:[(Entry,URL)],to output:URL,progress:Progress?) throws {
        progress?.totalUnitCount = files.reduce(0) { $0+Int64($1.0.size) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let header = try encoder.encode(files.map { $0.0 })
        guard header.count <= maxHeader else { throw invalid }
        let temp = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        let out = try NativePackage.writer(temp)
        defer { try? out.close() }
        try out.write(contentsOf:magic)
        var length = UInt64(header.count).bigEndian
        try withUnsafeBytes(of:&length) { try out.write(contentsOf:$0) }
        try out.write(contentsOf:Data(SHA256.hash(data:header)))
        try out.write(contentsOf:header)
        for (entry,url) in files {
            let input = try FileHandle(forReadingFrom:url)
            defer { try? input.close() }
            try NativePackage.transfer(entry.size,from:input,to:out,hash:entry.hash,progress:progress)
            guard (try input.read(upToCount:1))?.isEmpty != false else { throw invalid }
        }
        if progress?.isCancelled == true { throw CancellationError() }
        try out.synchronize()
        try out.close()
        try FileManager.default.moveItem(at:temp,to:output)
    }

    package static func unpack(_ url:URL,into directory:URL,progress:Progress?) throws -> [Entry] {
        let input = try FileHandle(forReadingFrom:url)
        defer { try? input.close() }
        let total = try input.seekToEnd()
        try input.seek(toOffset:0)
        guard try input.read(upToCount:magic.count) == magic,
              let size = try input.read(upToCount:8), size.count == 8 else { throw invalid }
        let length = size.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (1...UInt64(maxHeader)).contains(length),
              let digest = try input.read(upToCount:32),
              let header = try input.read(upToCount:Int(length)), header.count == length,
              Data(SHA256.hash(data:header)) == digest else { throw invalid }
        let entries = try PropertyListDecoder().decode([Entry].self,from:header)
        let offset = try input.offset()
        guard offset <= total else { throw invalid }
        var remaining = total-offset
        var names = Set<String>()
        for entry in entries {
            guard NativePackage.validHash(entry.hash), entry.size > 0, UInt64(entry.size) <= remaining,
                  names.insert(entry.path).inserted else { throw invalid }
            remaining -= UInt64(entry.size)
        }
        guard remaining == 0, names.contains("notes.sqlite"), names.contains("reading.sqlite") else { throw invalid }
        guard total-offset <= Int64.max else { throw invalid }
        progress?.totalUnitCount = Int64(total-offset)
        for name in ["assets","images","audio"] {
            try FileManager.default.createDirectory(at:directory.appendingPathComponent(name),withIntermediateDirectories:false)
        }
        for entry in entries {
            let output = try NativePackage.writer(directory.appendingPathComponent(entry.path))
            defer { try? output.close() }
            try NativePackage.transfer(entry.size,from:input,to:output,hash:entry.hash,progress:progress)
            try output.synchronize()
            try output.close()
        }
        guard (try input.read(upToCount:1))?.isEmpty != false else { throw invalid }
        return entries
    }
}
