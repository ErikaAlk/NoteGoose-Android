import Foundation

/// Working documents are packages. Only exchange files are flat notebooks.
public enum NotebookFileKind: String, Sendable {
    case working = "notegoose"
    case exchange = "ngexport"
    case backup = "ngbackup"

    public static func resolve(_ pathExtension: String) -> Self? {
        Self(rawValue:pathExtension.lowercased())
    }

    public var suffix: String { "." + rawValue }

    public static func isExchangeFile(_ ext: String) -> Bool {
        resolve(ext) == .exchange
    }
}
