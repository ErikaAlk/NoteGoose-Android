import DocumentCore
import Foundation

/// PDFKit can omit /Length on a CFF or Type 1 font embedded in a newly written annotation appearance.
/// Only accepts the writer's classical xref and exact font stream layout. Never used on a user's source.
enum PDFKitFontLengths {
    private struct ObjectLocation { let id:Int; let offset:Int }
    private struct Insertion { let offset:Int; let data:Data }

    static func repair(_ url:URL) throws {
        let bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        let signatures = ["/CIDFontType0C","/Type1C"]
        guard bytes.range(of:Data("/Length3 ".utf8)) != nil || signatures.contains(where:{ bytes.range(of:Data($0.utf8)) != nil }) else { return }
        let invalid = NoteError.invalid("无法验证导出 PDF 中嵌入字体的长度")
        let tail = max(0,bytes.count-1024)..<bytes.count
        let marker = Data("startxref\n".utf8)
        guard let start = bytes.range(of:marker,options:.backwards,in:tail),
              let end = bytes[start.upperBound...].firstIndex(of:10),
              let table = Int(String(decoding:bytes[start.upperBound..<end],as:UTF8.self)), table > 0, table < start.lowerBound,
              bytes[table...].starts(with:"xref\n0 ".utf8),
              let headerEnd = bytes[(table+7)...].firstIndex(of:10),
              let count = Int(String(decoding:bytes[(table+7)..<headerEnd],as:UTF8.self)),count>0,
              count <= (start.lowerBound-headerEnd-1)/20 else { throw invalid }
        let begin = headerEnd+1
        var locations = [ObjectLocation]()
        for id in 1..<count {
            let pos = begin+id*20
            guard bytes[pos+17] == 110 else { continue }
            guard let offset = Int(String(decoding:bytes[pos..<(pos+10)],as:UTF8.self)),offset>0,offset<table else { throw invalid }
            locations.append(ObjectLocation(id:id,offset:offset))
        }
        locations.sort { $0.offset < $1.offset }
        var inserts = [Insertion]()
        for (index,obj) in locations.enumerated() {
            let boundary = index+1<locations.count ? locations[index+1].offset : table
            guard obj.offset < boundary else { throw invalid }
            let prefix = "\(obj.id) 0 obj\n<< "
            guard bytes[obj.offset..<boundary].starts(with:prefix.utf8) else { continue }
            let entry = obj.offset+prefix.utf8.count
            let isCFF = signatures.contains { bytes[entry..<boundary].starts(with:("/Subtype "+$0).utf8) }
            let isType1 = bytes[entry..<boundary].starts(with:"/Length3 ".utf8)
            guard isCFF || isType1 else { continue }
            let searchEnd = min(boundary,entry+160)
            guard let ending = bytes.range(of:Data(" >> \nstream\n".utf8),in:entry..<searchEnd) else {
                // Already valid font dictionaries need no changes.
                if bytes.range(of:Data("/Length ".utf8),in:entry..<searchEnd) != nil { continue }
                throw invalid
            }
            let insert = ending.lowerBound, bodyStart = ending.upperBound
            let fields = String(decoding:bytes[entry..<insert],as:UTF8.self).split(whereSeparator:{ $0.isWhitespace })
            if fields.contains("/Length") { continue }
            var segmentLengths:[Int] = []
            if isCFF {
                guard fields.count == 2, fields[0] == "/Subtype",signatures.contains(String(fields[1])) else { throw invalid }
            } else {
                guard fields.count == 6,[fields[0],fields[2],fields[4]] == ["/Length3","/Length2","/Length1"],
                      bytes[bodyStart..<boundary].starts(with:"%!FontType1-".utf8) else { throw invalid }
                segmentLengths = try [fields[1],fields[3],fields[5]].map { field in
                    guard let n = Int(field),n >= 0,n <= boundary-bodyStart else { throw invalid }
                    return n
                }
            }
            var objectEnd = boundary
            while objectEnd>insert && [9,10,13,32].contains(bytes[objectEnd-1]) { objectEnd -= 1 }
            let footer = "\nendstream\nendobj"
            guard objectEnd>=bodyStart+footer.utf8.count,
                  bytes[(objectEnd-footer.utf8.count)..<objectEnd].elementsEqual(footer.utf8) else { throw invalid }
            // Object boundaries come from the xref. Font bytes may themselves contain PDF keywords.
            let length = objectEnd-footer.utf8.count-bodyStart
            if !segmentLengths.isEmpty {
                var remaining = length
                for n in segmentLengths { guard n <= remaining else { throw invalid }; remaining -= n }
                guard remaining == 0 else { throw invalid }
            }
            inserts.append(Insertion(offset:insert,data:Data(" /Length \(length)".utf8)))
        }
        guard !inserts.isEmpty else { return }
        let stage = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:stage) }
        guard FileManager.default.createFile(atPath:stage.path,contents:nil) else { throw invalid }
        let file = try FileHandle(forWritingTo:stage)
        do {
            var written = 0
            for insert in inserts {
                try file.write(contentsOf:bytes[written..<insert.offset]); try file.write(contentsOf:insert.data)
                written = insert.offset
            }
            try file.write(contentsOf:bytes[written..<table])
            var xref = Data(bytes[table..<start.upperBound]), shift = 0, insertion = 0
            for obj in locations {
                while insertion < inserts.count,inserts[insertion].offset < obj.offset {
                    shift += inserts[insertion].data.count; insertion += 1
                }
                let pos = begin-table+obj.id*20
                let newOffset = String(format:"%010lld",Int64(obj.offset+shift))
                guard newOffset.utf8.count == 10 else { throw invalid }
                xref.replaceSubrange(pos..<(pos+10),with:newOffset.utf8)
            }
            try file.write(contentsOf:xref)
            try file.write(contentsOf:Data(String(table+inserts.reduce(0){$0+$1.data.count}).utf8))
            try file.write(contentsOf:bytes[end...])
            try file.close()
        } catch { try? file.close(); throw error }
        _ = try FileManager.default.replaceItemAt(url,withItemAt:stage)
    }
}
