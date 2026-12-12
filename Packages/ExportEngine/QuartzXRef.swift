import DocumentCore
import Foundation

/// Handles the single classic table emitted by our Quartz writer. All edits apply to its unpublished temporary file.
enum QuartzXRef {
    private static let zeroEntry = Data("0000000000 00000 n ".utf8)
    private static let startMarker = Data("startxref".utf8)
    private static let invalid = NoteError.invalid("导出 PDF 的交叉引用表不完整")

    static func finalize(_ url: URL) throws {
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        let tail = max(0,bytes.count-1024)..<bytes.count
        guard let marker = bytes.range(of:startMarker,options:.backwards,in:tail),
              let offset = number(bytes,after:marker.upperBound), offset >= 0, offset < marker.lowerBound else { throw invalid }
        let table = offset..<marker.lowerBound
        guard bytes.range(of:zeroEntry,in:table) != nil else { return }
        // Quartz currently writes a single contiguous subsection starting with object zero.
        let prefix = Data("xref\n0 ".utf8)
        guard bytes[table].starts(with:prefix),
              let newline = bytes[(offset+prefix.count)..<marker.lowerBound].firstIndex(of:10),
              let count = Int(String(decoding:bytes[(offset+prefix.count)..<newline],as:UTF8.self)),
              count > 0, count <= (marker.lowerBound-newline-1)/20 else { throw invalid }
        let begin = newline+1
        guard bytes[(begin+count*20)..<marker.lowerBound].starts(with:Data("trailer".utf8)) else { throw invalid }
        let first = bytes[begin..<(begin+20)]
        guard first.suffix(10).elementsEqual(" 65535 f \n".utf8),
              var head = Int(String(decoding:first.prefix(10),as:UTF8.self)), (0..<count).contains(head) else { throw invalid }

        var replacements = [(Int,Data)]()
        for object in 1..<count {
            let pos = begin+20*object
            guard bytes[pos..<(pos+19)].elementsEqual(zeroEntry) else { continue }
            guard !hasObjectToken(object,in:bytes,before:offset),
                  !hasObjectToken(object,in:bytes,range:(begin+count*20)..<marker.lowerBound) else {
                throw NoteError.invalid(String(localized: "导出 PDF 对象 \(object) 已被使用，但缺少有效偏移"))
            }
            replacements.append((pos,Data(String(format:"%010d 00000 f ",head).utf8)))
            head = object
        }
        guard !replacements.isEmpty else { throw invalid }
        replacements.append((begin,Data(String(format:"%010d",head).utf8)))
        let file = try FileHandle(forWritingTo:url)
        do {
            for (pos,data) in replacements {
                try file.seek(toOffset:UInt64(pos))
                try file.write(contentsOf:data)
            }
            try file.close()
        } catch {
            try? file.close()
            throw error
        }
    }

    private static func whitespace(_ byte: UInt8) -> Bool {
        byte == 0 || byte == 9 || byte == 10 || byte == 12 || byte == 13 || byte == 32
    }

    private static func number(_ data: Data, after index: Int) -> Int? {
        var i = index
        while i < data.count, whitespace(data[i]) { i += 1 }
        let start = i
        while i < data.count, (48...57).contains(data[i]) { i += 1 }
        return Int(String(decoding:data[start..<i],as:UTF8.self))
    }

    private static func hasObjectToken(_ id: Int, in data: Data, before end: Int) -> Bool {
        hasObjectToken(id,in:data,range:0..<end)
    }

    // Inspect the writer's canonical "id generation obj/R" tokens. Matches in streams may
    // conservatively reject repair, which preserves the original and leaves no published export.
    private static func hasObjectToken(_ id: Int, in data: Data, range: Range<Int>) -> Bool {
        let needle = Data(String(id).utf8)
        var pos = range.lowerBound
        while let hit = data.range(of:needle,in:pos..<range.upperBound) {
            pos = hit.upperBound
            if hit.lowerBound > 0, (48...57).contains(data[hit.lowerBound-1]) { continue }
            var i = pos
            guard i < range.upperBound, whitespace(data[i]) else { continue }
            while i < range.upperBound, whitespace(data[i]) { i += 1 }
            let generation = i
            while i < range.upperBound, (48...57).contains(data[i]) { i += 1 }
            guard i > generation, i < range.upperBound, whitespace(data[i]) else { continue }
            while i < range.upperBound, whitespace(data[i]) { i += 1 }
            if i < range.upperBound, data[i] == 82 || data[i..<range.upperBound].starts(with:"obj".utf8) { return true }
        }
        return false
    }
}
