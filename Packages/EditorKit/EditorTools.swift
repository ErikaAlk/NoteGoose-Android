import DocumentCore
import Foundation

public enum EditorTool: Equatable, Sendable {
    case writing(UUID?)
    case cursor, eraser, partialEraser, lasso, text, image, layers, pdfSelection, ruler
    case shape(ShapeKind)

    fileprivate var erases: Bool { self == .eraser || self == .partialEraser }
}

public struct EditorTools: Sendable {
    public private(set) var current: EditorTool
    public private(set) var previous: EditorTool
    public private(set) var beforeErasing: EditorTool

    public init(_ initial: EditorTool) {
        current = initial
        previous = initial.erases ? .writing(nil) : .eraser
        beforeErasing = initial.erases ? .writing(nil) : initial
    }

    public mutating func choose(_ tool: EditorTool) {
        guard tool != current else { return }
        previous = current
        if !current.erases { beforeErasing = current }
        current = tool
    }

    public var alternateEraser: EditorTool { current.erases ? beforeErasing : .eraser }
}
