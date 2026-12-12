import DocumentCore
import PDFEngine
import Persistence
import SwiftUI

enum NotebookShareRequest {
    case pdf([UUID]?,editableAnnotations:Bool), native, png([UUID]?), ink, screenshot
}

struct NotebookShareForm: View {
    enum Format: String, CaseIterable { case pdf = "PDF", native = "可编辑笔记", png = "PNG", screenshot = "视口截图", ink = "笔迹数据" }
    enum Scope: String, CaseIterable { case current = "当前页", all = "整本", range = "指定页" }
    let fromSelection:Bool
    let note: Notebook
    let index: Int
    let allowVisual, allowCopy: Bool
    let store: NotebookStore?
    let confirm: (NotebookShareRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var format: Format
    @State private var scope = Scope.all
    @State private var input = ""
    @State private var pickingPages = false
    @State private var editableAnnotations = false
    @State private var chosenPages:[UUID]?
    @State private var renderer = ThumbnailRenderer()

    init(note:Notebook,index:Int,allowVisual:Bool,allowCopy:Bool,store:NotebookStore?,selectedPages:[UUID]? = nil,confirm:@escaping (NotebookShareRequest)->Void) {
        fromSelection = selectedPages != nil
        self.note = note; self.index = index; self.allowVisual = allowVisual; self.allowCopy = allowCopy
        self.store = store; self.confirm = confirm
        _format = State(initialValue:allowVisual ? .pdf : .native)
        _scope = State(initialValue:selectedPages == nil ? .all : .range)
        _chosenPages = State(initialValue:selectedPages)
    }

    private var chosenIndices:[Int]? {
        guard let chosenPages else { return try? PageRanges.indices(input,count:note.pages.count) }
        let slots = Dictionary(uniqueKeysWithValues:note.pages.enumerated().map { ($0.element.id,$0.offset) })
        let indices = chosenPages.compactMap { slots[$0] }
        return indices.count == chosenPages.count ? indices : nil
    }

    private var exportScope: Scope {
        if format == .png && scope == .all { return .current }
        return scope
    }

    var body: some View {
        let current = min(index,note.pages.count-1)
        let hasScope = format == .pdf || format == .png
        let needsPages = hasScope && exportScope == .range
        let indices = needsPages ? chosenIndices : nil
        let wholeBook = format == .native || (format == .pdf && exportScope == .all)
        let previewIndex = wholeBook ? 0 : indices?.first ?? current
        let page = note.pages[previewIndex]
        NavigationStack {
            Form {
                Section {
                    HStack(spacing:16) {
                        ThumbnailCell(page:page,url:note.hash(for:page).flatMap { store?.asset($0) },store:store,renderer:renderer)
                            .frame(width:78,height:96)
                        VStack(alignment:.leading,spacing:5) {
                            Text(note.title).font(.headline)
                            Group {
                                if wholeBook { Text(String(localized: "整本 · 共 \(note.pages.count) 页")) }
                                else if needsPages { Text(String(localized: "已选 \(indices?.count ?? 0) 页 / 共 \(note.pages.count) 页")) }
                                else { Text(String(localized: "第 \(previewIndex+1) 页 / 共 \(note.pages.count) 页")) }
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Picker("文件格式",selection:$format) {
                        ForEach(Format.allCases.filter { format in
                            if fromSelection { return allowVisual && (format == .pdf || format == .png) }
                            switch format { case .pdf,.png: return allowVisual; case .screenshot: return allowCopy; default: return true }
                        },id:\.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
                    }.accessibilityIdentifier("文件格式")
                }
                if hasScope {
                    Section("导出范围") {
                        if !fromSelection {
                            Picker("导出范围",selection:Binding(get:{ exportScope },set:{ scope = $0 })) {
                                Text(LocalizedStringKey(Scope.current.rawValue)).tag(Scope.current)
                                if format == .pdf { Text(LocalizedStringKey(Scope.all.rawValue)).tag(Scope.all) }
                                Text(LocalizedStringKey(Scope.range.rawValue)).tag(Scope.range)
                            }.pickerStyle(.segmented)
                        }
                        if needsPages {
                            Button {
                                pickingPages = true
                            } label: {
                                HStack {
                                    Label("点选页面",systemImage:"rectangle.grid.2x2")
                                    Spacer()
                                    if format == .png { Text("每页一张图片").foregroundStyle(.secondary) }
                                    Image(systemName:"chevron.forward").foregroundStyle(.tertiary)
                                }.frame(minHeight:44).contentShape(Rectangle())
                            }.accessibilityLabel("点选导出页面")
                            TextField("页码或范围",text:Binding(get:{
                                if chosenPages != nil,let indices { return indices.map { String($0+1) }.joined(separator:", ") }
                                return input
                            },set:{ input = $0; chosenPages = nil }),prompt:Text("也可输入页码，如 7, 1-3")).keyboardType(.numbersAndPunctuation)
                                .accessibilityLabel("页码或范围").accessibilityIdentifier("页码或范围")
                            if (!input.isEmpty || chosenPages != nil), indices == nil { Text("请检查页码、范围及重复页").font(.caption).foregroundStyle(.red) }
                        }
                    }
                }
                if format == .pdf {
                    if allowCopy {
                        Button { editableAnnotations.toggle() } label: {
                            HStack {
                                Text("顶层批注可编辑")
                                Spacer()
                                Toggle("",isOn:.constant(editableAnnotations)).labelsHidden().allowsHitTesting(false).accessibilityHidden(true)
                            }.frame(minHeight:44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                         .accessibilityRepresentation { Toggle("顶层批注可编辑",isOn:$editableAnnotations) }
                        if editableAnnotations {
                            Text("完整的不透明笔迹、正置文字框、直线、正置矩形和椭圆连续位于顶层时，可以在 PDF 阅读器中选中和移动。荧光笔、局部擦除片段和锁定对象按纸面外观导出。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Text("PDF 保留纸面内容、矢量笔迹与章节目录。原件中的交互表单、数字签名和部分链接或批注可能无法保留。").font(.footnote).foregroundStyle(.secondary)
                }
            }.navigationTitle("导出与分享").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("导出") {
                        let selection = indices?.map { note.pages[$0].id }
                        guard !needsPages || selection?.isEmpty == false else { return }
                        switch format {
                        case .pdf:
                            let pages = exportScope == .current ? [note.pages[current].id] : selection
                            confirm(.pdf(pages,editableAnnotations:editableAnnotations))
                        case .native: confirm(.native)
                        case .png: confirm(.png(selection))
                        case .ink: confirm(.ink)
                        case .screenshot: confirm(.screenshot)
                        }
                    }.disabled(needsPages && indices?.isEmpty != false)
                }
            }
        }
        .sheet(isPresented:$pickingPages) {
            ExportPagePicker(note:note,current:current,store:store,renderer:renderer,initial:chosenPages ?? (indices ?? []).map { note.pages[$0].id }) { picked in
                chosenPages = picked; input = ""
                pickingPages = false
            }
        }
        .presentationDetents([.medium,.large])
    }
}

struct RankedPagePreview<Preview: View>: View {
    let number: Int
    let rank: Int?
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        VStack(spacing:5) {
            preview().frame(height:110)
            Text(String(localized: "第 \(number) 页")).font(.caption.monospacedDigit())
        }
        .frame(maxWidth:.infinity).padding(6).contentShape(Rectangle())
        .overlay {
            if rank != nil { RoundedRectangle(cornerRadius:8).strokeBorder(.tint,lineWidth:2) }
        }
        .overlay(alignment:.topTrailing) {
            if let rank {
                Text(String(rank+1)).font(.caption.bold().monospacedDigit()).padding(5)
                    .documentBadge(in:Capsule()).padding(3)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct ExportPagePicker: View {
    let note:Notebook
    let current:Int
    let store:NotebookStore?
    let renderer:ThumbnailRenderer
    let confirm:([UUID])->Void
    @Environment(\.dismiss) private var dismiss
    @State private var order:[UUID]

    init(note:Notebook,current:Int,store:NotebookStore?,renderer:ThumbnailRenderer,initial:[UUID],confirm:@escaping ([UUID])->Void) {
        self.note = note; self.current = current; self.store = store; self.renderer = renderer
        self.confirm = confirm
        _order = State(initialValue:initial)
    }

    var body:some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:112))],spacing:12) {
                        ForEach(note.pages.indices,id:\.self) { index in
                            let page = note.pages[index]
                            let rank = order.firstIndex(of:page.id)
                            Button {
                                if let rank { order.remove(at:rank) } else { order.append(page.id) }
                            } label: {
                                RankedPagePreview(number:index+1,rank:rank) {
                                    ThumbnailCell(page:page,url:note.hash(for:page).flatMap { store?.asset($0) },store:store,renderer:renderer)
                                }
                            }.buttonStyle(.plain).id(page.id)
                             .accessibilityIdentifier("export-page-"+String(index+1))
                             .accessibilityLabel(String(localized: "第 \(index+1) 页"))
                             .accessibilityValue(rank.map { String(localized: "导出顺序 \($0+1)") } ?? String(localized: "未选"))
                             .accessibilityAddTraits(rank != nil ? .isSelected : [])
                        }
                    }.padding()
                }.onAppear { proxy.scrollTo(order.first ?? note.pages[current].id,anchor:.center) }
            }
            .onChange(of:note.pages.map(\.id)) { _,live in
                let remaining = Set(live); order.removeAll { !remaining.contains($0) }
            }
            .navigationTitle("按导出顺序点选").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("使用所选页") { confirm(order) }.disabled(order.isEmpty)
                }
            }
        }
    }
}
