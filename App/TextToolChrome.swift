import SwiftUI
import UIKit
import DocumentCore
import EditorKit

/// The text tool's single format entry. It stays in the top chrome whenever Aa
/// is active: with no open box it edits the style new boxes will inherit, and
/// while a box is open the same controls act on the selection or insertion
/// point. Object moves, widths and the system object menu live on the box.
struct TextToolBar: View {
    let state: InlineTextState?
    let defaults: InlineTextDefaults
    let allowCopy: Bool
    let apply: (InlineTextAction) -> Void
    let changeDefaults: (InlineTextDefaults) -> Void
    let chromePresented: (Bool) -> Void
    let resumeEditing: () -> Void
    let done: () -> Void

    @State private var fontSheet = false
    @State private var colorSheet = false
    @State private var colorPalette = false
    @State private var sizePopover = false
    @State private var customColor = UIColor.black

    private var editing: Bool { state != nil }
    private var fontName: String? {
        if let state { return state.fontName }
        return defaults.fontName
    }
    private var pointSize: Double? {
        if let state { return state.pointSize }
        return defaults.pointSize
    }
    private var rgba: UInt32? {
        if let state { return state.rgba }
        return defaults.rgba ?? packedRGBA(InkColor.graphite.fillColor)
    }
    private var scope: String {
        guard let state else { return String(localized: "新文字") }
        return state.selectedCharacters == 0 ? String(localized: "随后输入") : String(localized: "已选 \(state.selectedCharacters) 字")
    }
    private var fontLabel: String { textFontLabel(fontName) }
    private var sizeLabel: String { pointSize.map { String(Int($0.rounded())) } ?? "—" }
    private var colorLabel: String { textColorLabel(rgba) }

    private var fontButton: some View {
        Button { chromePresented(true); fontSheet = true } label: {
            HStack(spacing:5) {
                Text(fontLabel).font(.subheadline.weight(.medium)).lineLimit(1)
                    .frame(maxWidth:150,alignment:.leading)
                Image(systemName:"chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal,12).frame(minHeight:44).contentShape(Rectangle())
        }
        .accessibilityLabel("文字字体")
        .accessibilityValue(fontLabel)
        .accessibilityIdentifier("text-tool-font")
        .sheet(isPresented:$fontSheet,onDismiss:finishPicker) {
            SystemFontPicker(selected:fontName) { name in
                fontSheet = false
                guard let name else { return }
                changeDefaults(InlineTextDefaults(fontName:name,pointSize:defaults.pointSize,rgba:defaults.rgba))
                if editing { apply(.font(name)) }
            } cancel: {
                fontSheet = false
            }
        }
        .onChange(of:fontSheet) { _, presented in chromePresented(presented) }
    }

    private var sizeButton: some View {
        Button { sizePopover = true } label: {
            HStack(spacing:2) {
                Text(sizeLabel).font(.subheadline.weight(.semibold).monospacedDigit())
                Image(systemName:"chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal,8).frame(minWidth:64).frame(minHeight:44).contentShape(Rectangle())
        }
        .accessibilityLabel("文字字号")
        .accessibilityValue(sizeLabel + " pt")
        .accessibilityIdentifier("text-tool-size")
        .popover(isPresented:$sizePopover,arrowEdge:.top) {
            TextSizePanel(initial:pointSize ?? 18,
                          apply:{ value in
                              setDefaults(size:value)
                              if editing { apply(.size(value)) }
                          },
                          dismiss:{ sizePopover = false })
            .presentationCompactAdaptation(.popover)
        }
    }

    @ViewBuilder private var colorSwatch: some View {
        if editing, state?.rgba == nil {
            Circle().fill(AngularGradient(colors:[.red,.orange,.yellow,.green,.blue,.purple,.red],center:.center))
                .frame(width:22,height:22)
                .overlay { Circle().strokeBorder(.primary.opacity(0.22),lineWidth:0.8) }
        } else {
            Circle().fill(textColor(rgba)).frame(width:22,height:22)
                .overlay { Circle().strokeBorder(.primary.opacity(0.22),lineWidth:0.8) }
        }
    }
    private var colorButton: some View {
        Button { colorPalette = true } label: {
            colorSwatch.frame(width:44,height:44).contentShape(Rectangle())
        }
        .accessibilityLabel("文字颜色")
        .accessibilityValue(colorLabel)
        .accessibilityIdentifier("text-tool-color")
        .popover(isPresented:$colorPalette,arrowEdge:.top) {
            ColorPalettePanel(current:rgba,choose:{ color in
                let value = packedRGBA(UIColor(cgColor:color.fillColor))
                setDefaults(rgba:value)
                if editing { apply(.color(color)) }
                colorPalette = false
            },custom:{
                colorPalette = false
                customColor = textUIColor(rgba)
                chromePresented(true)
                DispatchQueue.main.async { colorSheet = true }
            }).presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented:$colorSheet,onDismiss:finishPicker) {
            SystemColorPicker(title:String(localized:"文字颜色"),initial:customColor) { color in
                let value = packedRGBA(color)
                customColor = color
                setDefaults(rgba:value)
                if editing { apply(.rgba(value)) }
            } finish: { _ in
                colorSheet = false
            }
        }
        .onChange(of:colorSheet) { _, presented in chromePresented(presented) }
    }

    private var formatMenu: some View {
        Menu {
            Button("全选文字") { apply(.selectAll) }
            Button("复制文字") { apply(.copyText) }.disabled(!allowCopy)
            Button("粘贴文字") { apply(.pasteText) }
            Divider()
            Button("更多格式…",systemImage:"textformat") { apply(.systemFormat) }
        } label: {
            Text(verbatim:"Aa").font(.body.weight(.medium))
                .frame(width:44,height:44).contentShape(Rectangle())
        }
        .accessibilityLabel("文字格式").accessibilityValue(scope)
    }

    private func setDefaults(size:Double) {
        changeDefaults(InlineTextDefaults(fontName:defaults.fontName,pointSize:size,rgba:defaults.rgba))
    }
    private func setDefaults(rgba:UInt32) {
        changeDefaults(InlineTextDefaults(fontName:defaults.fontName,pointSize:defaults.pointSize,rgba:rgba))
    }
    private func finishPicker() {
        chromePresented(false)
        resumeEditing()
    }

    var body: some View {
        VStack(spacing:2) {
            HStack(spacing:1) {
                fontButton
                Divider().frame(height:20)
                sizeButton
                Divider().frame(height:20)
                colorButton
                if editing {
                    Divider().frame(height:20)
                    formatMenu
                    Button(action:done) {
                        Image(systemName:"checkmark").font(.body.weight(.semibold)).frame(width:44,height:44)
                    }
                    .accessibilityLabel("完成文字框")
                }
            }
            .font(.body).buttonStyle(.borderless).tint(.primary)
        }
        .fixedSize(horizontal:false,vertical:true)
    }
}

private struct TextSizePanel: View {
    let initial: Double
    let apply: (Double) -> Void
    let dismiss: () -> Void
    @State private var value: Double
    @State private var typed: String
    @State private var sliderValue: Double
    @FocusState private var exactFocused: Bool

    private static let presets = [8,10,12,14,16,18,20,24,28,32,36,48,64,72]

    init(initial:Double,apply:@escaping (Double)->Void,dismiss:@escaping ()->Void) {
        self.initial = initial; self.apply = apply; self.dismiss = dismiss
        let start = min(200,max(6,initial))
        _value = State(initialValue:start)
        _typed = State(initialValue:String(Int(start.rounded())))
        _sliderValue = State(initialValue:min(96,max(8,start)))
    }

    private func commit(_ size:Double) {
        let clamped = min(200,max(6,(size*2).rounded()/2))
        value = clamped; sliderValue = min(96,max(8,clamped)); typed = String(Int(clamped.rounded()))
        apply(clamped)
    }
    private func nudge(_ delta:Double) { commit(value+delta) }
    private func typedSize() -> Double? {
        let normalized = typed.replacingOccurrences(of:",",with:"").replacingOccurrences(of:"，",with:"")
        return Double(normalized.trimmingCharacters(in:.whitespaces))
    }

    var body: some View {
        VStack(spacing:14) {
            HStack(spacing:10) {
                Button { nudge(-1) } label: {
                    Image(systemName:"minus").font(.body.weight(.semibold)).frame(width:44,height:44)
                        .contentShape(Circle())
                }.accessibilityLabel("减小字号")
                VStack(spacing:0) {
                    HStack(spacing:3) {
                        TextField("字号",text:$typed)
                            .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.center)
                            .font(.title.weight(.semibold).monospacedDigit())
                            .frame(minWidth:74).focused($exactFocused)
                            .onSubmit { if let size = typedSize() { commit(size) } }
                            .onChange(of:exactFocused) { _, focused in
                                if !focused, let size = typedSize() { commit(size) }
                            }
                            .accessibilityLabel("自定字号")
                        Text("pt").font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
                Button { nudge(1) } label: {
                    Image(systemName:"plus").font(.body.weight(.semibold)).frame(width:44,height:44)
                        .contentShape(Circle())
                }.accessibilityLabel("增大字号")
            }
            Slider(value:$sliderValue,in:8...96,step:1,onEditingChanged:{ editing in
                if !editing { commit(sliderValue) }
            })
            .accessibilityLabel("字号滑杆")
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
                ForEach(Self.presets,id:\.self) { size in
                    Button { commit(Double(size)); dismiss() } label: {
                        Text("\(size) pt").font(.caption)
                            .frame(maxWidth:.infinity,minHeight:44)
                            .toolSelection(value == Double(size))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(value == Double(size) ? .isSelected : [])
                }
            }
        }
        .padding(14).frame(minWidth:330)
    }
}

private struct ColorPalettePanel: View {
    let current: UInt32?
    let choose: (InkColor) -> Void
    let custom: () -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("文字颜色").font(.subheadline.weight(.semibold))
            HStack(spacing:6) {
                ForEach(InkColor.presets,id:\.self) { color in
                    let value = packedRGBA(UIColor(cgColor:color.fillColor))
                    Button { choose(color) } label: {
                        InkColorSwatch(color:color,selected:current == value)
                    }
                    .accessibilityLabel(textColorName(color))
                    .accessibilityAddTraits(current == value ? .isSelected : [])
                }
            }
            Divider()
            Button(action:custom) {
                Label("自定义颜色…",systemImage:"eyedropper").frame(minHeight:44)
            }
            .accessibilityLabel("自定义文字颜色")
        }
        .padding(14).frame(width:290)
    }
}

private struct SystemFontPicker: UIViewControllerRepresentable {
    let selected: String?
    let pick: (String?) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context:Context) -> UIFontPickerViewController {
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = true
        let picker = UIFontPickerViewController(configuration:configuration)
        picker.delegate = context.coordinator
        if let selected, let font = UIFont(name:selected,size:18) { picker.selectedFontDescriptor = font.fontDescriptor }
        return picker
    }
    func updateUIViewController(_ controller:UIFontPickerViewController,context:Context) {}
    final class Coordinator:NSObject,UIFontPickerViewControllerDelegate {
        let parent:SystemFontPicker
        init(_ parent:SystemFontPicker) { self.parent = parent }
        func fontPickerViewControllerDidPickFont(_ controller:UIFontPickerViewController) {
            let descriptor = controller.selectedFontDescriptor
            parent.pick(descriptor.map { UIFont(descriptor:$0,size:18).fontName })
        }
        func fontPickerViewControllerDidCancel(_ controller:UIFontPickerViewController) { parent.cancel() }
    }
}

struct SystemColorPicker: UIViewControllerRepresentable {
    let title: String
    let initial: UIColor
    var change: ((UIColor) -> Void)? = nil
    let finish: (UIColor?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context:Context) -> UINavigationController {
        let picker = UIColorPickerViewController()
        picker.delegate = context.coordinator
        picker.supportsAlpha = false
        picker.selectedColor = initial
        picker.title = title
        // UIKit draws the title in the palette itself. The navigation bar only hosts actions.
        picker.navigationItem.titleView = UIView(frame:.zero)
        context.coordinator.picker = picker
        picker.navigationItem.leftBarButtonItem = UIBarButtonItem(title:String(localized: "取消"),style:.plain,target:context.coordinator,
                                                                  action:#selector(Coordinator.cancel))
        picker.navigationItem.rightBarButtonItem = UIBarButtonItem(title:String(localized: "完成"),style:.done,target:context.coordinator,
                                                                   action:#selector(Coordinator.done))
        return UINavigationController(rootViewController:picker)
    }
    func updateUIViewController(_ controller:UINavigationController,context:Context) {}
    final class Coordinator:NSObject,UIColorPickerViewControllerDelegate {
        let parent:SystemColorPicker
        weak var picker:UIColorPickerViewController?
        init(_ parent:SystemColorPicker) { self.parent = parent }
        func colorPickerViewControllerDidSelectColor(_ controller:UIColorPickerViewController) {
            parent.change?(controller.selectedColor)
        }
        func colorPickerViewControllerDidFinish(_ controller:UIColorPickerViewController) { parent.finish(controller.selectedColor) }
        @objc func cancel() { parent.change?(parent.initial); parent.finish(nil) }
        @objc func done() { parent.finish(picker?.selectedColor) }
    }
}

// MARK: - Shared display helpers

func textFontLabel(_ postScriptName:String?) -> String {
    guard let postScriptName else { return String(localized: "混合字体") }
    switch postScriptName {
    case "PingFangSC-Regular": return String(localized: "苹方")
    case "PingFangSC-Semibold": return String(localized: "苹方半粗")
    case "PingFangSC-Light": return String(localized: "苹方细体")
    case "STSongti-SC-Regular": return String(localized: "宋体")
    case "STKaitiSC-Regular": return String(localized: "楷体")
    default:
        if postScriptName.hasPrefix("PingFangSC") { return String(localized: "苹方") }
        if postScriptName.hasPrefix("STSongti") { return String(localized: "宋体") }
        if postScriptName.hasPrefix("STKaiti") { return String(localized: "楷体") }
        return UIFont(name:postScriptName,size:18)?.familyName ?? postScriptName
    }
}

func packedRGBA(_ color:UIColor) -> UInt32 {
    let resolved = color.resolvedColor(with:UITraitCollection(userInterfaceStyle:.light))
    var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0
    guard resolved.getRed(&r,green:&g,blue:&b,alpha:&a) else { return 0x191919ff }
    func channel(_ value:CGFloat) -> UInt32 { UInt32((min(1,max(0,value))*255).rounded()) }
    return channel(r) << 24 | channel(g) << 16 | channel(b) << 8 | channel(a)
}

func packedRGBA(_ color:CGColor) -> UInt32 { packedRGBA(UIColor(cgColor:color)) }

func textColor(_ rgba:UInt32?) -> Color {
    let value = rgba ?? packedRGBA(InkColor.graphite.fillColor)
    return Color(.sRGB,
                 red:Double((value >> 24) & 255)/255,
                 green:Double((value >> 16) & 255)/255,
                 blue:Double((value >> 8) & 255)/255,
                 opacity:Double(value & 255)/255)
}

func textUIColor(_ rgba:UInt32?) -> UIColor {
    let value = rgba ?? packedRGBA(InkColor.graphite.fillColor)
    return UIColor(red:CGFloat((value >> 24) & 255)/255,
                   green:CGFloat((value >> 16) & 255)/255,
                   blue:CGFloat((value >> 8) & 255)/255,
                   alpha:CGFloat(value & 255)/255)
}

func textColorName(_ color:InkColor) -> String {
    switch color {
    case .graphite: return String(localized: "墨黑")
    case .red: return String(localized: "朱红")
    case .blue: return String(localized: "靛蓝")
    case .green: return String(localized: "墨绿")
    case .yellow: return String(localized: "金黄")
    case .rgb: return color.rawValue
    }
}

func textColorLabel(_ rgba:UInt32?) -> String {
    guard let rgba else { return String(localized: "多色") }
    if let color = InkColor.presets.first(where:{ packedRGBA($0.fillColor) == rgba }) {
        return textColorName(color)
    }
    return String(localized: "自定")
}
