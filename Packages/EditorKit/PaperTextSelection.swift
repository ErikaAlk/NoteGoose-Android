#if canImport(UIKit)
import UIKit
import PDFEngine

private final class PaperSelectionRect: UITextSelectionRect {
    private let box:CGRect
    private let first:Bool, last:Bool, vertical:Bool
    init(_ box:CGRect, first:Bool, last:Bool, vertical:Bool) {
        self.box = box; self.first = first; self.last = last; self.vertical = vertical
        super.init()
    }
    override var rect:CGRect { box }
    override var writingDirection:NSWritingDirection { .natural }
    override var containsStart:Bool { first }
    override var containsEnd:Bool { last }
    override var isVertical:Bool { vertical }
}

/// UITextView supplies positions, tokenization and system text services. The PDF
/// supplies all selection geometry, including line breaks, crops and rotated pages.
final class PaperTextSelection: UITextView, UIGestureRecognizerDelegate, UIPointerInteractionDelegate, UIEditMenuInteractionDelegate, UITextSelectionDisplayInteractionDelegate {
    private weak var surface:UIView?
    private lazy var menu = UIEditMenuInteraction(delegate:self)
    private lazy var hold = UILongPressGestureRecognizer(target:self,action:#selector(selectByTouch))
    private lazy var drag = PageDragGesture(target:self,action:#selector(selectByPointer))
    private lazy var word = UITapGestureRecognizer(target:self,action:#selector(selectUnit))
    private lazy var paragraph = UITapGestureRecognizer(target:self,action:#selector(selectUnit))
    private lazy var dismiss = UITapGestureRecognizer(target:self,action:#selector(clearSelection))
    private var anchor:NSRange?
    private lazy var selectionDisplay = UITextSelectionDisplayInteraction(textInput:self,delegate:self)
    private lazy var adjust = PageDragGesture(target:self,action:#selector(adjustRange))
    private var fixedEnd:Int?
    private var hasSelection:Bool { selectedRange.length > 0 }
    private var selectionGestures:[UIGestureRecognizer] { [hold,drag,word,paragraph,adjust] }
    private var pointer:UIPointerInteraction?
    private var geometry:SourceTextReader.PageText?
    private var job:Task<Void,Never>?
    private var source:UUID?
    private var fingerEnabled = false
    private var pencilEnabled = false
    /// Page text must not compete with a text box drawn above it.
    var blocksPoint:((CGPoint)->Bool)?

    override init(frame:CGRect,textContainer:NSTextContainer?) {
        super.init(frame:frame,textContainer:textContainer)
        backgroundColor = .clear; textColor = .clear
        isEditable = false; isSelectable = true; isScrollEnabled = false
        isUserInteractionEnabled = true; isAccessibilityElement = false; accessibilityElementsHidden = true
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    /// The PDF surface owns the touches; this text view only supplies first
    /// responder status, selection geometry and the system edit menu.
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? { nil }
    override var canBecomeFirstResponder:Bool { true }
    override func canPerformAction(_ action:Selector,withSender sender:Any?) -> Bool {
        if action == #selector(copy(_:)) { return selectedRange.length > 0 }
        return super.canPerformAction(action,withSender:sender)
    }

    private var suspended = false
    /// While a text box owns the native text editor, PDF selection gestures and
    /// the edit-menu interaction must not compete with the text view's own
    /// long-press word selection.
    func setSuspended(_ value:Bool) {
        guard suspended != value else { return }
        suspended = value
        configureGestures()
        dismiss.isEnabled = !value
        if value { clearSelection() }
        // The text view supplies the selected text to the system menu.
        // Keep its interaction on this responder when inline editing ends.
        if value { removeInteraction(menu) }
        else if menu.view !== self { addInteraction(menu) }
    }

    func configure(on surface:UIView,page:UUID?,finger:Bool,pencil:Bool = false,immediateFingerDrag:Bool,load:@escaping () async -> SourceTextReader.PageText?) {
        if self.surface !== surface {
            self.surface = surface
            frame = surface.bounds
            autoresizingMask = [.flexibleWidth,.flexibleHeight]
            surface.addSubview(self)
            addInteraction(menu)
            selectionDisplay.isActivated = false
            surface.addInteraction(selectionDisplay)
            adjust.maximumNumberOfTouches = 1
            adjust.allowedTouchTypes = [UITouch.TouchType.direct,.indirectPointer].map { NSNumber(value:$0.rawValue) }
            word.numberOfTapsRequired = 2; paragraph.numberOfTapsRequired = 3
            word.require(toFail:paragraph); dismiss.require(toFail:word)
            drag.maximumNumberOfTouches = 1
            for g in selectionGestures + [dismiss] {
                g.delegate = self; g.cancelsTouchesInView = false; g.delaysTouchesEnded = false; surface.addGestureRecognizer(g)
            }
            dismiss.allowedTouchTypes = [UITouch.TouchType.direct,.indirectPointer].map { NSNumber(value:$0.rawValue) }
            let pointer = UIPointerInteraction(delegate:self)
            self.pointer = pointer; surface.addInteraction(pointer)
            blocksPoint = { [weak surface] point in
                guard let surface = surface as? PageSurface else { return false }
                return surface.containsTextBox(at:point)
            }
        }
        // In pen mode the scroll view owns an immediate finger drag. A held
        // finger extends the selection through the long-press recognizer.
        var dragTypes: [UITouch.TouchType] = [.indirectPointer]
        if finger && immediateFingerDrag { dragTypes.append(.direct) }
        if pencil { dragTypes.append(.pencil) }
        let allowed = dragTypes.map { NSNumber(value:$0.rawValue) }
        if drag.allowedTouchTypes != allowed { drag.allowedTouchTypes = allowed }
        let changed = fingerEnabled != finger || pencilEnabled != pencil || page != source
        if fingerEnabled != finger || pencilEnabled != pencil {
            fingerEnabled = finger
            pencilEnabled = pencil
            clearSelection()
        }
        if page != source {
            reset()
            source = page
            if let page {
                job = Task { [weak self] in
                    do { try await Task.sleep(for:.milliseconds(160)) } catch { return }
                    let data = await load()
                    guard !Task.isCancelled,let self,self.source == page else { return }
                    geometry = data; text = data?.string ?? ""; textColor = .clear
                    configureGestures(); pointer?.invalidate()
                }
            }
        }
        if changed { configureGestures() }
    }
    private func configureGestures() {
        var types:[UITouch.TouchType] = [.indirectPointer]
        if fingerEnabled { types += [.direct] }
        if pencilEnabled { types += [.pencil] }
        for g in [hold,word,paragraph] { g.allowedTouchTypes = types.map { NSNumber(value:$0.rawValue) } }
        adjust.allowedTouchTypes = types.map { NSNumber(value:$0.rawValue) }
        dismiss.allowedTouchTypes = types.map { NSNumber(value:$0.rawValue) }
        for g in selectionGestures { g.isEnabled = !suspended && geometry != nil }
    }
    @objc func clearSelection() {
        guard anchor != nil || hasSelection else { return }
        menu.dismissMenu(); anchor = nil; selectionDisplay.isActivated = false
        selectedRange = NSRange(location:0,length:0)
        if isFirstResponder { resignFirstResponder() }
    }
    func reset() {
        job?.cancel(); job = nil; source = nil
        clearSelection(); geometry = nil; text = ""; pointer?.invalidate(); configureGestures()
    }
    override func gestureRecognizerShouldBegin(_ gesture:UIGestureRecognizer) -> Bool {
        if gesture === dismiss { return hasSelection }
        let p = (gesture as? PageDragGesture)?.contact ?? gesture.location(in:surface)
        if gesture !== adjust,blocksPoint?(p) == true { return false }
        if gesture === adjust { return endpointAnchor(near:adjust.contact ?? adjust.location(in:surface)) != nil }
        return geometry?.glyph(at:p) != nil
    }
    private func choose(_ point:CGPoint,unit:UITextGranularity) {
        guard let geometry, let glyph = geometry.glyph(at:point) else { return }
        let body = geometry.string as NSString
        let range:NSRange
        if unit == .paragraph {
            range = body.paragraphRange(for:body.rangeOfComposedCharacterSequence(at:glyph.offset))
        } else if unit == .word,let position = position(from:beginningOfDocument,offset:glyph.offset),
                  let token = tokenizer.rangeEnclosingPosition(position,with:.word,inDirection:UITextDirection.storage(.forward)) {
            range = nsRange(token)
        } else { range = body.rangeOfComposedCharacterSequence(at:glyph.offset) }
        menu.dismissMenu(); becomeFirstResponder()
        anchor = range; display(range)
    }
    private func display(_ range:NSRange) {
        selectedRange = range
        selectionDisplay.isActivated = true
        selectionDisplay.setNeedsSelectionUpdate()
    }
    private func extend(_ point:CGPoint) {
        guard let anchor,let geometry,let glyph = geometry.glyph(at:point) else { return }
        let next = (geometry.string as NSString).rangeOfComposedCharacterSequence(at:glyph.offset)
        display(NSUnionRange(anchor,next))
    }
    // Resolve a handle before the surrounding viewport interprets this drag as a page turn.
    private func endpointAnchor(near point:CGPoint) -> Int? {
        guard hasSelection,let geometry,let surface else { return nil }
        let range = selectedRange
        let scale = max(0.01,surface.convert(CGRect(x:0,y:0,width:1,height:1),to:nil).width)
        let ends = [range.location,NSMaxRange(range)]
        let distances = ends.map { offset in
            let rect = geometry.caret(at:offset)
            return hypot(max(0,rect.minX-point.x,point.x-rect.maxX),max(0,rect.minY-point.y,point.y-rect.maxY))*scale
        }
        guard min(distances[0],distances[1]) <= 22 else { return nil }
        return distances[0] < distances[1] ? ends[1] : ends[0]
    }
    func gestureRecognizer(_ gesture:UIGestureRecognizer,shouldBeRequiredToFailBy other:UIGestureRecognizer) -> Bool {
        gesture === adjust && other is UIPanGestureRecognizer
    }
    @objc private func adjustRange(_ g:PageDragGesture) {
        switch g.state {
        case .began: fixedEnd = endpointAnchor(near:g.contact ?? g.location(in:surface)); menu.dismissMenu()
        case .ended,.cancelled: fixedEnd = nil; presentMenu(); return
        case .changed: break
        default: return
        }
        guard let fixedEnd, let offset = geometry?.insertionOffset(at:g.location(in:surface)),offset != fixedEnd else { return }
        display(NSRange(location:min(offset,fixedEnd),length:abs(offset-fixedEnd)))
    }
    private func presentMenu() {
        guard let box = geometry?.lines(in:selectedRange).first else { return }
        menu.presentEditMenu(with:UIEditMenuConfiguration(identifier:nil,sourcePoint:CGPoint(x:box.midX,y:box.minY)))
    }
    func editMenuInteraction(_ interaction:UIEditMenuInteraction,targetRectFor configuration:UIEditMenuConfiguration) -> CGRect {
        geometry?.lines(in:selectedRange).first ?? .null
    }
    @objc private func selectUnit(_ g:UITapGestureRecognizer) {
        choose(g.location(in:surface),unit:g === paragraph ? .paragraph : .word); presentMenu()
    }
    @objc private func selectByTouch(_ g:UILongPressGestureRecognizer) {
        switch g.state {
        case .began: choose(g.location(in:surface),unit:.word)
        case .changed: extend(g.location(in:surface))
        case .ended: presentMenu()
        case .cancelled: clearSelection()
        default: break
        }
    }
    @objc private func selectByPointer(_ g:PageDragGesture) {
        switch g.state {
        case .began:
            guard let p = g.contact else { return }
            choose(p,unit:.character); extend(g.location(in:surface))
        case .changed: extend(g.location(in:surface))
        case .ended: extend(g.location(in:surface)); presentMenu()
        case .cancelled: clearSelection()
        default: break
        }
    }
    func pointerInteraction(_ interaction:UIPointerInteraction,regionFor request:UIPointerRegionRequest,defaultRegion:UIPointerRegion) -> UIPointerRegion? {
        guard let hit = geometry?.glyph(at:request.location) else { return nil }
        return UIPointerRegion(rect:hit.box,identifier:nil)
    }
    func pointerInteraction(_ interaction:UIPointerInteraction,styleFor region:UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape:.verticalBeam(length:max(8,region.rect.height * (surface?.convert(CGRect(x:0,y:0,width:1,height:1),to:nil).height ?? 1))),constrainedAxes:[])
    }
    override func copy(_ sender:Any?) {
        guard let geometry,selectedRange.length > 0 else { return }
        UIPasteboard.general.string = geometry.normalizedText(in:selectedRange)
    }

    override func text(in range:UITextRange) -> String? {
        let raw = super.text(in:range)
        guard hasSelection, nsRange(range) == selectedRange, let geometry else { return raw }
        return geometry.normalizedText(in:selectedRange)
    }
    private func nsRange(_ range:UITextRange) -> NSRange {
        NSRange(location:offset(from:beginningOfDocument,to:range.start),length:offset(from:range.start,to:range.end))
    }
    override func selectionRects(for range:UITextRange) -> [UITextSelectionRect] {
        let boxes = geometry?.lines(in:nsRange(range)) ?? []
        return boxes.enumerated().map { PaperSelectionRect($0.element,first:$0.offset == 0,last:$0.offset == boxes.count-1,vertical:geometry?.vertical == true) }
    }
    override func firstRect(for range:UITextRange) -> CGRect { selectionRects(for:range).first?.rect ?? caretRect(for:range.start) }
    override func caretRect(for position:UITextPosition) -> CGRect { geometry?.caret(at:offset(from:beginningOfDocument,to:position)) ?? .zero }
    override func closestPosition(to point:CGPoint) -> UITextPosition? {
        geometry?.insertionOffset(at:point).flatMap { position(from:beginningOfDocument,offset:$0) }
    }
    override func closestPosition(to point:CGPoint,within range:UITextRange) -> UITextPosition? {
        guard let index = geometry?.insertionOffset(at:point) else { return nil }
        let allowed = nsRange(range)
        return position(from:beginningOfDocument,offset:max(allowed.location,min(NSMaxRange(allowed),index)))
    }
    override func characterRange(at point:CGPoint) -> UITextRange? {
        guard let hit = geometry?.glyph(at:point),let geometry else { return nil }
        let range = (geometry.string as NSString).rangeOfComposedCharacterSequence(at:hit.offset)
        guard let start = position(from:beginningOfDocument,offset:range.location),
              let end = position(from:beginningOfDocument,offset:NSMaxRange(range)) else { return nil }
        return textRange(from:start,to:end)
    }
}
#endif
