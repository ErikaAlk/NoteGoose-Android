import Compression
import CoreGraphics
import CryptoKit
import Foundation

extension TileKey {
    func diskName(fileIdentity: String) -> String {
        let box = mapping.crop
        let coords = [box.x,box.y,box.width,box.height].map { String($0.bitPattern, radix: 16) }.joined(separator: ",")
        let sourceOrientation = originalMapping.map { "|source=\($0.rotation)" } ?? ""
        let key = "v6|\(fileIdentity)|rgb-white|\(sourceHash)|\(page)|\(coords)|\(mapping.rotation)|\(column)|\(row)|\(density.bitPattern)\(sourceOrientation)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".tile"
    }
    var pixelWidth: Int { min(Self.side, Self.pixelExtent(rect.width, density:density)) }
    var pixelHeight: Int { min(Self.side, Self.pixelExtent(rect.height, density:density)) }
}

/// All access to a directory is serialized by its owning renderer.
final class DiskTiles {
    struct Entry {
        var accessed: Date
        var lastRecorded: Date
        let bytes: Int
        init(accessed: Date, bytes: Int) {
            self.accessed = accessed
            lastRecorded = accessed
            self.bytes = bytes
        }
    }
    let directory: URL
    let limit: Int
    private let files = FileManager.default
    private var entries = [String: Entry]()
    private var indexed = false
    private var identities = [URL: String]()

    func forgetFileIdentities() { identities.removeAll() }

    func name(for key: TileKey, at url: URL) throws -> String {
        if let identity = identities[url] { return key.diskName(fileIdentity: identity) }
        let attributes = try files.attributesOfItem(atPath: url.path)
        guard let inode = attributes[.systemFileNumber] as? NSNumber,
              let birth = attributes[.creationDate] as? Date,
              let modified = attributes[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        // A verified replacement is a new inode at the same URL. Old tiles may have
        // been rendered before damage was detected, including by a previous process.
        let identity = "\(inode.uint64Value)-\(birth.timeIntervalSince1970.bitPattern)-\(modified.timeIntervalSince1970.bitPattern)"
        if identities.count >= 128 { identities.removeAll() }
        identities[url] = identity
        return key.diskName(fileIdentity: identity)
    }
    private(set) var bytes = 0
    var count: Int { entries.count }

    init(_ directory: URL, limit: Int) {
        self.directory = directory; self.limit = max(0,limit)
    }
    private func prepare() throws {
        if indexed { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey,.isRegularFileKey]
        var found = [String: Entry]()
        for url in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) where url.pathExtension == "tile" {
            let info = try url.resourceValues(forKeys: keys)
            guard info.isRegularFile == true else { continue }
            found[url.lastPathComponent] = Entry(accessed: info.contentModificationDate ?? .distantPast, bytes: info.fileSize ?? 0)
        }
        entries = found; bytes = found.values.reduce(0) { $0+$1.bytes }
        try trim(); indexed = true
    }
    private func remove(_ name: String) throws {
        let url = directory.appendingPathComponent(name)
        if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
        if let e = entries.removeValue(forKey: name) { bytes -= e.bytes }
    }
    private func trim() throws {
        guard bytes > limit || count > 8192 else { return }
        for (name,_) in entries.sorted(by: { $0.value.accessed < $1.value.accessed }) {
            try remove(name)
            if bytes <= limit-limit/10 && count <= 7372 { break }
        }
    }
    func read(_ name: String, width: Int, height: Int) throws -> CGImage? {
        try prepare()
        guard let entry = entries[name] else { return nil }
        let url = directory.appendingPathComponent(name)
        let expected = (width+2)*(height+2)*4
        guard entry.bytes > 32, entry.bytes <= expected+expected/100+256,
              let file = try? Data(contentsOf: url), file.count == entry.bytes else { try remove(name); return nil }
        let compressed = file.dropFirst(32)
        var digest = SHA256()
        digest.update(data: Data(name.utf8)); digest.update(data: compressed)
        guard file.prefix(32).elementsEqual(digest.finalize()) else { try remove(name); return nil }
        var pixels = Data(count: expected)
        let decoded = pixels.withUnsafeMutableBytes { dst in
            compressed.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, expected,
                                          src.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_LZ4)
            }
        }
        guard decoded == expected, let provider = CGDataProvider(data: pixels as CFData),
              let padded = CGImage(width: width+2, height: height+2, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: (width+2)*4, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let image = padded.cropping(to: CGRect(x:1,y:1,width:width,height:height)) else { try remove(name); return nil }
        let now = Date()
        entries[name]?.accessed = now
        if now.timeIntervalSince(entry.lastRecorded) > 60 {
            try files.setAttributes([.modificationDate:now], ofItemAtPath:url.path)
            entries[name]?.lastRecorded = now
        }
        return image
    }

    func write(_ name: String, context: CGContext) throws {
        try prepare()
        guard let source = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let bytesIn = context.bytesPerRow*context.height
        var encoded = Data(count: bytesIn + bytesIn/100 + 128)
        let size = encoded.withUnsafeMutableBytes { dst in
            compression_encode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!,dst.count,source,bytesIn,nil,COMPRESSION_LZ4)
        }
        guard size > 0, size+32 <= limit else { return }
        encoded.count = size
        var digest = SHA256()
        digest.update(data: Data(name.utf8)); digest.update(data: encoded)
        var data = Data(digest.finalize()); data.append(encoded)
        let url = directory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // The OS can reclaim a Caches directory while its renderer is alive.
            indexed = false
            try prepare()
            try data.write(to: url, options: .atomic)
        }
        bytes += data.count - (entries[name]?.bytes ?? 0)
        entries[name] = Entry(accessed: Date(), bytes: data.count)
        try trim()
    }
}
