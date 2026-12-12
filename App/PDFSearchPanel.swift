import DocumentCore
import PDFEngine
import SearchEngine
import Persistence
import SwiftUI

/// One search index follows the committed pages of the open reading window.
@MainActor @Observable final class ReadingSearchIndex {
    private(set) var index:PDFTextIndex?
    private(set) var reader:SourceTextReader?
    private(set) var completed = 0
    private(set) var total = 0
    private(set) var ready = false
    private(set) var failure:String?
    var attempt = 0

    func prepare(document:Notebook,store:NotebookStore?,allowed:Bool,encrypted:Bool) async {
        index = nil; reader = nil; completed = 0; total = 0; ready = false; failure = nil
        guard allowed,let store,document.pages.contains(where:{ $0.sourceIndex != nil }) else { return }
        do {
            let root = encrypted ? nil : store.root
            let session = try await Task.detached(priority:.utility) {
                try PDFTextIndex(root:root,document:document,includeScans:true)
            }.value
            try Task.checkCancellation()
            let scan = ScanTextReader(asset:{ store.asset($0) })
            reader = SourceTextReader(asset:{ store.asset($0) })
            index = session
            try await scan.prepare(session) { done,count in
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.completed = done; self.total = count
                }
            }
            try Task.checkCancellation()
            ready = true
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
}

struct SearchReturnState {
    var term = ""
    var matchID:String?
    var limit = 100
}

struct PDFSearchPanel: View {
    let store: NotebookStore
    let document: Notebook
    let root: URL?
    var close:(() -> Void)? = nil
    let select: (PDFTextHit,[PageBox])->Void
    @Environment(\.dismiss) private var dismiss
    let pdf:ReadingSearchIndex
    @Binding var query:String
    @State private var inkIndex:PDFTextIndex?
    @State private var inkError:String?
    @State private var inkAttempt = 0
    @State private var limit = 100
    @Binding var resume:SearchReturnState
    let returning:Bool
    @State private var pendingMatch:String?
    @State private var position = ScrollPosition(idType:String.self)
    @State private var pdfMatches = Matches()
    @State private var inkMatches = Matches()
    @State private var selection:Match?
    @State private var selectionError:String?
    @FocusState private var typing:Bool

    private enum Source:String { case pdf = "PDF 正文", ink = "手写笔记" }
    private struct Match:Identifiable {
        let source:Source
        let hit:PDFTextHit
        var id:String { source.rawValue + "/" + hit.id }
    }
    private struct Matches {
        var term = ""
        var limit = 0
        var rows:[Match] = []
        var more = false
        var error:String?
    }
    private struct Request:Equatable {
        let term:String
        let index:ObjectIdentifier?
        let limit:Int
        var completed = 0
        var ready = true
    }
    init(document:Notebook,store:NotebookStore,pdf:ReadingSearchIndex,query:Binding<String>,resume:Binding<SearchReturnState>,returning:Bool,root:URL?,close:(() -> Void)? = nil,select:@escaping (PDFTextHit,[PageBox])->Void) {
        self.document = document; self.store = store; self.pdf = pdf
        _resume = resume; self.returning = returning
        let prior = resume.wrappedValue
        let same = prior.term == query.wrappedValue.trimmingCharacters(in:.whitespacesAndNewlines)
        _pendingMatch = State(initialValue:returning && same ? prior.matchID : nil)
        _limit = State(initialValue:returning && same ? prior.limit : 100)
        _query = query; self.root = root; self.close = close; self.select = select
    }
    private var term:String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var hasPDF:Bool { document.pages.contains { $0.sourceIndex != nil } }
    private var hits:[Match] {
        let printed = pdfMatches.term == term ? pdfMatches.rows : []
        let handwritten = inkMatches.term == term ? inkMatches.rows : []
        return (printed+handwritten).sorted { a,b in
            if a.hit.number != b.hit.number { return a.hit.number < b.hit.number }
            if a.source != b.source { return a.source == .pdf }
            return a.hit.start < b.hit.start
        }
    }
    private var more:Bool { (pdfMatches.term == term && pdfMatches.more) || (inkMatches.term == term && inkMatches.more) }
    private var loadingMore:Bool {
        (pdfMatches.term == term && pdfMatches.more && pdfMatches.limit < limit) ||
        (inkMatches.term == term && inkMatches.more && inkMatches.limit < limit)
    }
    private var busy:Bool {
        (hasPDF && pdf.failure == nil && (!pdf.ready || pdfMatches.term != term)) ||
            (inkError == nil && (inkIndex == nil || inkMatches.term != term))
    }
    private var problem:String? {
        if let selectionError { return selectionError }
        if let message = pdf.failure ?? (pdfMatches.term == term ? pdfMatches.error : nil) { return String(localized: "PDF 正文：")+message }
        if let message = inkError ?? (inkMatches.term == term ? inkMatches.error : nil) { return String(localized: "手写笔记：")+message }
        return nil
    }

    private var searchBar:some View {
        HStack(spacing:0) {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary).padding(.leading,14)
            TextField("在当前笔记中查找",text:$query)
                .textFieldStyle(.plain).focused($typing).submitLabel(.search)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.leading,8).frame(minHeight:44)
                .accessibilityIdentifier("document-find-field")
            if !query.isEmpty {
                EditorIcon(title:String(localized: "清除搜索文字"),symbol:"xmark.circle.fill") { query = ""; typing = true }
            }
            EditorIcon(title:String(localized: "关闭"),symbol:"xmark") {
                typing = false
                if let close { close() } else { dismiss() }
            }.keyboardShortcut(.cancelAction)
        }.padding(.trailing,3).floatingNavigationChrome(in:Capsule())
    }

    private func snippet(_ hit:PDFTextHit)->AttributedString {
        var text = AttributedString(hit.excerpt)
        if let match = text.range(of:term,options:[.caseInsensitive,.diacriticInsensitive]) {
            text[match].font = .body.bold()
            text[match].foregroundColor = .primary
        }
        return text
    }

    private func result(_ match:Match) -> some View {
        let hit = match.hit
        return Button {
            selectionError = nil
            selection = match
        } label: {
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    if returning && resume.matchID == match.id { Image(systemName:"checkmark").accessibilityLabel("上次查看") }
                    Text(String(localized: "第 \(hit.number) 页"))
                    Label(LocalizedStringKey(match.source.rawValue),systemImage:match.source == .pdf ? "doc.text" : "pencil")
                }.font(.caption).foregroundStyle(.secondary)
                Text(snippet(hit)).lineLimit(3)
            }.frame(maxWidth:.infinity, minHeight:44, alignment:.leading)
                .padding(.vertical,6).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("\(match.source == .ink ? "ink" : "pdf")-match-\(hit.number)-\(hit.start)")
    }

    private var resultList:some View {
        PanelScrollView(horizontal:false,identifier:"search-scroll-thumb",label:String(localized: "搜索结果滚动条"),position:$position) {
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(hits) { hit in
                    result(hit).overlay(alignment:.bottom) { Divider() }.id(hit.id)
                }
                if more {
                    Button {
                        typing = false
                        limit += 100
                    } label: {
                        HStack {
                            if loadingMore { ProgressView() }
                            Text(loadingMore ? String(localized: "正在加载") : String(localized: "更多结果"))
                        }.frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
                    }.disabled(loadingMore).accessibilityIdentifier("search-load-more")
                }
            }.scrollTargetLayout().padding(.trailing,20)
        }.frame(maxHeight:min(CGFloat(hits.count)*100+8,380))
         .onChange(of:pendingMatch.map { id in hits.contains { $0.id == id } } == true,initial:true) { _,found in
             guard found,let id = pendingMatch else { return }
             position.scrollTo(id:id,anchor:.center)
             pendingMatch = nil
         }
    }

    private func find(_ index:PDFTextIndex?,source:Source) async {
        let text = term
        guard !text.isEmpty,let index else { return }
        var matches = Matches(term:text,limit:limit)
        do {
            let found = try await index.find(text,limit:limit+1)
            matches.rows = found.prefix(limit).map { Match(source:source,hit:$0) }
            matches.more = found.count > limit
        } catch { matches.error = error.localizedDescription }
        guard !Task.isCancelled else { return }
        if source == .pdf { pdfMatches = matches } else { inkMatches = matches }
    }

    private func open(_ match:Match) async {
        do {
            let boxes:[PageBox]
            switch match.source {
            case .pdf:
                guard let index = pdf.index,let reader = pdf.reader else { return }
                boxes = try await index.boxes(for:match.hit) { try await reader.rectangles(for:$0) }
            case .ink:
                guard let inkIndex else { return }
                boxes = try await HandwritingSearch.locate(match.hit,in:document.id,store:store,index:inkIndex)
            }
            try Task.checkCancellation()
            resume = SearchReturnState(term:term,matchID:match.id,limit:limit)
            select(match.hit,boxes)
        } catch {
            if !Task.isCancelled { selectionError = error.localizedDescription; selection = nil }
        }
    }

    var body:some View {
        VStack(alignment:.trailing,spacing:6) {
            searchBar
            if !term.isEmpty {
                VStack(alignment:.leading,spacing:4) {
                    if let problem {
                        Text(problem).foregroundStyle(.secondary)
                        Button("重新读取") { selectionError = nil; pdf.attempt += 1; inkAttempt += 1 }
                    }
                    if !hits.isEmpty {
                        Text(more ? String(localized: "已列出 \(hits.count) 处匹配") : String(localized: "\(hits.count) 处匹配"))
                            .font(.subheadline.weight(.semibold))
                        if hits.count == 1,let only = hits.first { result(only) }
                        else { resultList }
                    }
                    if busy { ProgressView(String(localized: "正在查找")).font(.footnote) }
                    else if hits.isEmpty && problem == nil { Text("没有匹配的文字").foregroundStyle(.secondary) }
                }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                    .navigationPanelSurface(radius:20)
            }
        }
        .onAppear { typing = !returning }
        .onChange(of:term) { _,_ in
            limit = 100
            pendingMatch = nil
            resume = SearchReturnState()
            selection = nil
            selectionError = nil
            position.scrollTo(edge:.top)
        }
        .onReceive(LibraryModel.windowEdits) { change in
            if change.document == document.id && change.library == store.root { inkAttempt += 1 }
        }
        .task(id:inkAttempt,priority:.utility) {
            inkError = nil; inkIndex = nil; inkMatches = Matches()
            do {
                let index = try await HandwritingSearch.prepare(store:store,document:document,root:root)
                try Task.checkCancellation()
                inkIndex = index
            } catch { if !Task.isCancelled { inkError = error.localizedDescription } }
        }
        .task(id:Request(term:term,index:pdf.index.map(ObjectIdentifier.init),limit:limit,completed:pdf.completed,ready:pdf.ready)) {
            await find(pdf.index,source:.pdf)
        }
        .task(id:Request(term:term,index:inkIndex.map(ObjectIdentifier.init),limit:limit)) {
            await find(inkIndex,source:.ink)
        }
        .task(id:selection?.id) { if let selection { await open(selection) } }
    }
}
