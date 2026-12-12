import DocumentCore
import Persistence
import SwiftUI
import UniformTypeIdentifiers

struct OriginalRecoverySession {
    let document: UUID
    let title: String
    let includeHistory: Bool
    let issues: [OriginalIssue]
    var failure: String?
}

extension LibraryModel {
    /// Verify once per distinct resource, before any tile cache or PDF decoder is consulted.
    func checkOriginals(_ note: Notebook, includeHistory: Bool = false) async throws -> Bool {
        guard let store else { throw NoteError.invalid(String(localized: "资料库尚未打开")) }
        let issues = try await store.originalIssues(for: note, includeHistory: includeHistory)
        guard !issues.isEmpty else { return true }
        if active?.id == note.id {
            await leaveWorkspace()
            guard active == nil else { return false }
        }
        recovery = OriginalRecoverySession(document: note.id, title: note.title, includeHistory: includeHistory, issues: issues)
        return false
    }

    func inspectOriginals(_ note: Notebook) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            if try await checkOriginals(note, includeHistory: true) { message = String(localized: "此笔记本的 PDF 原件完整。") }
        } catch { message = error.localizedDescription }
    }

    func restoreOriginal(_ hash: String, from file: URL) async {
        guard let session = recovery, let store, !working else { return }
        working = true
        defer { working = false }
        do {
            try await store.restoreOriginal(for: session.document, hash: hash, from: file)
            await tileRenderer.purge()
            let current = try await store.notebook(session.document)
            if try await checkOriginals(current, includeHistory: session.includeHistory) {
                recovery = nil
                await open(current)
            }
        } catch { recovery?.failure = error.localizedDescription }
    }
}

struct OriginalRecoveryView: View {
    let session: OriginalRecoverySession
    @EnvironmentObject private var library: LibraryModel
    @State private var selectedHash: String?
    @State private var picking = false

    var body: some View {
        List {
            Section {
                Text("重新选择与导入时字节一致的 PDF。恢复后，引用同一原件的笔记本和副本都能继续使用。")
            } header: { Text(session.title) }
            if let failure = session.failure {
                Section { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
            }
            ForEach(session.issues) { issue in
                Section {
                    Text(reason(issue.problem))
                    Text(pages(issue.pageNumbers)).foregroundStyle(.secondary)
                    Text("SHA-256  " + issue.id).font(.footnote.monospaced()).textSelection(.enabled)
                    Button("重新选择 PDF…") {
                        selectedHash = issue.id
                        picking = true
                    }
                    .accessibilityLabel(issue.isPrimary ? String(localized: "重新选择主 PDF") : String(localized: "重新选择外部 PDF ") + String(issue.id.prefix(8)))
                } header: { Text(issue.isPrimary ? String(localized: "主 PDF") : String(localized: "外部 PDF")) }
            }
        }
        .navigationTitle("恢复 PDF 原件")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(library.active == nil ? String(localized: "返回资料库") : String(localized: "返回正在阅读的笔记")) { library.recovery = nil } }
        }
        .disabled(library.working)
        .interactiveDismissDisabled(library.working)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf]) { result in
            guard let hash = selectedHash else { return }
            switch result {
            case .success(let url): Task { await library.restoreOriginal(hash, from: url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { library.recovery?.failure = error.localizedDescription }
            }
        }
    }

    private func reason(_ problem: OriginalIssue.Problem) -> String {
        switch problem {
        case .missing: return String(localized: "库内缺少原件")
        case .mismatch: return String(localized: "库内原件损坏，SHA-256 与导入记录不一致")
        case .unreadable(let reason): return String(localized: "无法读取库内原件：") + reason
        }
    }
    private func pages(_ numbers: [Int]) -> String {
        guard !numbers.isEmpty else { return String(localized: "由笔记本或编辑历史保留") }
        let sample = numbers.prefix(6).map(String.init).joined(separator: "、")
        return String(localized: "关联 \(numbers.count) 页（第 \(sample)\(numbers.count > 6 ? "…" : "") 页）")
    }
}
