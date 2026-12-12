import EditorKit
import SwiftUI
import DocumentCore
import InkGeometry

/// Only independent floating actions get their own glass. Buttons sharing
/// a toolbar or popover use its surface and keep their original hit regions.
extension View {
    @ViewBuilder func notebookAction(prominent:Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else if prominent { buttonStyle(.borderedProminent) }
        else { buttonStyle(.bordered) }
    }

    @ViewBuilder func notebookGlassCluster(spacing:CGFloat = 5) -> some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing:spacing) { self }
        } else { self }
    }

    /// A single mark on the shared surface keeps the button's hit area fixed.
    func toolSelection(_ selected:Bool,ink:Color = Color(uiColor:.label),thickness:CGFloat = 3) -> some View {
        overlay(alignment:.bottom) {
            if selected {
                Capsule().fill(ink).frame(width:18,height:thickness)
                    .padding(.bottom,3).allowsHitTesting(false)
            }
        }
    }

    /// Badges over arbitrary document content need an opaque backing.
    func documentBadge<S:Shape>(in shape:S) -> some View {
        foregroundStyle(Color(uiColor:.systemBackground))
            .background(Color(uiColor:.label),in:shape)
    }
}

struct EditorGlassGroup<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: Content
    var body: some View {
        // The document can remain white under dark-mode white glyphs.
        content.padding(4).floatingNavigationChrome(in:Capsule(),
            tint:scheme == .dark ? .black.opacity(0.42) : nil)
    }
}

/// The grip stays in screen points while the selected objects use page coordinates.
struct LassoResizeGrip:View {
    let box:CGRect
    let available:CGSize
    let preview:(CGFloat) -> CGFloat?
    let finishPreview:() -> Void
    let commit:(CGFloat) -> Void
    @State private var factor:CGFloat = 1
    @State private var showSizes = false
    @GestureState private var touching = false

    private var center:CGPoint { CGPoint(x:box.midX,y:box.midY) }
    private func handle(_ scale:CGFloat) -> CGPoint {
        let right = center.x+box.width/2*scale+8
        let bottom = center.y+box.height/2*scale+8
        return CGPoint(x:min(available.width-22,max(22,right)),y:min(available.height-22,max(22,bottom)))
    }
    private func scale(for delta:CGSize) -> CGFloat {
        // Project the drag on the diagonal, preserving aspect ratio even on very narrow strokes.
        let x = box.width/2, y = box.height/2
        return 1+(x*delta.width+y*delta.height)/max(1,x*x+y*y)
    }
    var body:some View {
        let point = handle(factor)
        Image(systemName:"arrow.up.left.and.arrow.down.right")
            .font(.system(size:12,weight:.bold))
            .frame(width:23,height:23).documentBadge(in:Circle())
            .overlay { Circle().strokeBorder(Color(uiColor:.systemBackground),lineWidth:1.5) }
            .frame(width:44,height:44).contentShape(Rectangle())
            .accessibilityLabel("等比缩放").accessibilityIdentifier("lasso-resize-grip")
            .accessibilityHint("拖动缩放，轻点选择精确比例").accessibilityAddTraits(.isButton)
            .accessibilityAction { showSizes = true }
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
                .updating($touching) { _,active,_ in active = true }
                .onChanged { event in
                    guard hypot(event.translation.width,event.translation.height)>3 else { return }
                    factor = preview(scale(for:event.translation)) ?? 1
                }.onEnded { event in
                    let distance = hypot(event.translation.width,event.translation.height)
                    let final = distance > 3 ? preview(scale(for:event.translation)) : nil
                    finishPreview(); factor = 1
                    if let final,abs(final-1)>0.0001 { commit(final) }
                    else if distance <= 3 { showSizes = true }
                })
            .onChange(of:touching) { _,active in if !active { finishPreview(); factor = 1 } }
            .onDisappear { finishPreview() }
            .popover(isPresented:$showSizes) {
                HStack(spacing:4) {
                    ForEach([50,75,125,150,200],id:\.self) { percent in
                        Button { showSizes = false; commit(CGFloat(percent)/100) } label: {
                            ScalePresetLabel(percent:percent)
                        }
                    }
                }.buttonStyle(.plain).padding(6).presentationCompactAdaptation(.popover)
            }
            .position(point)
    }
}

struct ScalePresetLabel: View {
    let percent:Int
    var body:some View {
        Text(String(percent)+"%").monospacedDigit()
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
    }
}

struct SelectionActionLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration).labelStyle(.iconOnly)
            .frame(width:44,height:44)
            .contentShape(Rectangle())
    }
}

struct EditorGlyph: View {
    let symbol: String
    var selected = false
    var body: some View {
        Image(systemName:symbol)
            .font(.system(size:19,weight:selected ? .semibold : .regular))
            .frame(width:44,height:44)
            .foregroundStyle(.primary)
            .toolSelection(selected)
            .contentShape(Rectangle())
    }
}

struct EditorIcon: View {
    let title: String
    let symbol: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action:action) { EditorGlyph(symbol:symbol,selected:selected) }
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityValue(selected ? String(localized: "已选") : String(localized: "未选"))
            .help(title)
    }
}

/// Only the islands participate in hit testing. The canvas keeps its original
/// identity when window size, handedness or the visibility of the controls changes.
struct EditorIslands<Navigation: View, Tools: View, Commands: View>: View {
    let width: CGFloat
    let leftHanded: Bool
    let editing: Bool
    @ViewBuilder let navigation: Navigation
    @ViewBuilder let tools: Tools
    @ViewBuilder let commands: Commands

    @ViewBuilder private var islands: some View {
        if width >= 1000 {
            HStack(spacing:8) {
                if leftHanded && editing { tools; Spacer(minLength:0) }
                navigation
                if !leftHanded && editing { Spacer(minLength:0); tools }
                Spacer(minLength:0)
                commands
            }
        } else {
            VStack(alignment:leftHanded ? .leading : .trailing,spacing:8) {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:6) { navigation; Spacer(minLength:0); commands }
                    VStack(alignment:leftHanded ? .leading : .trailing,spacing:4) { navigation; commands }
                }
                if editing { tools }
            }
        }
    }

    var body: some View {
        islands.notebookGlassCluster()
    }
}

struct InkColorSwatch: View {
    let color:InkColor
    let selected:Bool
    var mixed = false

    var body:some View {
        Circle().fill(Color(cgColor:color.fillColor)).frame(width:28,height:28)
            .overlay { Circle().strokeBorder(.primary.opacity(0.16),lineWidth:0.75) }
            .overlay {
                if selected {
                    Image(systemName:mixed ? "minus" : "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(color == .yellow ? .black : .white)
                        .accessibilityHidden(true)
                }
            }
            .frame(width:44,height:44).contentShape(Rectangle())
    }
}

/// The toolbar and the pen chooser draw the same nib at the same scale.
struct WritingNibGlyph: View {
    let kind: BrushKind?
    let selected: Bool
    let ink: Color
    let width: Double?

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 32, y: size.height / 32)
            let outline = GraphicsContext.Shading.color(.primary)
            let enamel = GraphicsContext.Shading.color(ink)
            func path(_ points: [CGPoint], closed: Bool = false) -> Path {
                Path { line in
                    line.addLines(points)
                    if closed { line.closeSubpath() }
                }
            }
            func draw(_ points: [CGPoint], closed: Bool = false) {
                context.stroke(path(points, closed: closed), with: outline,
                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
            func cap(_ rect: CGRect) {
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: enamel)
            }
            switch kind {
            case nil:
                draw([CGPoint(x:12,y:3), CGPoint(x:20,y:3), CGPoint(x:20,y:18),
                      CGPoint(x:17,y:24), CGPoint(x:15,y:24), CGPoint(x:12,y:18)], closed:true)
                cap(CGRect(x:12,y:6,width:8,height:4))
                draw([CGPoint(x:15,y:25), CGPoint(x:15,y:29)])
                draw([CGPoint(x:12,y:17), CGPoint(x:20,y:17)])
            case .ballpoint:
                context.translateBy(x:16,y:16)
                context.rotate(by:.degrees(28))
                context.translateBy(x:-16,y:-16)
                draw([CGPoint(x:13,y:3), CGPoint(x:20,y:3), CGPoint(x:20,y:19),
                      CGPoint(x:16.5,y:26), CGPoint(x:13,y:19)], closed:true)
                draw([CGPoint(x:20,y:5), CGPoint(x:23,y:5), CGPoint(x:23,y:13)])
                cap(CGRect(x:13,y:15,width:7,height:4))
                context.fill(Path(ellipseIn:CGRect(x:15,y:26,width:3,height:3)),with:outline)
            case .fountain:
                cap(CGRect(x:10,y:2,width:12,height:6))
                draw([CGPoint(x:11,y:8), CGPoint(x:9,y:12), CGPoint(x:6,y:16),
                      CGPoint(x:16,y:30), CGPoint(x:26,y:16), CGPoint(x:23,y:12),
                      CGPoint(x:21,y:8)], closed:true)
                draw([CGPoint(x:16,y:18), CGPoint(x:16,y:29)])
                context.fill(Path(ellipseIn:CGRect(x:14,y:14,width:4,height:4)),with:outline)
            case .pencil:
                context.translateBy(x:16,y:16)
                context.rotate(by:.degrees(20))
                context.translateBy(x:-16,y:-16)
                draw([CGPoint(x:12,y:3),CGPoint(x:20,y:3),CGPoint(x:20,y:20),
                      CGPoint(x:16,y:29),CGPoint(x:12,y:20)],closed:true)
                cap(CGRect(x:12,y:4,width:8,height:4))
                draw([CGPoint(x:15,y:9),CGPoint(x:15,y:19)])
                draw([CGPoint(x:12,y:20),CGPoint(x:16,y:18),CGPoint(x:20,y:20)])
                context.fill(path([CGPoint(x:14.4,y:25),CGPoint(x:17.6,y:25),CGPoint(x:16,y:29)],closed:true),with:enamel)
            case .brushPen:
                draw([CGPoint(x:14,y:2),CGPoint(x:18,y:2),CGPoint(x:19,y:14),
                      CGPoint(x:13,y:14)],closed:true)
                cap(CGRect(x:12,y:12,width:8,height:4))
                let hair = Path { line in
                    line.move(to:CGPoint(x:13,y:16))
                    line.addQuadCurve(to:CGPoint(x:10,y:25),control:CGPoint(x:9,y:20))
                    line.addQuadCurve(to:CGPoint(x:9,y:30),control:CGPoint(x:11,y:28))
                    line.addQuadCurve(to:CGPoint(x:20,y:16),control:CGPoint(x:23,y:26))
                    line.closeSubpath()
                }
                context.fill(hair,with:enamel)
                context.stroke(hair,with:outline,lineWidth:1.3)
            case .highlighter:
                draw([CGPoint(x:9,y:3), CGPoint(x:23,y:3), CGPoint(x:23,y:18),
                      CGPoint(x:20,y:21), CGPoint(x:12,y:21), CGPoint(x:9,y:18)], closed:true)
                cap(CGRect(x:9,y:12,width:14,height:4))
                let edge = path([CGPoint(x:12,y:21), CGPoint(x:20,y:21),
                                 CGPoint(x:20,y:26), CGPoint(x:12,y:30)], closed:true)
                context.fill(edge,with:enamel)
                context.stroke(edge,with:outline,lineWidth:1.4)
            }
        }
        .frame(width:28,height:28)
        .offset(y:selected ? -3 : 0)
        .frame(width:44,height:44)
        .toolSelection(selected,ink:ink,thickness:min(4.5,2.5+(width ?? 2)*0.2))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

struct EdgePageDock<Controls: View>: View {
    @Environment(\.reducedWorkspaceWindow) private var reducedWindow
    let onRight: Bool
    let availableWidth:CGFloat
    let translation:CGFloat
    let availableHeight: CGFloat
    let axis: ReaderScrollAxis
    @ViewBuilder let controls: Controls
    @State private var barWidth:CGFloat = 0
    @ScaledMetric(relativeTo:.subheadline) private var controlSize: CGFloat = 44

    var body: some View {
        let inset:CGFloat = reducedWindow && axis == .horizontal ? 44 : 4
        let travel = max(0,availableWidth-barWidth-2*inset)
        EditorGlassGroup {
            let vertical = axis == .vertical
            Group {
                if vertical {
                    ViewThatFits(in:.vertical) {
                        controls.fixedSize(horizontal:false,vertical:true)
                        ScrollView(.vertical) { controls }.scrollIndicators(.hidden)
                    }
                } else {
                    ViewThatFits(in:.horizontal) {
                        controls.fixedSize()
                        ScrollView(.horizontal) { controls }.scrollIndicators(.hidden)
                    }
                }
            }.frame(width:vertical ? controlSize : nil,height:vertical ? nil : controlSize)
        }
        .fixedSize(horizontal:axis == .vertical,vertical:axis == .horizontal)
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        .offset(x:onRight ? max(-travel,min(0,translation)) : min(travel,max(0,translation)))
        .frame(maxHeight:availableHeight,alignment:.bottom)
        // Keep the closest button outside the system corner while retaining edge alignment.
        .padding(.horizontal,inset)
        .padding(.bottom,reducedWindow && axis == .vertical ? 44 : 4)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:onRight ? .bottomTrailing : .bottomLeading)
    }
}

struct ReaderViewControls {
    let axis: Binding<ReaderScrollAxis>
    let singlePage: Binding<Bool>
    let spread:Binding<PageSpread>
    let nightPaper: Binding<Bool>?
    let horizontal: Binding<PageAxisAlignment>
    let vertical: Binding<PageAxisAlignment>
    let search,openTab,closeTab,undo,redo: ()->Void
    let pageLayers:(()->Void)?
    let selectRegion:(()->Void)?
    let fitWidth,fitHeight,fitPage: () -> Void
    let focus:Binding<Bool>
    let reading:Binding<Bool>?
    let pageDockRight: Binding<Bool>
    let leftHanded: Binding<Bool>
    let canSearch,canUndo,canRedo: Bool
}

private struct ReaderViewControlsKey: FocusedValueKey {
    typealias Value = ReaderViewControls
}

extension FocusedValues {
    var readerViewControls: ReaderViewControls? {
        get { self[ReaderViewControlsKey.self] }
        set { self[ReaderViewControlsKey.self] = newValue }
    }
}

struct ReaderViewCommands: Commands {
    @FocusedValue(\.readerViewControls) private var controls

    var body: some Commands {
        CommandGroup(after:.toolbar) {
            if let controls {
                ReaderViewOptions(controls:controls)
                Divider()
                Button("在当前文档中查找",action:controls.search).keyboardShortcut("f").disabled(!controls.canSearch)
                Button("打开另一个标签页",action:controls.openTab).keyboardShortcut("t")
                Button("关闭当前标签页",action:controls.closeTab)
                Button("撤销上一步编辑",action:controls.undo).keyboardShortcut("z").disabled(!controls.canUndo)
                Button("重做上一步编辑",action:controls.redo).keyboardShortcut("z",modifiers:[.command,.shift]).disabled(!controls.canRedo)
            }
        }
    }
}

struct ReaderViewOptions: View {
    let controls: ReaderViewControls
    var body: some View {
        Button("适合页宽",action:controls.fitWidth)
        Button("适合页高",action:controls.fitHeight)
        Button("显示整页",action:controls.fitPage)
        if let select = controls.selectRegion { Button("框选阅读区域",action:select).keyboardShortcut("r",modifiers:[.command,.option]) }
        if let layers = controls.pageLayers { Button("本页图层",action:layers) }
        Toggle("全屏书写",isOn:controls.focus)
        if let reading = controls.reading { Toggle("只读模式",isOn:reading) }
        if let paper = controls.nightPaper { Toggle("夜间纸色",isOn:paper) }
        Toggle("左手书写",isOn:controls.leftHanded)
        Menu("页面工具栏") {
            Picker("停靠位置",selection:controls.pageDockRight) {
                Text("停靠左侧").tag(false)
                Text("停靠右侧").tag(true)
            }.pickerStyle(.inline)
        }
        Divider()
        Picker("阅读方式",selection:controls.singlePage) {
            Text("连续滚动").tag(false)
            Text("分页阅读").tag(true)
        }.pickerStyle(.inline)
        Menu("滚动方向") {
            Picker("滚动方向",selection:controls.axis) {
                Text("垂直滚动").tag(ReaderScrollAxis.vertical)
                Text("水平滚动").tag(ReaderScrollAxis.horizontal)
            }.pickerStyle(.inline)
        }
        if controls.singlePage.wrappedValue {
            Section("分页设置") {
                Menu("页布局") {
                    Picker("页布局",selection:controls.spread) {
                        ForEach(PageSpread.allCases,id:\.self) { Text($0.title).tag($0) }
                    }
                }
                Menu("水平对齐") {
                    Picker("水平对齐",selection:controls.horizontal) {
                        Text("左对齐").tag(PageAxisAlignment.start)
                        Text("水平居中").tag(PageAxisAlignment.center)
                        Text("右对齐").tag(PageAxisAlignment.end)
                    }.pickerStyle(.inline)
                }
                Menu("垂直对齐") {
                    Picker("垂直对齐",selection:controls.vertical) {
                        Text("上对齐").tag(PageAxisAlignment.start)
                        Text("垂直居中").tag(PageAxisAlignment.center)
                        Text("下对齐").tag(PageAxisAlignment.end)
                    }.pickerStyle(.inline)
                }
            }
        }
    }
}

/// Content panels have a legible, opaque reading surface. Glass is confined to their chrome.
extension View {
    func navigationPanelSurface(radius:CGFloat = 24) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        return background(Color(uiColor:.systemBackground))
            .clipShape(shape)
            .overlay { shape.strokeBorder(.secondary.opacity(0.18),lineWidth:0.5).allowsHitTesting(false) }
    }

    @ViewBuilder func floatingNavigationChrome<S:Shape>(in shape:S,interactive:Bool = false,tint:Color? = nil) -> some View {
        if #available(iOS 26,*) {
            let glass = Glass.regular.tint(tint)
            glassEffect(interactive ? glass.interactive() : glass,in:shape)
        } else {
            background(.regularMaterial,in:shape)
                .overlay { shape.stroke(.primary.opacity(0.1),lineWidth:0.5).allowsHitTesting(false) }
        }
    }
}

private struct GripArtwork:UIViewRepresentable {
    let engaged:Bool
    func makeUIView(context:Context) -> ScrollGripPill { ScrollGripPill() }
    func updateUIView(_ view:ScrollGripPill,context:Context) { view.engaged = engaged }
}

struct PanelScrollMetrics:Equatable {
    let offset,range,viewport:CGFloat
    var fraction:CGFloat { range > 0 ? min(1,max(0,offset/range)) : 0 }
}

@MainActor @Observable final class PanelScrollState {
    var metrics = PanelScrollMetrics(offset:0,range:0,viewport:0)
}

/// Only the handle reads the live offset. Scrolling never invalidates the panel's rows.
struct PanelScrollGrip:View {
    let state:PanelScrollState
    let horizontal:Bool
    let identifier:String
    let label:String
    let seek:(CGFloat)->Void
    @State private var dragStart:CGFloat?
    @GestureState private var touching = false

    var body:some View {
        GeometryReader { bounds in
            let m = state.metrics
            let length = horizontal ? bounds.size.width : bounds.size.height
            if m.range > 1, length >= 64 {
                let travel = length-64
                GripArtwork(engaged:touching)
                    .frame(width:horizontal ? ScrollGripPill.length : ScrollGripPill.thickness,
                           height:horizontal ? ScrollGripPill.thickness : ScrollGripPill.length)
                    .frame(width:horizontal ? 64 : 44,height:horizontal ? 44 : 64,
                           alignment:horizontal ? .bottom : .trailing)
                    .padding(horizontal ? .bottom : .trailing,4)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
                        .updating($touching) { _,value,_ in value = true }
                        .onChanged { value in
                            let start = dragStart ?? m.fraction
                            dragStart = start
                            let delta = horizontal ? value.translation.width : value.translation.height
                            if travel > 0 { seek(min(1,max(0,start+delta/travel))) }
                        }.onEnded { _ in dragStart = nil })
                    .onChange(of:touching) { _,down in if !down { dragStart = nil } }
                    .accessibilityElement(children:.ignore)
                    .accessibilityIdentifier(identifier).accessibilityLabel(label)
                    .accessibilityValue("\(Int((m.fraction*100).rounded()))%")
                    .accessibilityAdjustableAction { direction in
                        seek(min(1,max(0,m.fraction+(direction == .increment ? 1 : -1)*m.viewport/m.range)))
                    }
                    .position(x:horizontal ? 32+travel*m.fraction : bounds.size.width-24,
                              y:horizontal ? bounds.size.height-24 : 32+travel*m.fraction)
            }
        }
    }
}

struct PanelScrollView<Content:View>:View {
    let horizontal:Bool
    let identifier:String
    let label:String
    @Binding var position:ScrollPosition
    @ViewBuilder let content:()->Content
    @State private var handle = PanelScrollState()

    var body:some View {
        ScrollView(horizontal ? .horizontal : .vertical) { content() }
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for:PanelScrollMetrics.self) { g in
                let i = g.contentInsets
                let offset = horizontal ? g.contentOffset.x+i.leading : g.contentOffset.y+i.top
                let extent = horizontal ? g.contentSize.width+i.leading+i.trailing : g.contentSize.height+i.top+i.bottom
                let viewport = horizontal ? g.containerSize.width : g.containerSize.height
                return PanelScrollMetrics(offset:offset,range:max(0,extent-viewport),viewport:viewport)
            } action: { _,new in handle.metrics = new }
            .overlay {
                PanelScrollGrip(state:handle,horizontal:horizontal,identifier:identifier,label:label) { fraction in
                    let offset = fraction*handle.metrics.range
                    if horizontal { position.scrollTo(x:offset) } else { position.scrollTo(y:offset) }
                }
            }
    }
}
