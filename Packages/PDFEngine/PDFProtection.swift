import CoreGraphics
import CryptoKit
import DocumentCore
import Foundation
import PDFKit

public struct PDFPermissions: Equatable, Sendable {
    public let encrypted: Bool
    public let copy, printDocument, change, assemble, annotate: Bool
    public var editable: Bool { change && assemble && annotate }
    public var exportVisual: Bool { copy && printDocument }
    public static let unrestricted = PDFPermissions(encrypted:false,copy:true,printDocument:true,change:true,assemble:true,annotate:true)

    public func combined(with other: Self) -> Self {
        Self(encrypted:encrypted || other.encrypted,copy:copy && other.copy,printDocument:printDocument && other.printDocument,
             change:change && other.change,assemble:assemble && other.assemble,annotate:annotate && other.annotate)
    }
}

public final class PDFPasswordRequest: LocalizedError, Identifiable, @unchecked Sendable {
    public let id = UUID()
    public let digest: String
    private let lock = NSLock()
    private let document: PDFDocument
    fileprivate init(_ document: PDFDocument, digest: String) {
        self.document = document
        self.digest = digest
    }
    public var errorDescription: String? { String(localized: "加密 PDF 需要密码") }
    public func submit(_ password: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !password.utf8.contains(0), document.unlock(withPassword:password), !document.isLocked else { return false }
        PDFProtection.remember(password,for:digest)
        return true
    }
}

public enum PDFProtection {
    private static let lock = NSLock()
    private static var passwords = [String:String]()
    fileprivate static func remember(_ password: String, for hash: String) {
        lock.lock()
        defer { lock.unlock() }
        passwords[hash] = password
    }
    private static func password(_ hash: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return passwords[hash]
    }
    private static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var hash = SHA256()
        while let bytes = try file.read(upToCount:1024*1024), !bytes.isEmpty { hash.update(data:bytes) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    public static func semanticDocument(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url:url) else { throw NoteError.invalid("无法解析 PDF 原件") }
        if document.isLocked {
            let hash = try digest(url)
            guard let pass = password(hash), document.unlock(withPassword:pass), !document.isLocked else {
                throw PDFPasswordRequest(document,digest:hash)
            }
        }
        return document
    }

    static func unlock(_ pdf: CGPDFDocument, at url: URL) throws {
        guard pdf.isEncrypted && !pdf.isUnlocked else { return }
        let hash = try digest(url)
        if let pass = password(hash), pass.withCString({ pdf.unlockWithPassword($0) }) { return }
        // The challenge retains the original PDFKit document even if an import transaction removes its staging URL.
        guard let document = PDFDocument(url:url), document.isLocked else { throw NoteError.invalid("Core Graphics 无法打开此加密原件") }
        throw PDFPasswordRequest(document,digest:hash)
    }

    public static func permissions(_ url: URL) throws -> PDFPermissions {
        guard let pdf = CGPDFDocument(url as CFURL) else { throw NoteError.invalid("无法读取 PDF 权限") }
        guard pdf.isEncrypted else { return .unrestricted }
        let doc = try semanticDocument(url)
        return PDFPermissions(encrypted:true,copy:doc.allowsCopying,printDocument:doc.allowsPrinting,
                              change:doc.allowsDocumentChanges,assemble:doc.allowsDocumentAssembly,annotate:doc.allowsCommenting)
    }
}
