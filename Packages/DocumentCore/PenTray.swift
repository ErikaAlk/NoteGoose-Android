import Foundation

/// The identity of a toolbar pen is independent of its brush family.
public struct ToolbarPen: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var brush: Brush
    public var color: InkColor

    public init(brush: Brush, color: InkColor) {
        id = UUID()
        self.brush = brush
        self.color = color
    }
}

public struct PenTray: Codable, Equatable, Sendable {
    public private(set) var pens: [ToolbarPen]
    public private(set) var selectedID: UUID?
    public var selected: ToolbarPen? { pens.first { $0.id == selectedID } }

    public init(pens: [ToolbarPen], selectedID: UUID?) {
        self.pens = pens
        self.selectedID = selectedID
    }

    public static func load(_ data: Data) throws -> Self {
        let tray = try JSONDecoder().decode(Self.self,from:data)
        guard Set(tray.pens.map(\.id)).count == tray.pens.count,
              tray.pens.allSatisfy({ $0.brush.isValid }),
              tray.pens.isEmpty ? tray.selectedID == nil : tray.selected != nil else {
            throw NoteError.invalid("工具栏笔配置无效")
        }
        return tray
    }

    public mutating func select(_ id: UUID) throws {
        guard pens.contains(where:{ $0.id == id }) else { throw NoteError.invalid("这支笔已移除") }
        selectedID = id
    }

    public mutating func append(brush: Brush,color: InkColor) throws {
        guard brush.isValid else { throw NoteError.invalid("笔刷参数无效") }
        let pen = ToolbarPen(brush:brush,color:color)
        pens.append(pen)
        selectedID = pen.id
    }

    public mutating func duplicate(_ id: UUID) throws {
        guard let index = pens.firstIndex(where:{ $0.id == id }) else { throw NoteError.invalid("这支笔已移除") }
        let original = pens[index]
        let copy = ToolbarPen(brush:original.brush,color:original.color)
        pens.insert(copy,at:index+1)
        selectedID = copy.id
    }

    public mutating func edit(_ id: UUID,brush: Brush,color: InkColor) throws {
        guard brush.isValid, let index = pens.firstIndex(where:{ $0.id == id }) else {
            throw NoteError.invalid("找不到这支笔或参数无效")
        }
        pens[index].brush = brush
        pens[index].color = color
    }

    public mutating func remove(_ id: UUID) {
        guard let index = pens.firstIndex(where:{ $0.id == id }) else { return }
        pens.remove(at:index)
        if selectedID == id { selectedID = pens.isEmpty ? nil : pens[min(index,pens.count-1)].id }
    }
}
