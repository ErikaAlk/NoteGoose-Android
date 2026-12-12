import Foundation

public enum ObjectLink: Codable, Equatable, Sendable {
    case web(URL)
    case page(UUID)

    public func validate() throws {
        if case .web(let url) = self {
            guard ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else {
                throw NoteError.invalid("请输入含域名的 HTTP 或 HTTPS 网址")
            }
        }
    }

    public func remapped(using pages:[UUID:UUID]) -> ObjectLink {
        if case .page(let original) = self, let target = pages[original] { return .page(target) }
        return self
    }
}

public extension PageObject {
    var link: ObjectLink? {
        switch self {
        case .ink(let value): return value.link
        case .shape(let value): return value.link
        case .image(let value): return value.link
        case .text(let value): return value.link
        }
    }

    func linked(to target:ObjectLink?) -> PageObject {
        switch self {
        case .ink(var value): value.link = target; return .ink(value)
        case .shape(var value): value.link = target; return .shape(value)
        case .image(var value): value.link = target; return .image(value)
        case .text(var value): value.link = target; return .text(value)
        }
    }
}

public extension CommittedPage {
    var objectLinks: [ObjectLink] {
        strokes.compactMap(\.link) + shapes.compactMap(\.link) + images.compactMap(\.link) + textBoxes.compactMap(\.link)
    }
}
