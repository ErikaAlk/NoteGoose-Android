import Foundation

public struct LibraryFolder: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let parent: UUID?
    public let name: String
    public init(id: UUID, parent: UUID?, name: String) {
        self.id = id
        self.parent = parent
        self.name = name
    }
}

public struct LibraryEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let folder: UUID?
    public let title: String
    public let revision: Int
    public let pageCount: Int
    public let favorite: Bool
    public let tags: [String]
    public let trashed: Bool
    public init(id: UUID, folder: UUID?, title: String, pageCount: Int, trashed: Bool, favorite:Bool = false,tags:[String] = [],revision:Int = 0) {
        self.revision = revision
        self.id = id
        self.folder = folder
        self.title = title
        self.pageCount = pageCount
        self.trashed = trashed
        self.favorite = favorite; self.tags = tags
    }
}

public struct LibraryCatalog: Sendable {
    public let folders: [LibraryFolder]
    public let entries: [LibraryEntry]
    public func canMoveFolder(_ id:UUID,to parent:UUID?) -> Bool {
        let byID = Dictionary(uniqueKeysWithValues:folders.map { ($0.id,$0) })
        guard let source = byID[id],source.parent != parent else { return false }
        var cursor = parent,visited = Set<UUID>()
        while let current = cursor {
            guard current != id,visited.insert(current).inserted,let row = byID[current] else { return false }
            cursor = row.parent
        }
        return true
    }
    public init(folders: [LibraryFolder] = [], entries: [LibraryEntry] = []) {
        self.folders = folders
        self.entries = entries
    }
}

public enum LibraryCommand: Sendable {
    case createFolder(id: UUID, name: String, parent: UUID?)
    case moveFolder(UUID,to:UUID?)
    case renameFolder(UUID,name:String)
    case rename(UUID, title: String)
    case move(UUID, to: UUID?)
    case copy(UUID, newID: UUID)
    case trash(UUID)
    case restore(UUID)
    case setCover(UUID,page:UUID?)
    case favorite(UUID,Bool)
    case addTag(UUID,String)
    case removeTag(UUID,String)
}

public enum LibrarySort: String, CaseIterable, Sendable {
    case newest, title, pages, recent
    public var label: String {
        switch self {
        case .newest: return String(localized: "创建顺序")
        case .title: return String(localized: "名称")
        case .pages: return String(localized: "页数")
        case .recent: return String(localized: "最近访问")
        }
    }
}

public extension LibraryCatalog {
    func visible(in folder: UUID?, trash: Bool, recentOnly: Bool, visits: [UUID], order: LibrarySort, favoritesOnly:Bool = false,tag:String? = nil,query:String = "",allFolders:Bool = false) -> [LibraryEntry] {
        let ranks = Dictionary(uniqueKeysWithValues:visits.enumerated().map { ($0.element,$0.offset) })
        let needle = LibraryTag.key(query)
        let filtered = entries.filter { item in
            if !needle.isEmpty, !([item.title]+item.tags).contains(where:{ LibraryTag.key($0).contains(needle) }) { return false }
            if trash { return item.trashed }
            guard !item.trashed else { return false }
            if favoritesOnly && !item.favorite { return false }
            if let tag, !item.tags.contains(where:{ LibraryTag.key($0) == LibraryTag.key(tag) }) { return false }
            if recentOnly { return !item.trashed && ranks[item.id] != nil }
            return allFolders || favoritesOnly || tag != nil || !needle.isEmpty || item.folder == folder
        }
        // Input is in descending creation order. Stable sorting preserves it on ties.
        switch recentOnly ? .recent : order {
        case .newest: return filtered
        case .title: return filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .pages: return filtered.sorted { $0.pageCount > $1.pageCount }
        case .recent: return filtered.sorted { (ranks[$0.id] ?? .max) < (ranks[$1.id] ?? .max) }
        }
    }
}

public enum LibraryTag {
    public static func key(_ name:String) -> String {
        name.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            .folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
    }
    public static func title(_ name:String) throws -> String {
        let trimmed = name.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !trimmed.isEmpty, !trimmed.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
            throw NoteError.invalid("请输入有效的标签名称")
        }
        return trimmed
    }
}

public enum NotebookComposition: Sendable {
    case merge(sources:[UUID], title:String)
    case split(source:UUID, selected:[UUID], selectedTitle:String, remainderTitle:String)

    public var sources:[UUID] {
        switch self {
        case let .merge(sources,_): return sources
        case let .split(source,_,_,_): return [source]
        }
    }
}
