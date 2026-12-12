#if canImport(UIKit)
import AVFoundation
import DocumentCore
import InkGeometry
import TextEngine
import UIKit
import UniformTypeIdentifiers

private final class TextGlyphWindow: UIView {
    let box: TextBox
    let layout: TextBoxLayout
    var origin = CGPoint.zero
    init(_ box: TextBox) throws {
        self.box = box
        layout = try TextBoxLayout(box)
        super.init(frame:.zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    override func draw(_ rect: CGRect) {
        if let context = UIGraphicsGetCurrentContext() {
            context.saveGState(); defer { context.restoreGState() }
            context.translateBy(x:-origin.x,y:-origin.y)
            layout.draw(in:context,frame:PageBox(width:box.frame.width,height:box.frame.height),color:box.inkColor ?? .graphite)
        }
    }
}

private final class TextLabel: UIView {
    let box:TextBox
    private let glyphs:TextGlyphWindow
    init(_ box:TextBox) throws {
        self.box = box; glyphs = try TextGlyphWindow(box)
        let f = box.frame
        super.init(frame:CGRect(x:f.x,y:f.y,width:f.width,height:f.height))
        isUserInteractionEnabled = false; backgroundColor = .clear
        transform = CGAffineTransform(rotationAngle:box.rotation ?? 0)
        addSubview(glyphs)
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }
    func drawVisible(_ area:CGRect,from page:UIView,density:CGFloat) {
        let visible = convert(area,from:page).insetBy(dx:-24/density,dy:-24/density).intersection(bounds)
        guard !visible.isNull,!visible.isEmpty else { glyphs.isHidden = true; return }
        let pixels = visible.applying(CGAffineTransform(scaleX:density,y:density)).integral
        let rect = pixels.applying(CGAffineTransform(scaleX:1/density,y:1/density)).intersection(bounds)
        glyphs.isHidden = false
        if glyphs.frame != rect || glyphs.contentScaleFactor != density {
            glyphs.origin = rect.origin; glyphs.frame = rect; glyphs.contentScaleFactor = density
            glyphs.setNeedsDisplay()
        }
    }
}

// UIPanGestureRecognizer translation starts after recognition. Keep the actual contact
// so every page-space point of the user's drag is included, including the first few.
final class PageDragGesture: UIPanGestureRecognizer {
    private(set) var contact: CGPoint?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if contact == nil, let touch = touches.first { contact = touch.location(in:view) }
        super.touchesBegan(touches,with:event)
    }
    override func reset() {
        super.reset()
        contact = nil
    }
}

/// One native text view plus object chrome, all in the same editing session.
/// Tapping paper creates a box and starts typing; tapping an existing box edits
/// it immediately. The top capsule, side dots and side dots' pan regions stay
/// available while the text view owns the caret and selection.
final class TextBoxSurface: UIView, UITextViewDelegate, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    var lockedRefs = Set<LayerRef>()
    var appearanceChanged: (CGRect) -> Void = { _ in }
    weak var contentHost: UIView?
    var displayedLayers: [(LayerRef,CALayer)] { labels.map { (LayerRef(.text,$0.box.id),$0.layer) } }
    var page:NotePage?
    var commit:(PageCommand) async -> Bool = { _ in false }
    var failure:(String) -> Void = { _ in }
    private var field:InlineTextField?
    private var chrome:InlineBoxFrame?
    private var prior:TextBox?
    private var template:TextBox?
    private var initialRuns:[TextStyleRun]?
    private var draftRotation:Double?
    private var draftWidth:CGFloat = 224
    private var originalWidth:Double? {
        template?.originalLayoutWidth == nil ? nil : draftWidth/(template?.textScale ?? 1)
    }
    private var gripStart:PageBox?
    private var gripTouch:CGPoint?
    private var moveStart:CGPoint?
    private var moveFrameStart:PageBox?
    private var moveTouch:CGPoint?
    private var pendingEditing:(id:UUID,point:CGPoint)?
    private var boxClipboard:(changeCount:Int,box:TextBox)?
    private var visibleArea:CGRect = .null
    private var speech = AVSpeechSynthesizer()
    private var screenZoom:CGFloat {
        guard let window else { return 1 }
        let a = convert(.zero as CGPoint,to:window), b = convert(CGPoint(x:1,y:0),to:window)
        return max(0.001,hypot(b.x-a.x,b.y-a.y))
    }
    var presentSelectionFormat: ((InlineTextField,NSRange)->Void)?
    var textDefaults = InlineTextDefaults()
    var allowsCopying = true { didSet { field?.allowsCopying = allowsCopying } }
    var editingChanged: () -> Void = {}
    private var insertion = CGPoint.zero
    private var draftID = UUID()
    private var finishing = false
    private var saveTask:Task<Bool,Never>?
    func finishAndWait() async -> Bool {
        finishEditing()
        if let saveTask { return await saveTask.value }
        return field == nil
    }
    var hasDraft:Bool { field != nil }
    var angleDegrees:Double { (draftRotation ?? 0)*180 / .pi }
    var editorState:InlineTextState? { field?.state(angle:angleDegrees,width:draftWidth) }
    var zoomToBox: ((TextBox) -> Void)?

    private var labels = [TextLabel]()
    private var density: CGFloat = 1
    var editing = false {
        didSet {
            guard editing != oldValue else { return }
            labels.forEach(style)
            isUserInteractionEnabled = editing
            isAccessibilityElement = editing
            if !editing { finishEditing() }
        }
    }
    override init(frame: CGRect) {
        super.init(frame:frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        addInteraction(UIPointerInteraction(delegate:self))
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapped))
        tap.delegate = self
        NotificationCenter.default.addObserver(self,selector:#selector(finishEditing),name:UIApplication.willResignActiveNotification,object:nil)
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }
    func display(_ boxes: [TextBox]) throws {
        if labels.map(\.box) != boxes {
            let updated = try boxes.map(TextLabel.init)
            clear()
            labels = updated
            for label in labels {
                (contentHost ?? self).addSubview(label)
                style(label)
            }
        }
        if field != nil, let prior { labels.first { $0.box.id == prior.id }?.isHidden = true }
        if let pending = pendingEditing,field == nil,let box = boxes.first(where:{ $0.id == pending.id }) {
            pendingEditing = nil
            beginEditing(existing:box,template:box,at:pending.point)
        }
        accessibilityValue = String(localized: "文字框 \(boxes.count) 个")
    }
    func clear() {
        labels.forEach { $0.removeFromSuperview() }
        labels.removeAll()
        accessibilityValue = String(localized: "文字框 0 个")
    }
    func setDensity(_ value: CGFloat,area:CGRect) {
        let changed = density != value || visibleArea != area
        density = value
        visibleArea = area
        if changed { labels.forEach(style) }
        if let field,abs(field.displayZoom-screenZoom)>0.00001 {
            field.redisplay(at:screenZoom,natural:field.naturalLines)
            resizeEditor()
        }
    }
    private func style(_ label: TextLabel) {
        // Idle boxes stay bare. Only the active editing chrome draws an outline.
        guard !visibleArea.isNull else { return }
        label.drawVisible(visibleArea,from:self,density:density)
    }
    private func hit(_ point: CGPoint) -> TextLabel? {
        labels.last { $0.bounds.insetBy(dx:-2/density,dy:-2/density).contains($0.convert(point,from:self)) }
    }
    func containsBox(at point: CGPoint) -> Bool { hit(point) != nil }
    private func isLocked(_ box:TextBox) -> Bool { lockedRefs.contains(LayerRef(.text,box.id)) }
    func setChromePresented(_ presented:Bool) { field?.chromePresented = presented }
    func resumeEditing() {
        guard let field,editing,!finishing,field.window != nil,!field.isFirstResponder else { return }
        field.becomeFirstResponder(); editingChanged()
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in:self)
        let target = hit(location)?.box
        if field != nil {
            let same = target?.id == prior?.id
            finishEditing()
            guard !same else { return }
            if field == nil {
                if let target,!isLocked(target) { beginEditing(existing:target,template:target,at:location) }
            } else if let target,!isLocked(target) {
                pendingEditing = (target.id,location)
            }
            return
        }
        if let target {
            guard !isLocked(target) else { return }
            beginEditing(existing:target,template:target,at:location)
        } else {
            beginEditing(existing:nil,template:nil,at:location)
        }
    }

    func pointerInteraction(_ interaction:UIPointerInteraction,styleFor region:UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape:.verticalBeam(length:22),constrainedAxes:[])
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        guard let view = touch.view else { return true }
        if let chrome,view === chrome || view.isDescendant(of:chrome) { return false }
        return true
    }

    private func beginEditing(existing:TextBox?,template:TextBox?,at location:CGPoint) {
        guard let page else { return }
        let width = template?.frame.width ?? min(224,page.mapping.width)
        guard width > 8 else { return }
        let editor = InlineTextField(box:template,zoom:screenZoom,defaults:textDefaults)
        editor.allowsCopying = allowsCopying
        initialRuns = editor.styleRuns
        draftID = existing?.id ?? UUID(); prior = existing
        self.template = template; draftRotation = template?.rotation; draftWidth = width
        insertion = CGPoint(x:existing?.frame.x ?? max(0,min(location.x,page.mapping.width-width)),
                            y:existing?.frame.y ?? max(0,min(location.y,page.mapping.height-34)))
        editor.delegate = self
        editor.formatChanged = { [weak self] in self?.resizeEditor() }
        editor.statusChanged = { [weak self] in self?.editingChanged() }
        field = editor
        isAccessibilityElement = false
        labels.first { $0.box.id == existing?.id }?.isHidden = true
        let frame = InlineBoxFrame(editor:editor)
        chrome = frame; addSubview(frame)
        frame.drag = { [weak self] grip,pan in self?.dragFrame(grip,pan) }
        frame.move = { [weak self] pan in self?.dragMove(pan) }
        frame.menu = { [weak self] in self?.objectMenu() }
        frame.menuVisibility = { [weak self] shown in
            guard let self else { return }
            if shown {
                self.field?.chromePresented = true
            } else {
                self.field?.chromePresented = false
                self.resumeEditing()
            }
        }
        resizeEditor()
        editor.becomeFirstResponder()
        if existing != nil,let p = editor.closestPosition(to:editor.convert(location,from:self)) {
            editor.selectedTextRange = editor.textRange(from:p,to:p)
        }
        editingChanged()
    }

    private func frameForText(_ text:String,runs:[TextStyleRun]?) throws -> PageBox {
        guard let page else { throw NoteError.invalid("原页已关闭") }
        let height = try TextBoxLayout(text:text,width:draftWidth,originalWidth:originalWidth,runs:runs,natural:field?.naturalLines == true).height
        let frame = PageBox(x:insertion.x,y:insertion.y,width:draftWidth,height:height)
        let bounds = frame.rotatedBounds(draftRotation)
        guard bounds.width <= page.mapping.width+1e-8, bounds.height <= page.mapping.height+1e-8 else {
            throw NoteError.invalid("文字框超出页面，请缩短内容或移动文字框")
        }
        let dx = max(0,-bounds.x)+min(0,page.mapping.width-bounds.maxX)
        let dy = max(0,-bounds.y)+min(0,page.mapping.height-bounds.maxY)
        return PageBox(x:frame.x+dx,y:frame.y+dy,width:draftWidth,height:height)
    }
    private func resizeEditor() {
        guard let field,let page,let chrome else { return }
        let empty = field.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        let fitted = try? frameForText(empty ? "文" : field.text,runs:empty ? field.placeholderRuns : field.styleRuns)
        let height = fitted?.height ?? max(34,page.mapping.height-insertion.y)
        if field.isScrollEnabled != (fitted == nil) {
            field.isScrollEnabled = fitted == nil
            if fitted != nil { field.setContentOffset(.zero,animated:false) }
        }
        let z = field.displayZoom
        let y = fitted?.y ?? insertion.y
        chrome.update(screenWidth:draftWidth*z,screenHeight:height*z,insideTop:insertion.y*z < 22)
        chrome.center = CGPoint(x:(fitted?.x ?? insertion.x)+draftWidth/2,y:y+height/2)
        chrome.transform = CGAffineTransform(rotationAngle:draftRotation ?? 0).scaledBy(x:1/z,y:1/z)
    }
    func textViewDidChange(_ textView:UITextView) {
        field?.redisplay(at:screenZoom,natural:true)
        resizeEditor(); editingChanged()
    }
    func textViewDidChangeSelection(_ textView:UITextView) { if textView === field { editingChanged() } }
    func textView(_ textView:UITextView,editMenuForTextIn range:NSRange,suggestedActions:[UIMenuElement]) -> UIMenu? {
        guard range.length > 0,let field else { return nil }
        let format = UIAction(title:String(localized: "设置所选文字格式"),image:UIImage(systemName:"textformat")) { [weak self,weak field] _ in
            guard let field else { return }
            self?.presentSelectionFormat?(field,range)
        }
        return UIMenu(children:[format]+suggestedActions)
    }
    func textViewDidEndEditing(_ textView:UITextView) { if field?.presentingFormat != true { finishEditing() } }

    private func draftBox(_ editor:InlineTextField) throws -> TextBox {
        let runs = editor.styleRuns
        return try TextBox(id:draftID,text:editor.text,frame:frameForText(editor.text,runs:runs),
                           layoutVersion:editor.naturalLines ? 4 : (originalWidth == nil ? 1 : 2),originalLayoutWidth:originalWidth,
                           inkColor:template?.inkColor,rotation:draftRotation,link:template?.link,styleRuns:runs)
    }

    private static let clipboardType = "app.notegoose.text-box"

    private func objectMenu() -> UIMenu? {
        guard field != nil else { return nil }
        let canCopy = allowsCopying
        let canPaste = boxClipboard.map { $0.changeCount == UIPasteboard.general.changeCount } == true
            || UIPasteboard.general.contains(pasteboardTypes:[Self.clipboardType])
        let rotations = [-90,-45,-30,0,30,45,90,180].map { degrees -> UIAction in
            UIAction(title:"\(Int(degrees))°",state:abs(angleDegrees-Double(degrees)) < 0.5 ? .on : .off) { [weak self] _ in
                self?.rotateDraft(degrees:degrees)
            }
        }
        let rotate = UIMenu(title:String(localized: "旋转"),image:UIImage(systemName:"rotate.right"),children:rotations)
        let more = UIMenu(title:String(localized: "更多"),image:UIImage(systemName:"ellipsis.circle"),children:[
            UIAction(title:String(localized: "朗读"),image:UIImage(systemName:"speaker.wave.2")) { [weak self] _ in
                self?.speakDraft()
            },
            UIAction(title:String(localized: "缩放"),image:UIImage(systemName:"magnifyingglass")) { [weak self] _ in
                self?.zoomDraft()
            }
        ])
        let items:[UIMenuElement] = [
            UIAction(title:String(localized: "剪切"),image:UIImage(systemName:"scissors"),attributes:canCopy ? [] : .disabled) { [weak self] _ in
                self?.cutDraft()
            },
            UIAction(title:String(localized: "拷贝"),image:UIImage(systemName:"doc.on.doc"),attributes:canCopy ? [] : .disabled) { [weak self] _ in
                self?.copyDraft()
            },
            UIAction(title:String(localized: "粘贴"),image:UIImage(systemName:"doc.on.clipboard"),attributes:canPaste ? [] : .disabled) { [weak self] _ in
                self?.pasteDraft()
            },
            UIAction(title:String(localized: "删除"),image:UIImage(systemName:"trash"),attributes:.destructive) { [weak self] _ in
                self?.deleteDraft()
            },
            UIAction(title:String(localized: "制作副本"),image:UIImage(systemName:"plus.square.on.square")) { [weak self] _ in
                self?.duplicateDraft()
            },
            rotate,
            more
        ]
        return UIMenu(children:items)
    }

    @discardableResult private func copyDraft() -> Bool {
        guard let editor = field else { return false }
        do {
            let box = try draftBox(editor)
            let all = NSRange(location:0,length:editor.textStorage.length)
            var item:[String:Any] = [Self.clipboardType:try PropertyListEncoder().encode(box),
                                     UTType.utf8PlainText.identifier:box.text]
            item[UTType.rtf.identifier] = try editor.documentText(in:all).data(from:all,
                documentAttributes:[.documentType:NSAttributedString.DocumentType.rtf])
            UIPasteboard.general.items = [item]
            boxClipboard = (UIPasteboard.general.changeCount,box)
            return true
        } catch { failure(error.localizedDescription); return false }
    }
    private func cutDraft() {
        guard copyDraft() else { return }
        deleteDraft()
    }
    private func deleteDraft() {
        guard let editor = field else { return }
        editor.text = ""
        finishEditing()
    }
    private func speakDraft() {
        guard let text = field?.text,!text.isEmpty else { return }
        speech.stopSpeaking(at:.immediate)
        speech.speak(AVSpeechUtterance(string:text))
    }
    private func zoomDraft() {
        guard let editor = field,let box = try? draftBox(editor) else { return }
        zoomToBox?(box)
    }
    private func rotateDraft(degrees:Double) {
        draftRotation = ObjectRotation.adding(degrees * .pi/180,to:draftRotation)
        resizeEditor(); editingChanged()
    }
    private func duplicateDraft() {
        guard let editor = field,let page else { return }
        do {
            let box = try draftBox(editor)
            let copies = try ObjectSelection([.text(box)]).copies(on:page.mapping)
            guard case let .text(copy)? = copies.first else { return }
            Task { @MainActor in
                guard await finishAndWait(),field == nil,self.page?.id == page.id,editing else { return }
                guard await commit(.createTextBox(page:page.id,box:copy)) else { return }
                beginEditing(existing:copy,template:copy,at:CGPoint(x:copy.frame.x,y:copy.frame.y))
            }
        } catch { failure(error.localizedDescription) }
    }
    private func pasteDraft() {
        guard let page else { return }
        do {
            let box:TextBox
            if let cached = boxClipboard,cached.changeCount == UIPasteboard.general.changeCount {
                box = cached.box
            } else {
                guard let data = UIPasteboard.general.data(forPasteboardType:Self.clipboardType),
                      let decoded = try? PropertyListDecoder().decode(TextBox.self,from:data) else {
                    throw NoteError.invalid("剪贴板里没有可粘贴的文字框")
                }
                box = decoded
            }
            guard box.supportedLayout,box.frame.isFiniteRectangle,box.rotation?.isFinite != false else {
                throw NoteError.invalid("剪贴板里没有可粘贴的文字框")
            }
            _ = try TextBoxLayout(box)
            try box.link?.validate()
            let copies = try ObjectSelection([.text(box)]).copies(on:page.mapping)
            guard case let .text(copy)? = copies.first else { return }
            let offset:CGFloat = field?.text.isEmpty == false ? 12 : 0
            let destination = CGPoint(x:insertion.x+offset,y:insertion.y+offset)
            Task { @MainActor in
                guard await finishAndWait(),field == nil,self.page?.id == page.id,editing else { return }
                beginEditing(existing:nil,template:copy,at:destination)
            }
        } catch { failure(error.localizedDescription) }
    }
    func perform(_ action:InlineTextAction,from presenter:UIViewController,allowCopy:Bool) {
        guard let editor = field,page != nil,!finishing else { return }
        switch action {
        case .selectAll: editor.selectAll(nil); editingChanged()
        case .width(let width):
            if let frame = currentFrame { resizeWidth(from:frame,to:width,keepingRight:false) }
        case .font(let name): editor.apply { $0.fontName = name }
        case .size(let size): editor.setSize(size)
        case .color(let color): editor.setColor(color)
        case .rgba(let value): editor.setRGBA(value)
        case .angle(let degrees): rotateDraft(degrees:degrees)
        case .systemFormat: editor.showFormat(from:presenter)
        case .pasteText: editor.paste(nil)
        case .copyText:
            guard allowCopy else { return }
            let range = editor.selectedRange
            if range.length == 0 { editor.selectAll(nil) }
            editor.copy(nil); editor.selectedRange = range
        case .copyBox:
            guard allowCopy else { return }
            _ = copyDraft()
        case .deleteBox:
            deleteDraft()
        case .pasteBox:
            pasteDraft()
        }
        DispatchQueue.main.async { [weak self,weak editor] in
            guard let editor,let self,self.field === editor,self.editing,!self.finishing,!editor.presentingFormat,
                  editor.window != nil,!editor.isFirstResponder else { return }
            editor.becomeFirstResponder()
            self.editingChanged()
        }
    }

    @objc func finishEditing() {
        guard !finishing,let editor = field,let page else { return }
        let value = editor.text ?? ""
        var command:PageCommand?
        let blank = value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        let geometryChanged = draftWidth != prior?.frame.width || insertion.x != prior?.frame.x || insertion.y != prior?.frame.y
        if !blank && (value != prior?.text || editor.styleRuns != initialRuns || draftRotation != prior?.rotation || geometryChanged) {
            do {
                let box = try draftBox(editor)
                if box != prior { command = prior.map { .updateTextBox(page:page.id,before:$0,after:box) } ?? .createTextBox(page:page.id,box:box) }
            } catch { failure(error.localizedDescription); return }
        } else if let prior,blank {
            command = .deleteObjects(page:page.id,refs:[LayerRef(.text,prior.id)])
        }
        let commit = self.commit
        finishing = true; editor.resignFirstResponder()
        func close() {
            if field === editor {
                chrome?.removeFromSuperview(); chrome = nil; gripStart = nil; gripTouch = nil; moveStart = nil; moveFrameStart = nil; moveTouch = nil
                field = nil; prior = nil; template = nil; finishing = false; isAccessibilityElement = editing
                labels.forEach { $0.isHidden = false }
                editingChanged()
            }
        }
        guard let command else { close(); return }
        editor.isEditable = false
        saveTask = Task {
            defer { saveTask = nil }
            if await commit(command) { close(); return true }
            else {
                finishing = false; editor.isEditable = true
                failure(String(localized: "文字框尚未保存，请保留正文并重试")); return false
            }
        }
    }

    private var currentFrame:PageBox? {
        guard let chrome,let field else { return nil }
        let h = chrome.bounds.height/field.displayZoom
        return PageBox(x:chrome.center.x-draftWidth/2,y:chrome.center.y-h/2,width:draftWidth,height:h)
    }
    private func resizeWidth(from start:PageBox,to requested:Double,keepingRight:Bool) {
        guard let field,let page else { return }
        let width = min(hypot(page.mapping.width,page.mapping.height),max(min(32,page.mapping.width),requested))
        let empty = field.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        let original = template?.originalLayoutWidth == nil ? nil : width/(template?.textScale ?? 1)
        guard let layout = try? TextBoxLayout(text:empty ? "文" : field.text,width:width,originalWidth:original,
                                              runs:empty ? field.placeholderRuns : field.styleRuns,natural:true) else { return }
        let next = start.reflowed(width:width,height:layout.height,rotation:draftRotation,keepingRight:keepingRight)
        let bounds = next.rotatedBounds(draftRotation)
        guard bounds.width <= page.mapping.width+1e-8,bounds.height <= page.mapping.height+1e-8 else { return }
        field.redisplay(at:screenZoom,natural:true)
        draftWidth = width
        insertion = CGPoint(x:next.x+max(0,-bounds.x)+min(0,page.mapping.width-bounds.maxX),
                            y:next.y+max(0,-bounds.y)+min(0,page.mapping.height-bounds.maxY))
        resizeEditor(); editingChanged()
    }

    private func dragFrame(_ grip:InlineBoxFrame.Grip,_ pan:UIPanGestureRecognizer) {
        guard !finishing else { return }
        if pan.state == .began {
            gripStart = currentFrame
            let contact = (pan as? PageDragGesture)?.contact
            gripTouch = contact.flatMap { pan.view?.convert($0,to:self) } ?? pan.location(in:self)
        }
        guard let start = gripStart,let touch = gripTouch else { return }
        if pan.state == .cancelled || pan.state == .failed {
            draftWidth = start.width; insertion = CGPoint(x:start.x,y:start.y)
            gripStart = nil; gripTouch = nil
            resizeEditor(); editingChanged(); return
        }
        let current = pan.location(in:self)
        let delta = CGPoint(x:current.x-touch.x,y:current.y-touch.y)
        let rot = ObjectRotation(draftRotation ?? 0)
        let along = delta.x*rot.cosine+delta.y*rot.sine
        resizeWidth(from:start,to:start.width+(grip == .left ? -along : along),keepingRight:grip == .left)
        if pan.state == .ended { gripStart = nil; gripTouch = nil }
    }

    private func dragMove(_ pan:UIPanGestureRecognizer) {
        guard !finishing else { return }
        if pan.state == .began {
            moveStart = insertion
            moveFrameStart = currentFrame
            let contact = (pan as? PageDragGesture)?.contact
            moveTouch = contact.flatMap { pan.view?.convert($0,to:self) } ?? pan.location(in:self)
        }
        guard let start = moveStart,let frame = moveFrameStart,let touch = moveTouch,let page else { return }
        if pan.state == .cancelled || pan.state == .failed {
            insertion = start; moveStart = nil; moveFrameStart = nil; moveTouch = nil
            resizeEditor(); editingChanged(); return
        }
        let current = pan.location(in:self)
        let delta = CGPoint(x:current.x-touch.x,y:current.y-touch.y)
        let origin = frame.draggedOrigin(by:Point(delta.x,delta.y),rotation:draftRotation,
                                         width:page.mapping.width,height:page.mapping.height)
        insertion = CGPoint(x:origin.x,y:origin.y)
        resizeEditor(); editingChanged()
        if pan.state == .ended { moveStart = nil; moveFrameStart = nil; moveTouch = nil }
    }
}
#endif
