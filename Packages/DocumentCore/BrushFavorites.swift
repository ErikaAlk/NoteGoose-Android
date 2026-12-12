import Foundation

public struct BrushFavorite: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let brush: Brush
    public let color: InkColor

    public init(name: String, brush: Brush, color: InkColor) throws {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, brush.isValid else { throw NoteError.invalid("名称或笔刷参数无效") }
        self.id = UUID()
        self.name = name
        self.brush = brush
        self.color = color
    }

    public static func load(_ data: Data) throws -> [Self] {
        if data.isEmpty { return [] }
        let items = try JSONDecoder().decode([Self].self,from:data)
        guard Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ !$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.brush.isValid }) else {
            throw NoteError.invalid("常用笔刷记录无效")
        }
        return items
    }
}
