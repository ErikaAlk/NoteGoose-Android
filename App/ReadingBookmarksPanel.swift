import DocumentCore
import SwiftUI

struct ReadingBookmarksPanel: View {
    @ObservedObject var library: LibraryModel
    let anchor: ReadingPosition?
    let select: (ReadingPosition)->Void
    @State private var position = ScrollPosition()
    @State private var query = ""
    @State private var editing: Entry?
    @State private var title = ""
    @State private var failure: String?
    private struct Entry: Identifiable {
        let page: NotePage
        let number: Int
        let mark: ReadingBookmark
        var id:UUID { mark.id }
    }
    private var entries:[Entry] {
        (library.active?.pages ?? []).enumerated().flatMap { i,page in
            (page.bookmarks ?? []).map { Entry(page:page,number:i+1,mark:$0) }
        }
    }
    var body: some View {
        let bookmarks = entries
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = bookmarks.filter { term.isEmpty || $0.mark.title.localizedCaseInsensitiveContains(term) }
        VStack(spacing:0) {
            if !bookmarks.isEmpty {
                HStack {
                    Image(systemName:"line.3.horizontal.decrease").foregroundStyle(.secondary)
                    TextField("筛选书签",text:$query)
                    if !query.isEmpty {
                        EditorIcon(title:String(localized: "清除筛选"),symbol:"xmark.circle.fill") { query = "" }
                    }
                }.padding(.horizontal,16).frame(minHeight:44)
            }
            PanelScrollView(horizontal:false,identifier:"bookmark-scroll-thumb",label:String(localized: "书签滚动条"),position:$position) {
                LazyVStack(alignment:.leading,spacing:4) {
                    if library.permissions.editable,let note = library.active {
                        Button("为当前位置添加书签",systemImage:"bookmark.badge.plus") {
                            guard let anchor = library.readerViewport?.position ?? anchor,
                                  let i = note.pages.firstIndex(where:{ $0.id == anchor.pageID }) else { return }
                            let page = note.pages[i]
                            do {
                                let bookmark = try ReadingBookmark(title:String(localized: "第 \(i+1) 页"),at:anchor,on:page)
                                submit(page:page.id,before:nil,after:bookmark)
                            } catch { failure = error.localizedDescription }
                        }.frame(minHeight:44)
                    }
                    if bookmarks.isEmpty { Text("还没有书签").foregroundStyle(.secondary) }
                    else if matches.isEmpty { Text("没有匹配的书签").foregroundStyle(.secondary) }
                    ForEach(matches) { entry in
                        HStack {
                            Button { select(entry.mark.position(on:entry.page)) } label: {
                                VStack(alignment:.leading) {
                                    Text(entry.mark.title)
                                    if entry.mark.title != String(localized: "第 \(entry.number) 页") {
                                        Text(String(localized: "第 \(entry.number) 页")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.accessibilityLabel(entry.mark.title).accessibilityIdentifier("reading-bookmark")
                            if library.permissions.editable {
                                Menu {
                                    Button("重命名书签") { title = entry.mark.title; editing = entry }
                                    Button("移除书签",role:.destructive) { submit(page:entry.page.id,before:entry.mark,after:nil) }
                                } label: { Image(systemName:"ellipsis.circle").frame(minWidth:44,minHeight:44) }
                                .accessibilityLabel(entry.mark.title+String(localized: "的书签操作"))
                            }
                        }.buttonStyle(.borderless).frame(minHeight:44)
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                }.padding(.leading,16).padding(.trailing,24)
            }
        }
        .alert("重命名书签",isPresented:Binding(get:{ editing != nil },set:{ if !$0 { editing = nil } }),presenting:editing) { entry in
            TextField("书签名称",text:$title)
            Button("保存") { submit(page:entry.page.id,before:entry.mark,after:entry.mark.renamed(title)) }
            Button("取消",role:.cancel) {}
        }
    }
    private func submit(page:UUID,before:ReadingBookmark?,after:ReadingBookmark?) {
        Task {
            if await library.editPages(.updateBookmark(page:page,before:before,after:after)) {
                failure = nil
                if before == nil || entries.isEmpty { query = "" }
            }
            else { failure = library.message ?? String(localized: "书签保存失败") }
        }
    }
}
