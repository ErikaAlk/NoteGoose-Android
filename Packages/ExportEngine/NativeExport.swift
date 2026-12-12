import Foundation
import NativeDocumentIO
import Persistence

extension NotebookStore {
    public nonisolated func exportNative(_ id: UUID, to url: URL) async throws {
        let committed = try await snapshot(id)
        try await Task.detached {
            try NativePackage.write(committed,pdf:self.asset,image:self.imageURL,audio:self.audioURL,to:url)
        }.value
    }
}
