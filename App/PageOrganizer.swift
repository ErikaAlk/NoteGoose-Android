import DocumentCore
import PDFEngine
import Persistence
import UniformTypeIdentifiers
import SwiftUI

struct DefaultPaperSection: View {
    var showsHeader = true
    @AppStorage(ReaderPreferences.paperKey,store:ReaderPreferences.store) private var paper = PaperTemplate.blank

    var body: some View {
        Section {
            PaperControls(paper:$paper)
        } header: {
            if showsHeader { Text("默认纸张") }
        } footer: {
            Text("用于新建笔记和添加页面。修改这里的设置不会改变已有页面。")
        }
    }
}

private struct PaperControls: View {
    @Binding var paper: PaperTemplate

    var body: some View {
        HStack(spacing:12) {
            ForEach(PaperTemplate.allCases,id:\.self) { preset in
                let chosen = paper.kind == preset.kind
                Button {
                    if !chosen { paper = preset }
                } label: {
                    VStack(spacing:6) {
                        sample(chosen ? paper : preset)
                            .frame(width:62,height:76)
                            .overlay {
                                RoundedRectangle(cornerRadius:5)
                                    .strokeBorder(chosen ? Color.primary : Color.secondary.opacity(0.4),lineWidth:chosen ? 2 : 1)
                            }
                        Text(preset.title).font(.subheadline.weight(chosen ? .semibold : .regular))
                    }.frame(maxWidth:.infinity).contentShape(Rectangle())
                }.buttonStyle(.plain)
                 .accessibilityLabel(preset.title)
                 .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }.padding(.vertical,6)
        if paper.kind != .blank {
            Stepper(value:Binding(get:{ paper.spacing },set:{
                paper = paper.adjusted(spacing:$0,quarterPoints:paper.quarterPoints)
            }),in:PaperTemplate.spacingRange) {
                HStack {
                    Text(paper.kind == .grid ? String(localized:"方格大小") : String(localized:"行距"))
                    Spacer()
                    Text(verbatim:"\(paper.spacing) pt").monospacedDigit().foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("paper-spacing")
            Picker("线条粗细",selection:Binding(get:{ paper.quarterPoints },set:{
                paper = paper.adjusted(spacing:paper.spacing,quarterPoints:$0)
            })) {
                ForEach(PaperTemplate.weights,id:\.self) { weight in
                    Text(verbatim:"\(Double(weight) / 4) pt").tag(weight)
                }
            }.accessibilityIdentifier("paper-weight")
        }
    }

    private func sample(_ template:PaperTemplate) -> some View {
        Canvas { context,size in
            let rect = CGRect(origin:.zero,size:size)
            context.fill(Path(roundedRect:rect,cornerRadius:5),with:.color(.white))
            guard template.kind != .blank else { return }
            let step = CGFloat(template.spacing) * 0.5
            var path = Path()
            for y in stride(from:step,to:size.height-3,by:step) {
                path.move(to:CGPoint(x:3,y:y)); path.addLine(to:CGPoint(x:size.width-3,y:y))
            }
            if template.kind == .grid {
                for x in stride(from:step,to:size.width-3,by:step) {
                    path.move(to:CGPoint(x:x,y:3)); path.addLine(to:CGPoint(x:x,y:size.height-3))
                }
            }
            context.stroke(path,with:.color(.gray.opacity(0.7)),lineWidth:template.lineWidth * 1.5)
        }
    }
}

struct PageInsertionPanel: View {
    @Binding var side: InsertionSide
    let add: (PaperTemplate) -> Void
    let external: () -> Void
    let templates: () -> Void
    @AppStorage(ReaderPreferences.paperKey,store:ReaderPreferences.store) private var defaultPaper = PaperTemplate.blank
    // Follow the default until a paper is explicitly chosen for this insertion.
    @State private var overridePaper: PaperTemplate?
    private var paper: PaperTemplate { overridePaper ?? defaultPaper }

    private var defaultSummary: String {
        if defaultPaper.kind == .blank { return defaultPaper.title }
        return "\(defaultPaper.title) · \(defaultPaper.spacing) pt · \(defaultPaper.lineWidth.formatted()) pt"
    }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Picker("插入位置",selection:$side) {
                    Text("在本页前插入").tag(InsertionSide.before)
                    Text("在本页后插入").tag(InsertionSide.after)
                }.pickerStyle(.segmented)
                Section("本次纸张") {
                    PaperControls(paper:Binding(get:{ paper },set:{ overridePaper = $0 }))
                }
                Section {
                    NavigationLink {
                        Form { DefaultPaperSection(showsHeader:false) }
                            .navigationTitle("默认纸张")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent {
                            Text(defaultSummary)
                        } label: {
                            Label("默认纸张",systemImage:"gearshape")
                        }
                    }.accessibilityIdentifier("edit-default-paper")
                }
                Section {
                    Button("我的 PDF 模板",systemImage:"square.grid.2x2",action:templates)
                    Button("从外部 PDF 选页…",systemImage:"doc.badge.plus",action:external)
                }
            }
            .navigationTitle("插入页面").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("插入") { add(paper) }.accessibilityIdentifier("confirm-insert-page")
                }
            }
        }
    }
}

private struct PageFrames: PreferenceKey {
    static var defaultValue: [UUID:CGRect] { [:] }
    static func reduce(value:inout [UUID:CGRect],nextValue:()->[UUID:CGRect]) {
        value.merge(nextValue(),uniquingKeysWith:{ _,new in new })
    }
}

struct PageCardDrag:Codable,Transferable {
    let document:UUID
    let page:UUID
    let library:URL
    let window: UUID

    static let type = UTType(exportedAs:"app.notegoose.organizer-page",conformingTo:.data)

    static var transferRepresentation:some TransferRepresentation {
        CodableRepresentation(contentType:Self.type).visibility(.ownProcess)
    }
}

/// Capture the insertion edge in the thumbnail's coordinate space before the
/// external provider starts its asynchronous file transfer.
private struct RailPageDrop: DropDelegate {
    let axis: ReaderScrollAxis
    let size: CGSize
    @Binding var targeted: Bool
    @Binding var fileEdge: InsertionSide?
    let receivePage: (PageCardDrag) -> Void
    let receivePDF: (Result<DroppedLibraryFile,Error>,InsertionSide) -> Void

    private func side(at location: CGPoint) -> InsertionSide {
        let leading = axis == .horizontal ? location.x < size.width/2 : location.y < size.height/2
        return leading ? .before : .after
    }

    private func update(_ info: DropInfo) {
        targeted = true
        fileEdge = info.hasItemsConforming(to:[PageCardDrag.type]) ? nil : side(at:info.location)
    }

    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation:fileEdge == nil ? .move : .copy)
    }
    func dropExited(info: DropInfo) { targeted = false; fileEdge = nil }

    func performDrop(info: DropInfo) -> Bool {
        let side = side(at:info.location)
        targeted = false; fileEdge = nil
        let items = info.itemProviders(for:[PageCardDrag.type,.pdf])
        guard items.count == 1,let provider = items.first else {
            receivePDF(.failure(NoteError.invalid(String(localized: "请一次拖入一份 PDF，再点选所需页面"))),side)
            return false
        }
        if provider.hasItemConformingToTypeIdentifier(PageCardDrag.type.identifier) {
            _ = provider.loadTransferable(type:PageCardDrag.self) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let page): receivePage(page)
                    case .failure(let error): receivePDF(.failure(error),side)
                    }
                }
            }
        } else {
            provider.loadFileRepresentation(forTypeIdentifier:UTType.pdf.identifier) { url,error in
                let result = Result {
                    guard let url else { throw error ?? NoteError.invalid(String(localized: "无法读取拖入的 PDF")) }
                    return try DroppedLibraryFile(url,extension:"pdf")
                }
                DispatchQueue.main.async { receivePDF(result,side) }
            }
        }
        return true
    }
}

struct ReorderPageCard:ViewModifier {
    let item:PageCardDrag?
    var axis:ReaderScrollAxis = .vertical
    var dropPDF:((Result<DroppedLibraryFile,Error>,InsertionSide)->Void)?
    let drop:(PageCardDrag)->Bool
    @State private var targeted = false
    @State private var fileEdge:InsertionSide?
    @State private var targetSize = CGSize.zero

    private func accept(_ cards:[PageCardDrag],at item:PageCardDrag) -> Bool {
        guard cards.count == 1,let card = cards.first,card.library == item.library,card.page != item.page else { return false }
        return drop(card)
    }

    @ViewBuilder func body(content:Content) -> some View {
        if let item {
            let card = content.draggable(item)
                .overlay {
                    if let fileEdge {
                        let align:Alignment = axis == .horizontal ? (fileEdge == .before ? .leading : .trailing)
                            : (fileEdge == .before ? .top : .bottom)
                        Rectangle().fill(Color.accentColor)
                            .frame(width:axis == .horizontal ? 4 : nil,height:axis == .horizontal ? nil : 4)
                            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:align).allowsHitTesting(false)
                    } else if targeted {
                        ZStack(alignment:.bottom) {
                            RoundedRectangle(cornerRadius:8).strokeBorder(.tint,lineWidth:3)
                            Text("移动到此处").font(.caption).padding(4).floatingNavigationChrome(in:Capsule()).padding(4)
                        }.allowsHitTesting(false)
                    }
                }
            if let dropPDF {
                let delegate = RailPageDrop(axis:axis,size:targetSize,targeted:$targeted,fileEdge:$fileEdge,
                    receivePage:{ _ = accept([$0],at:item) },receivePDF:dropPDF)
                let destination = card.onGeometryChange(for:CGSize.self,of:{ $0.size }) { targetSize = $0 }
                    .onDrop(of:[PageCardDrag.type,.pdf],delegate:delegate)
                if #available(iOS 27.0,*) { destination.dragConfiguration(.init(allowMove:true)) }
                else { destination }
            } else if #available(iOS 27.0,*) {
                card.dragConfiguration(.init(allowMove:true))
                    .dropDestination(for:PageCardDrag.self) { cards,_ in _ = accept(cards,at:item) }
                    .dropConfiguration { session in DropConfiguration(operation:session.localSession == nil ? .forbidden : .move) }
                    .onDropSessionUpdated { session in targeted = session.phase == .active || session.phase == .entering }
            } else {
                card.dropDestination(for:PageCardDrag.self) { cards,_ in accept(cards,at:item) } isTargeted:{ targeted = $0 }
            }
        } else { content }
    }
}

struct ThumbnailBrowser: View {
    @ObservedObject var library: LibraryModel
    let initial: UUID
    let editable: Bool
    let insert:(UUID)->Void
    let pin:(()->Void)?
    let pinned:Bool
    let shareSelection: (([UUID])->Void)?
    let select: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var renderer = ThumbnailRenderer()
    @State private var position = ScrollPosition(idType:UUID.self)
    @State private var scrolledToInitialPage = false
    @State private var frames = [UUID:CGRect]()
    @State private var dropTarget: UUID?
    @State private var multiple = false
    @State private var marked = Set<UUID>()
    @State private var batchDelete = false
    @State private var batchPosition = false
    @State private var transferring = false
    @State private var composition:NotebookSplitDraft?
    @State private var selected: UUID?
    @State private var deletion: UUID?
    @State private var enteringPosition = false
    @State private var destination = ""
    @State private var resizing: NotePage?

    init(library:LibraryModel,initial:UUID,editable:Bool,insert:@escaping(UUID)->Void,pin:(()->Void)?,pinned:Bool,shareSelection:(([UUID])->Void)? = nil,select:@escaping (UUID)->Void) {
        self.library = library; self.initial = initial; self.editable = editable; self.shareSelection = shareSelection; self.select = select
        self.insert = insert; self.pin = pin; self.pinned = pinned
    }

    var body: some View {
        NavigationStack {
            if let note = library.active {
                let current = selected ?? (note.pages.indices.contains(library.index) ? note.pages[library.index].id : initial)
                let canArrange = editable && !multiple && !enteringPosition
                Group {
                    PanelScrollView(horizontal:false,identifier:"thumbnail-scroll-thumb",label:String(localized: "页面管理滚动条"),position:$position) {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:editable ? 144 : 108))],spacing:12) {
                            ForEach(Array(note.pages.enumerated()),id:\.element.id) { index,page in
                                VStack(spacing:0) {
                                    ZStack(alignment:.topTrailing) {
                                        thumbnail(page,number:index+1,in:note,current:current)
                                            .modifier(ReorderPageCard(item:canArrange && !library.working ? library.store.map { PageCardDrag(document:note.id,page:page.id,library:$0.root,window:library.dragWindow) } : nil) { drag in
                                                if drag.document != note.id {
                                                    return library.receivePageDrag(drag,before:page.id)
                                                }
                                                guard !library.working,let live = library.active,live.id == note.id,
                                                      live.pages.contains(where:{ $0.id == drag.page }),
                                                      let slot = live.pages.firstIndex(where:{ $0.id == page.id }) else { return false }
                                                selected = drag.page; edit(.move(drag.page,to:slot))
                                                return true
                                            })
                                        if multiple {
                                            Image(systemName:marked.contains(page.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(marked.contains(page.id) ? Color.primary : Color.secondary)
                                                .padding(7).allowsHitTesting(false).accessibilityHidden(true)
                                        } else if canArrange {
                                            Image(systemName:"line.3.horizontal")
                                                .font(.footnote.bold()).foregroundStyle(.secondary)
                                                .frame(width:44,height:44).contentShape(Rectangle())
                                                .accessibilityLabel(String(localized: "拖动第 \(index+1) 页"))
                                                .accessibilityIdentifier("page-grip-\(index+1)")
                                                .highPriorityGesture(DragGesture(minimumDistance:3,coordinateSpace:.named("page-grid"))
                                                    .onChanged { drag in dropTarget = frames.first { $0.value.contains(drag.location) }?.key }
                                                    .onEnded { drag in
                                                        dropTarget = nil
                                                        guard !library.working,let id = frames.first(where:{ $0.value.contains(drag.location) })?.key,
                                                              id != page.id,let live = library.active,live.id == note.id,
                                                              let slot = live.pages.firstIndex(where:{ $0.id == id }) else { return }
                                                        edit(.move(page.id,to:slot))
                                                    })
                                        }
                                    }
                                }.background {
                                    if canArrange {
                                        GeometryReader { bounds in
                                            Color.clear.preference(key:PageFrames.self,value:[page.id:bounds.frame(in:.named("page-grid"))])
                                        }
                                    }
                                }.id(page.id)
                            }
                        }.scrollTargetLayout().id(library.pageGeneration).padding().padding(.trailing,12).coordinateSpace(name:"page-grid")
                         .onPreferenceChange(PageFrames.self) { frames = $0 }
                    }
                    .onAppear {
                        guard !scrolledToInitialPage else { return }
                        scrolledToInitialPage = true
                        position.scrollTo(id:initial,anchor:.center)
                    }
                    .onChange(of:library.pageGeneration) { _,_ in if let live = library.active,live.pages.indices.contains(library.index) { position.scrollTo(id:live.pages[library.index].id,anchor:.center) } }
                    .onChange(of:selected) { _,next in if let next { position.scrollTo(id:next,anchor:.center) } }
                }
                .background(Color(uiColor:.secondarySystemBackground).ignoresSafeArea())
                .safeAreaInset(edge:.bottom) {
                    if multiple { batchBar(note) }
                    else if enteringPosition, editable {
                        HStack {
                            Button("取消") { enteringPosition = false }
                            TextField("目标页码",text:$destination)
                                .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                                .submitLabel(.go).frame(width:90)
                                .onSubmit { move(current,to:destination,count:note.pages.count) }
                            Button { move(current,to:destination,count:note.pages.count) } label: {
                                Text("移动").fontWeight(.semibold).frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .disabled(!(1...note.pages.count).contains(Int(destination) ?? 0))
                        }.padding(8).floatingNavigationChrome(in:RoundedRectangle(cornerRadius:14))
                         .padding(.bottom,8)
                    }
                    else if editable, let index = note.pages.firstIndex(where:{ $0.id == current }) {
                        pageTools(note.pages[index],number:index+1,count:note.pages.count)
                    }
                }
                .confirmationDialog(deleteTitle(in:note),isPresented:Binding(get:{ deletion != nil },set:{ if !$0 { deletion = nil } }),titleVisibility:.visible,presenting:deletion) { id in
                    Button("删除本页",role:.destructive) { edit(.delete(id)) }
                }
                .sheet(item:$resizing) { page in
                    PageSizeForm(page:page,source:note.hash(for:page).flatMap { library.store?.asset($0) },store:library.store,renderer:renderer) { bounds in
                        resizing = nil
                        edit(.resizePage(page:page.id,bounds:bounds))
                    }
                }
                .navigationTitle(enteringPosition ? String(localized: "选择目标位置") : String(localized: "页面管理"))
                .toolbar {
                    if let pin {
                        ToolbarItem(placement:.topBarTrailing) {
                            EditorIcon(title:pinned ? String(localized: "收起页面栏") : String(localized: "固定页面栏"),symbol:pinned ? "pin.slash" : "pin",action:pin)
                        }
                    }
                    if editable && !enteringPosition {
                        ToolbarItem(placement:.topBarLeading) {
                            Button(multiple ? String(localized: "结束多选") : String(localized: "多选页面"),systemImage:"checklist") {
                                multiple.toggle(); batchPosition = false; marked.removeAll()
                            }.disabled(library.working)
                        }
                    }
                    if multiple,!marked.isEmpty,let shareSelection {
                        ToolbarItem(placement:.topBarTrailing) {
                            Button("分享所选页",systemImage:"square.and.arrow.up") {
                                shareSelection(note.pages.map(\.id).filter(marked.contains))
                            }.disabled(library.working)
                        }
                    }
                    ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
                }
            }
        }
    }
    private func thumbnail(_ page:NotePage,number:Int,in note:Notebook,current:UUID?) -> some View {
        let highlighted = multiple ? marked.contains(page.id) : current == page.id
        return VStack(spacing:0) {
            Button {
                if enteringPosition,let current {
                    move(current,to:String(number),count:note.pages.count)
                } else if batchPosition {
                    let remaining = note.pages.filter { !marked.contains($0.id) }
                    if let slot = remaining.firstIndex(where:{ $0.id == page.id }) {
                        edit(.movePages(note.pages.map(\.id).filter(marked.contains),to:slot))
                    }
                } else if multiple {
                    if !marked.insert(page.id).inserted { marked.remove(page.id) }
                } else { select(page.id) }
            } label: {
                VStack(spacing:6) {
                    ThumbnailCell(page:page,url:note.hash(for:page).flatMap { library.store?.asset($0) },
                                  store:library.store,renderer:renderer,live:true)
                        .frame(maxWidth:.infinity).frame(height:118)
                }.padding(6).contentShape(Rectangle())
            }.buttonStyle(.plain)
             .disabled(batchPosition && highlighted || library.working)
             .accessibilityLabel(String(localized: "第 \(number) 页")).accessibilityIdentifier("thumbnail-page-\(number)")
             .accessibilityAddTraits(highlighted ? .isSelected : [])
            HStack(spacing:4) {
                if enteringPosition { Image(systemName:"arrow.down.to.line").accessibilityHidden(true) }
                else if page.id == initial { Image(systemName:"book").accessibilityHidden(true) }
                Text(String(localized: "第 \(number) 页"))
                    .font(.caption.monospacedDigit())
                if editable && !multiple && !enteringPosition {
                    Menu {
                        Button("插入页面",systemImage:"doc.badge.plus") { insert(page.id) }
                        Button("复制本页",systemImage:"plus.square.on.square") { edit(.duplicate(page.id)) }
                        Button("移动本页到…",systemImage:"arrow.left.and.right") { beginMove(page.id) }
                        Button("页面尺寸与边距",systemImage:"crop") { resizing = page }
                        Button("逆时针旋转本页",systemImage:"rotate.left") { edit(.rotatePage(page:page.id,clockwise:false)) }
                        Button("顺时针旋转本页",systemImage:"rotate.right") { edit(.rotatePage(page:page.id,clockwise:true)) }
                        Button("删除本页",systemImage:"trash",role:.destructive) { deletion = page.id }
                            .disabled(note.pages.count <= 1)
                    } label: {
                        Image(systemName:"ellipsis.circle").frame(width:44,height:44).contentShape(Rectangle())
                    }.disabled(library.working)
                     .accessibilityLabel(String(localized: "第 \(number) 页操作"))
                     .accessibilityIdentifier("page-actions-\(number)")
                }
            }.frame(minHeight:44)
        }
        .background(highlighted ? Color.accentColor.opacity(0.12) : .clear,in:RoundedRectangle(cornerRadius:8))
        .overlay { if highlighted || dropTarget == page.id { RoundedRectangle(cornerRadius:8).stroke(Color.accentColor,lineWidth:2).allowsHitTesting(false) } }
    }

    private func beginMove(_ id:UUID) {
        selected = id; destination = ""; enteringPosition = true
    }

    private func deleteTitle(in note:Notebook) -> String {
        guard let deletion, let index = note.pages.firstIndex(where:{ $0.id == deletion }) else { return "" }
        return String(localized: "删除第 \(index+1) 页及本页笔迹？")
    }

    private func pageTools(_ page:NotePage,number:Int,count:Int) -> some View {
        let target = Button { insert(page.id) } label: {
            Label("插入页面",systemImage:"doc.badge.plus")
                .font(.subheadline.weight(.semibold)).frame(minHeight:44).padding(.horizontal,8)
        }
        let actions = HStack(spacing:0) {
            EditorIcon(title:String(localized: "复制本页"),symbol:"plus.square.on.square") { edit(.duplicate(page.id)) }
            EditorIcon(title:String(localized: "移动本页到…"),symbol:"arrow.left.and.right") { beginMove(page.id) }.disabled(count <= 1)
            EditorIcon(title:String(localized: "页面尺寸与边距"),symbol:"crop") { resizing = page }
            EditorIcon(title:String(localized: "逆时针旋转本页"),symbol:"rotate.left") { edit(.rotatePage(page:page.id,clockwise:false)) }
            EditorIcon(title:String(localized: "顺时针旋转本页"),symbol:"rotate.right") { edit(.rotatePage(page:page.id,clockwise:true)) }
            EditorIcon(title:String(localized: "删除所选页"),symbol:"trash") { deletion = page.id }.disabled(count <= 1)
        }
        let heading = HStack(spacing:6) {
            Text(String(localized: "第 \(number) 页")).font(.subheadline.monospacedDigit()).padding(.leading,8)
            Divider().frame(height:20)
            target
        }
        return ViewThatFits(in:.horizontal) {
            HStack(spacing:0) { heading; actions }.fixedSize(horizontal:true,vertical:false)
            VStack(spacing:0) { heading; actions }
        }.buttonStyle(.plain).disabled(library.working)
            .padding(6).floatingNavigationChrome(in:RoundedRectangle(cornerRadius:18)).padding(.bottom,8)
    }

    private func batchBar(_ note:Notebook) -> some View {
        let ids = note.pages.map(\.id).filter(marked.contains)
        return HStack(spacing:2) {
            if batchPosition {
                Text("点一页移到它前面").font(.caption)
                EditorIcon(title:String(localized: "将所选页面移到末尾"),symbol:"arrow.right.to.line") {
                    edit(.movePages(ids,to:note.pages.count-ids.count))
                }
                EditorIcon(title:String(localized: "取消移动"),symbol:"xmark") { batchPosition = false }
            } else {
                Text(String(localized: "已选 \(ids.count) 页")).font(.caption.monospacedDigit())
                EditorIcon(title:String(localized: "移动所选页面"),symbol:"arrow.up.and.down.text.horizontal") {
                    batchPosition = true
                }.disabled(ids.isEmpty || ids.count == note.pages.count)
                EditorIcon(title:String(localized: "拆分为两本笔记"),symbol:"rectangle.split.2x1") {
                    composition = NotebookSplitDraft(note:note,pages:ids,folder:library.catalog.entries.first { $0.id == note.id }?.folder)
                }.disabled(ids.isEmpty || ids.count == note.pages.count)
                EditorIcon(title:String(localized: "移到另一本笔记"),symbol:"book.pages") { transferring = true }
                    .disabled(ids.isEmpty)
                EditorIcon(title:String(localized: "复制所选页面"),symbol:"plus.square.on.square") {
                    edit(.duplicatePages(ids))
                }.disabled(ids.isEmpty)
                EditorIcon(title:String(localized: "删除所选页面"),symbol:"trash") { batchDelete = true }
                    .disabled(ids.isEmpty || ids.count == note.pages.count)
            }
        }.padding(.horizontal,12).floatingNavigationChrome(in:Capsule()).padding(.bottom,8)
         .disabled(library.working)
         .sheet(item:$composition) { NotebookSplitForm(draft:$0).environmentObject(library) }
         .sheet(isPresented:$transferring) {
            PageTransferPicker(library:library,source:note,ids:ids) {
                transferring = false
                marked.removeAll()
                selected = nil
            }
         }
         .confirmationDialog(String(localized: "删除选中的 \(ids.count) 页及页内对象？"),isPresented:$batchDelete,titleVisibility:.visible) {
             Button(String(localized: "删除 \(ids.count) 页"),role:.destructive) { edit(.deletePages(ids)) }
         }
    }

    private func move(_ id:UUID,to text:String,count:Int) {
        guard let slot = Int(text),(1...count).contains(slot) else { return }
        enteringPosition = false
        edit(.move(id,to:slot-1))
    }

    private func edit(_ command:PageCommand) {
        Task {
            if await library.editPages(command),let note = library.active,note.pages.indices.contains(library.index) {
                switch command {
                case .delete, .deletePages: selected = note.pages[library.index].id
                case let .move(id,_): selected = id
                default: selected = note.pages[library.index].id
                }
                if multiple { batchPosition = false; marked.removeAll() }
            }
        }
    }
}

private struct PageTransferPicker: View {
    @ObservedObject var library:LibraryModel
    let source:Notebook
    let ids:[UUID]
    let done:()->Void
    @Environment(\.dismiss) private var dismiss
    @State private var target:Notebook?
    @State private var pageNumber = ""
    @State private var append = true
    @State private var query = ""
    private var entries:[LibraryEntry] {
        library.catalog.entries.filter { $0.id != source.id && !$0.trashed && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }
    private func folder(_ entry:LibraryEntry) -> String {
        var parts = [String](), id = entry.folder
        while let current = id, let row = library.catalog.folders.first(where:{ $0.id == current }) {
            parts.append(row.name); id = row.parent
        }
        return ([String(localized: "资料库")] + parts.reversed()).joined(separator:" / ")
    }
    var body:some View {
        NavigationStack {
            Group {
                if let target {
                    Form {
                        Section { Text(target.title); Text(String(localized: "移动 \(ids.count) 页")).foregroundStyle(.secondary) }
                        Picker("插入位置",selection:$append) {
                            Text("笔记末尾").tag(true)
                            Text("指定页之前").tag(false)
                        }.pickerStyle(.segmented)
                        if !append {
                            TextField(String(localized: "目标页码（1–\(target.pages.count)）"),text:$pageNumber).keyboardType(.numberPad)
                        }
                        Button("确认移动页面") {
                            let anchor = append ? nil : Int(pageNumber).flatMap { (1...target.pages.count).contains($0) ? target.pages[$0-1].id : nil }
                            guard append || anchor != nil else { return }
                            Task { if await library.editPages(.transferPages(ids,to:target.id,before:anchor)) { done() } }
                        }.disabled(!append && !(1...target.pages.count).contains(Int(pageNumber) ?? 0))
                    }
                } else {
                    List(entries) { item in
                        Button {
                            Task {
                                do { target = try await library.store?.notebook(item.id) }
                                catch { library.message = error.localizedDescription }
                            }
                        } label: {
                            VStack(alignment:.leading) { Text(item.title); Text(folder(item)).font(.caption).foregroundStyle(.secondary) }
                                .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                        }.accessibilityLabel(item.title)
                    }.searchable(text:$query,prompt:String(localized: "查找目标笔记本"))
                     .overlay { if entries.isEmpty { ContentUnavailableView("没有可选的目标笔记本",systemImage:"books.vertical") } }
                }
            }.navigationTitle("移到另一本笔记").disabled(library.working)
             .toolbar {
                 ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                 if target != nil { ToolbarItem(placement:.topBarTrailing) { Button("重新选择") { target = nil } } }
             }
        }
    }
}

struct PDFTemplateShelf: View {
    @ObservedObject var library: LibraryModel
    let store: NotebookStore
    let sourceURL: URL?
    let initialPage: Int
    let sourceTitle: String
    let insert: (PDFPaperTemplate) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items = [PDFPaperTemplate]()
    @State private var renderer = ThumbnailRenderer()
    @State private var importing = false
    @State private var prepared: PreparedPDF?
    @State private var selected = 0
    @State private var name = ""
    @State private var working = false
    @State private var failure: String?
    @State private var removing: PDFPaperTemplate?

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do { try await action() }
            catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
    }

    private func choose(_ url:URL,index:Int,title:String) {
        perform {
            let file = try await library.withPDFPasswords { try await ExternalSelection.prepare(url) }
            selected = file.pages.indices.contains(index) ? index : 0
            name = title
            prepared = file
        }
    }
    var body: some View {
        NavigationStack {
            List {
                Button("导入模板 PDF",systemImage:"doc.badge.plus") { importing = true }
                if let sourceURL {
                    Button("从当前 PDF 原件选页",systemImage:"doc.on.doc") {
                        choose(sourceURL,index:initialPage,title:sourceTitle)
                    }
                }
                ForEach(items) { item in
                    HStack {
                        Button {
                            perform { try await insert(item); dismiss() }
                        } label: {
                            HStack {
                                ThumbnailCell(page:item.page,url:store.asset(item.hash),store:nil,renderer:renderer)
                                    .frame(width:58,height:72)
                                Text(item.name)
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(String(localized: "插入模板 ")+item.name)
                        Button { removing = item } label: { Image(systemName:"trash").frame(width:44,height:44) }
                            .buttonStyle(.borderless).accessibilityLabel(String(localized: "移除模板 ")+item.name)
                    }
                }
            }.navigationTitle("我的 PDF 模板")
             .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
             .task { do { items = try await store.pdfTemplates() } catch { failure = error.localizedDescription } }
             .fileImporter(isPresented:$importing,allowedContentTypes:[.pdf]) { result in
                 do {
                     let url = try result.get()
                     choose(url,index:0,title:url.deletingPathExtension().lastPathComponent)
                 } catch { if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription } }
             }
             .confirmationDialog("从模板库移除？",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { item in
                 Button("移除模板",role:.destructive) { perform { try await store.removePDFTemplate(item.id); items = try await store.pdfTemplates() } }
             }
             .navigationDestination(isPresented:Binding(get:{ prepared != nil },set:{ if !$0 { prepared = nil } })) {
                 if let file = prepared {
                     ScrollView {
                         TextField("模板名称",text:$name).textFieldStyle(.roundedBorder).padding()
                         LazyVGrid(columns:[GridItem(.adaptive(minimum:120))]) {
                             ForEach(file.pages.indices,id:\.self) { i in
                                 Button {
                                     selected = i
                                 } label: {
                                     VStack {
                                         ThumbnailCell(page:file.pages[i],url:file.url,store:nil,renderer:renderer).frame(height:120)
                                         Text(String(localized: "第 \(i+1) 页"))
                                     }.padding(6).background(selected == i ? Color.accentColor.opacity(0.15) : .clear,in:RoundedRectangle(cornerRadius:8))
                                 }.accessibilityLabel(String(localized: "模板源页 \(i+1)")).accessibilityAddTraits(selected == i ? .isSelected : [])
                             }
                         }.padding(.horizontal)
                     }.navigationTitle("选择模板页")
                      .toolbar { ToolbarItem(placement:.confirmationAction) {
                          Button("保存模板") {
                              perform {
                                  _ = try await store.savePDFTemplate(named:name,file:file,index:selected)
                                  items = try await store.pdfTemplates()
                                  prepared = nil
                              }
                          }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                      } }
                 }
             }
        }.disabled(working).interactiveDismissDisabled(working)
         .alert("模板操作失败",isPresented:Binding(get:{ failure != nil },set:{ if !$0 { failure = nil } })) {
             Button("好") { failure = nil }
         } message: { Text(failure ?? "") }
    }
}

private struct PaperBoundaryPreview:View {
    enum Edge:String,CaseIterable {
        case left,right,top,bottom
        var name:String {
            switch self { case .left:String(localized: "左边距"); case .right:String(localized: "右边距"); case .top:String(localized: "上边距"); case .bottom:String(localized: "下边距") }
        }
        var horizontal:Bool { self == .left || self == .right }
        var sign:Double { self == .left || self == .top ? -1 : 1 }
    }
    let page:NotePage
    let source:URL?
    let store:NotebookStore?
    let renderer:ThumbnailRenderer
    let draft:PageBox?
    let adjustable:Bool
    let setMargin:(Edge,Double)->Void

    private struct DragStart {
        let edge:Edge
        let reference:CGRect
        let originalMargin:Double
    }
    @State private var start:DragStart?

    private func margin(_ edge:Edge,in box:CGRect,paper:CGRect) -> Double {
        switch edge {
        case .left: -box.minX
        case .right: box.maxX-paper.maxX
        case .top: -box.minY
        case .bottom: box.maxY-paper.maxY
        }
    }

    private func point(_ side:Edge,on rect:CGRect) -> CGPoint {
        switch side {
        case .left: CGPoint(x:rect.minX,y:rect.midY)
        case .right: CGPoint(x:rect.maxX,y:rect.midY)
        case .top: CGPoint(x:rect.midX,y:rect.minY)
        case .bottom: CGPoint(x:rect.midX,y:rect.maxY)
        }
    }

    private func adjust(_ edge:Edge,by delta:Double,from initial:Double,in box:CGRect,paper:CGRect) {
        let other:Edge = switch edge { case .left:.right; case .right:.left; case .top:.bottom; case .bottom:.top }
        let length = edge.horizontal ? paper.width : paper.height
        let fixed = length+margin(other,in:box,paper:paper)
        setMargin(edge,min(max(14400,length)-fixed,max(1-fixed,initial+delta)))
    }

    var body:some View {
        GeometryReader { geo in
            let paper = CGRect(x:0,y:0,width:page.mapping.width,height:page.mapping.height)
            let box = draft.flatMap { p in
                (try? page.resized(to:p)) == nil ? nil : CGRect(x:p.x,y:p.y,width:p.width,height:p.height)
            } ?? paper
            let reference = start?.reference ?? paper.union(box)
            let scale = max(0.0001,min((geo.size.width-56)/reference.width,(geo.size.height-56)/reference.height))
            let transform = CGAffineTransform(a:scale,b:0,c:0,d:scale,
                tx:geo.size.width/2-reference.midX*scale,ty:geo.size.height/2-reference.midY*scale)
            let old = paper.applying(transform), next = box.applying(transform)
            ZStack(alignment:.topLeading) {
                Color(uiColor:.secondarySystemFill)
                Rectangle().fill(.white).frame(width:next.width,height:next.height).position(x:next.midX,y:next.midY)
                ThumbnailCell(page:page,url:source,store:store,renderer:renderer)
                    .frame(width:old.width,height:old.height).position(x:old.midX,y:old.midY)
                    .allowsHitTesting(false).accessibilityHidden(true)
                Path { path in
                    path.addRect(old)
                    let kept = old.intersection(next)
                    if !kept.isNull { path.addRect(kept) }
                }.fill(.black.opacity(0.5),style:FillStyle(eoFill:true))
                  .allowsHitTesting(false)
                Rectangle().strokeBorder(Color.accentColor,lineWidth:2)
                    .frame(width:next.width,height:next.height).position(x:next.midX,y:next.midY).allowsHitTesting(false)
                if adjustable {
                    ForEach(Edge.allCases,id:\.self) { edge in
                        let value = margin(edge,in:box,paper:paper)
                        Capsule().fill(Color.accentColor)
                            .frame(width:edge.horizontal ? 7 : 28,height:edge.horizontal ? 28 : 7)
                            .frame(width:44,height:44).contentShape(Rectangle())
                            .highPriorityGesture(DragGesture(minimumDistance:1,coordinateSpace:.named("paper-bounds"))
                                .onChanged { drag in
                                    if start == nil { start = DragStart(edge:edge,reference:reference,originalMargin:value) }
                                    guard let start,start.edge == edge else { return }
                                    let translation = edge.horizontal ? drag.translation.width : drag.translation.height
                                    adjust(edge,by:edge.sign*translation/scale,from:start.originalMargin,in:box,paper:paper)
                                }.onEnded { _ in start = nil })
                            .accessibilityElement(children:.ignore).accessibilityLabel(String(localized: "拖动")+edge.name)
                            .accessibilityValue(value.formatted()+" pt")
                            .accessibilityAdjustableAction { direction in
                                switch direction {
                                case .increment: adjust(edge,by:1,from:value,in:box,paper:paper)
                                case .decrement: adjust(edge,by:-1,from:value,in:box,paper:paper)
                                @unknown default: break
                                }
                            }
                            .position(point(edge,on:next))
                    }
                }
            }.coordinateSpace(name:"paper-bounds").clipShape(RoundedRectangle(cornerRadius:8))
        }.frame(height:226)
    }
}

private struct PageSizeForm: View {
    let page: NotePage
    let source:URL?
    let store:NotebookStore?
    let renderer:ThumbnailRenderer
    let apply: (PageBox) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var margins = true
    @State private var width: String
    @State private var height: String
    @State private var left = ""
    @State private var right = ""
    @State private var top = ""
    @State private var bottom = ""

    init(page: NotePage,source:URL?,store:NotebookStore?,renderer:ThumbnailRenderer,apply: @escaping (PageBox) -> Void) {
        self.page = page; self.source = source; self.store = store; self.renderer = renderer
        self.apply = apply
        _width = State(initialValue:page.mapping.width.formatted(.number.grouping(.never).precision(.fractionLength(0...8))))
        _height = State(initialValue:page.mapping.height.formatted(.number.grouping(.never).precision(.fractionLength(0...8))))
    }

    private var proposed: PageBox? {
        func number(_ value: String) -> Double? {
            try? Double(value,format:.number.grouping(.never),lenient:false)
        }
        if margins {
            func inset(_ text: String) -> Double? { text.isEmpty ? 0 : number(text) }
            guard let l = inset(left),let r = inset(right),let t = inset(top),let b = inset(bottom) else { return nil }
            return PageBox(x:-l,y:-t,width:page.mapping.width+l+r,height:page.mapping.height+t+b)
        }
        guard let w = number(width),let h = number(height) else { return nil }
        return PageBox(width:w,height:h)
    }

    private func field(_ name: String,_ value: Binding<String>) -> some View {
        HStack {
            Text(name).accessibilityHidden(true)
            TextField(name,text:value,prompt:Text(margins ? "0" : name)).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                .frame(minHeight:44).accessibilityLabel(name).accessibilityIdentifier(name)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                PaperBoundaryPreview(page:page,source:source,store:store,renderer:renderer,draft:proposed,adjustable:margins) { edge,value in
                    let text = value.formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
                    switch edge { case .left: left = text; case .right: right = text; case .top: top = text; case .bottom: bottom = text }
                }.listRowInsets(EdgeInsets(top:6,leading:6,bottom:6,trailing:6))
                Picker("调整方式",selection:$margins) {
                    Text("书写边距").tag(true)
                    Text("页面尺寸").tag(false)
                }.pickerStyle(.segmented)
                if margins {
                    Section {
                        field(String(localized: "左边距"), $left)
                        field(String(localized: "右边距"), $right)
                        field(String(localized: "上边距"), $top)
                        field(String(localized: "下边距"), $bottom)
                    } footer: { Text("以 PDF 点增加各边留白。负值裁切可见纸面，保留范围外的对象。") }
                } else {
                    Section {
                        field(String(localized: "宽度"), $width)
                        field(String(localized: "高度"), $height)
                    } footer: { Text("以左上角为基准调整纸面大小，单位为 PDF 点。") }
                }
                if let proposed, (try? page.resized(to:proposed)) != nil {
                    LabeledContent("调整后尺寸",value:"\(proposed.width.formatted()) × \(proposed.height.formatted()) pt")
                } else {
                    Text("请输入有效的页面尺寸").foregroundStyle(.red)
                }
            }
            .navigationTitle("页面尺寸与边距")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用") { if let proposed { apply(proposed) } }
                        .disabled(proposed.flatMap { try? page.resized(to:$0) }?.mapping == nil ||
                                  proposed == PageBox(width:page.mapping.width,height:page.mapping.height))
                }
            }
        }
    }
}
