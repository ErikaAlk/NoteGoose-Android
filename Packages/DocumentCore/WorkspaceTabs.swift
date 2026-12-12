import Foundation

public struct WorkspaceTabs: Codable, Equatable, Sendable {
    public private(set) var documents: [UUID] = []
    public private(set) var selected: UUID?
    public init() {}

    public mutating func open(_ id: UUID) {
        if !documents.contains(id) { documents.append(id) }
        selected = id
    }
    public mutating func library() { selected = nil }
    public mutating func close(_ id: UUID) {
        guard let index = documents.firstIndex(of:id) else { return }
        documents.remove(at:index)
        if selected == id { selected = documents.isEmpty ? nil : documents[min(index,documents.count-1)] }
    }
    public mutating func reconcile(with available: Set<UUID>) {
        var seen = Set<UUID>()
        documents = documents.filter { available.contains($0) && seen.insert($0).inserted }
        if let selected, !documents.contains(selected) { self.selected = nil }
    }
}

/// A replacement primary scene may inherit an orphaned workspace. An existing
/// scene (including an alias of its owner) keeps exclusive use of its namespace.
public enum WorkspaceRestoration {
    public static func previousOwner(for session:String,currentOwner:String,firstPrimary:Bool,
                                     previous:String?,owners:[String:String],registered:Set<String>) -> String? {
        guard firstPrimary, currentOwner == session, let previous, previous != session else { return nil }
        let owner = owners[previous] ?? previous
        guard owner != currentOwner,
              !registered.contains(where:{ $0 != session && (owners[$0] ?? $0) == owner }) else { return nil }
        return owner
    }
}
