#if canImport(UIKit)
import DocumentCore
import InkGeometry
import TextEngine
import UIKit
import UniformTypeIdentifiers

public enum InlineTextAction {
    case font(String), size(Double), color(InkColor), rgba(UInt32), angle(Double), width(Double), systemFormat
    case selectAll, copyText, pasteText, copyBox, pasteBox, deleteBox
}

/// The text tool's persistent style. New boxes inherit it; the floating bar
/// edits it directly while the tool is active without an opened box.
public struct InlineTextDefaults: Equatable {
    public var fontName:String
    public var pointSize:Double
    public var rgba:UInt32?
    public init(fontName:String = TextStyle().fontName,pointSize:Double = TextStyle().pointSize,rgba:UInt32? = nil) {
        self.fontName = fontName; self.pointSize = pointSize; self.rgba = rgba
    }
    public var style:TextStyle { TextStyle(fontName:fontName,pointSize:pointSize,rgba:rgba) }
}

public struct InlineTextState: Equatable {
    public let selectedCharacters:Int
    public let fontName:String?
    public let pointSize:Double?
    public let rgba:UInt32?
    public let angle:Double
    public let width:Double
}

/// UIKit owns selection, typing, IME composition and the rich-text clipboard.
/// Only portable font, size and sRGB attributes are written to a notebook.
final class InlineTextField: UITextView, UITextFormattingViewController.Delegate, UIPopoverPresentationControllerDelegate, UITextPasteDelegate {
    private let objectScale: Double
    private(set) var displayZoom: CGFloat
    private let zoomKey = NSAttributedString.Key("NoteGoose.displayZoom")
    var naturalLines: Bool
    private let ink: InkColor
    private let inheritedRGBA: UInt32
    private let missingFontKey = NSAttributedString.Key("NoteGoose.missingFont")
    private weak var formatPanel: UITextFormattingViewController?
    private var formatSelection = NSRange()
    /// The floating tool bar may present a system font or color sheet. UIKit
    /// can resign the text view while that sheet is up; that is not a request
    /// to commit and close the draft.
    var chromePresented = false
    var presentingFormat: Bool { formatPanel != nil || chromePresented }
    var allowsCopying = true
    var formatChanged: () -> Void = {}
    var statusChanged: () -> Void = {}

    init(box:TextBox?,zoom:CGFloat,defaults:InlineTextDefaults = InlineTextDefaults()) {
        objectScale = box?.textScale ?? 1
        displayZoom = zoom
        naturalLines = box == nil || box?.layoutVersion == 4
        ink = box?.inkColor ?? .graphite
        inheritedRGBA = Self.rgba(UIColor(cgColor:(box?.inkColor ?? .graphite).fillColor))
        let base = box == nil ? defaults.style : TextStyle()
        super.init(frame:.zero,textContainer:nil)
        backgroundColor = .clear; isScrollEnabled = false
        textContainer.lineFragmentPadding = 0
        updateInsets()
        accessibilityIdentifier = "文字框正文"
        allowsEditingTextAttributes = true
        textFormattingConfiguration = Self.configuration
        pasteDelegate = self
        let string = NSMutableAttributedString(string:box?.text ?? "",attributes:attributes(base))
        var offset = 0
        for run in box?.styleRuns ?? [] {
            string.setAttributes(attributes(run.style),range:NSRange(location:offset,length:run.length))
            offset += run.length
        }
        attributedText = string
        typingAttributes = string.length > 0 ? string.attributes(at:string.length-1,effectiveRange:nil) : attributes(base)
        updateLineHeights()
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    private func updateInsets() {
        let padding = 4*objectScale*displayZoom
        textContainerInset = UIEdgeInsets(top:padding,left:padding,bottom:padding,right:padding)
    }

    override func canPerformAction(_ action:Selector,withSender sender:Any?) -> Bool {
        if !allowsCopying && (action == #selector(copy(_:)) || action == #selector(cut(_:))) { return false }
        return super.canPerformAction(action,withSender:sender)
    }
    override func copy(_ sender:Any?) {
        guard allowsCopying,selectedRange.length > 0 else { return }
        let text = documentText(in:selectedRange)
        var item:[String:Any] = [UTType.utf8PlainText.identifier:text.string]
        item[UTType.rtf.identifier] = try? text.data(from:NSRange(location:0,length:text.length),documentAttributes:[.documentType:NSAttributedString.DocumentType.rtf])
        UIPasteboard.general.items = [item]
    }
    override func cut(_ sender:Any?) {
        guard allowsCopying, let selection = selectedTextRange,!selection.isEmpty else { return }
        copy(sender); replace(selection,withText:"")
    }

    /// Rich clipboard fonts are in document points, never magnified screen points.
    func documentText(in range:NSRange) -> NSAttributedString {
        let text = textStorage.attributedSubstring(from:range)
        let result = NSMutableAttributedString(string:text.string)
        text.enumerateAttributes(in:NSRange(location:0,length:text.length)) { attrs,span,_ in
            var clean = self.attributes(self.style(attrs),zoom:1)
            clean.removeValue(forKey:self.zoomKey)
            result.setAttributes(clean,range:span)
        }
        return result
    }
    func textPasteConfigurationSupporting(_ supporting:UITextPasteConfigurationSupporting,combineItemAttributedStrings strings:[NSAttributedString],for textRange:UITextRange) -> NSAttributedString {
        let result = NSMutableAttributedString(string:"")
        for string in strings {
            let part = NSMutableAttributedString(string:string.string)
            string.enumerateAttributes(in:NSRange(location:0,length:string.length)) { attrs,span,_ in
                // UIKit supplies typing attributes for plain strings. Foreign
                // RTF has no zoom tag and already describes document-sized fonts.
                let style = attrs[.font] == nil ? self.style(self.typingAttributes) : self.style(attrs,untaggedZoom:1)
                part.setAttributes(self.attributes(style),range:span)
            }
            result.append(part)
        }
        return result
    }

    private static var configuration: UITextFormattingViewController.Configuration {
        .init(groups:[.group([.component(.fontPicker,.regular),.component(.fontPointSize,.regular),
                              .component(.fontAttributes,.regular)]),
                      .group([.component(.textColor,.regular)])])
    }

    private static func rgba(_ color:UIColor) -> UInt32 {
        let resolved = color.resolvedColor(with:UITraitCollection(userInterfaceStyle:.light))
        return TextStyle.packedColor(resolved.cgColor) ?? 0x191919ff
    }
    private func attributes(_ style:TextStyle,zoom:CGFloat? = nil) -> [NSAttributedString.Key:Any] {
        let zoom = zoom ?? displayZoom, size = style.pointSize*objectScale*zoom
        let requested = UIFont(name:style.fontName,size:size)
        let font = requested ?? UIFont(name:TextStyle().fontName,size:size) ?? .systemFont(ofSize:size)
        let p = NSMutableParagraphStyle()
        if !naturalLines { p.minimumLineHeight = 26*size/18; p.maximumLineHeight = p.minimumLineHeight }
        var attrs:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:UIColor(cgColor:style.color(inheriting:ink)),.paragraphStyle:p,zoomKey:zoom]
        if style.underline == true { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if requested == nil { attrs[missingFontKey] = style.fontName }
        return attrs
    }
    private func style(_ attrs:[NSAttributedString.Key:Any],untaggedZoom:CGFloat? = nil) -> TextStyle {
        let font = attrs[.font] as? UIFont
        let scale = objectScale*((attrs[zoomKey] as? NSNumber)?.doubleValue ?? untaggedZoom ?? displayZoom)
        let color = (attrs[.foregroundColor] as? UIColor).map(Self.rgba) ?? inheritedRGBA
        return TextStyle(fontName:attrs[missingFontKey] as? String ?? font?.fontName ?? TextStyle().fontName,
                         pointSize:min(512,max(1,(font?.pointSize ?? 18*scale)/scale)),rgba:color == inheritedRGBA ? nil : color,
                         underline:((attrs[.underlineStyle] as? NSNumber)?.intValue ?? 0) != 0)
    }
    var styleRuns: [TextStyleRun]? {
        var result = [TextStyleRun]()
        textStorage.enumerateAttributes(in:NSRange(location:0,length:textStorage.length)) { attrs,range,_ in
            let style = self.style(attrs)
            if result.last?.style == style { result[result.count-1].length += range.length }
            else { result.append(TextStyleRun(length:range.length,style:style)) }
        }
        return result.isEmpty || (result.count == 1 && result[0].style == TextStyle()) ? nil : result
    }
    var placeholderRuns:[TextStyleRun] { [TextStyleRun(length:1,style:style(typingAttributes))] }

    /// The enclosing view counter-scales its bounds. TextKit therefore shapes
    /// glyphs, draws selection handles and places the caret at native screen resolution.
    func redisplay(at zoom:CGFloat,natural:Bool) {
        guard markedTextRange == nil, zoom > 0, abs(zoom-displayZoom)>0.00001 || naturalLines != natural else { return }
        let selected = selectedRange, insertion = style(typingAttributes)
        var spans = [(NSRange,TextStyle)]()
        textStorage.enumerateAttributes(in:NSRange(location:0,length:textStorage.length)) { attrs,r,_ in spans.append((r,self.style(attrs))) }
        displayZoom = zoom; naturalLines = natural
        updateInsets()
        textStorage.beginEditing()
        for (range,style) in spans { textStorage.setAttributes(attributes(style),range:range) }
        textStorage.endEditing()
        selectedRange = selected; typingAttributes = attributes(insertion)
        updateLineHeights()
    }

    func state(angle:Double,width:Double) -> InlineTextState {
        let location = min(selectedRange.location,textStorage.length)
        let range = NSRange(location:location,length:min(selectedRange.length,textStorage.length-location))
        var styles = [TextStyle]()
        if range.length > 0 {
            textStorage.enumerateAttributes(in:range) { attrs,_,_ in styles.append(self.style(attrs)) }
        } else { styles = [style(typingAttributes)] }
        let first = styles.first ?? TextStyle()
        let color = first.rgba ?? inheritedRGBA
        return InlineTextState(selectedCharacters:(textStorage.string as NSString).substring(with:range).count,
                               fontName:styles.allSatisfy { $0.fontName == first.fontName } ? first.fontName : nil,
                               pointSize:styles.allSatisfy { $0.pointSize == first.pointSize } ? first.pointSize*objectScale : nil,
                               rgba:styles.allSatisfy { ($0.rgba ?? inheritedRGBA) == color } ? color : nil,
                               angle:angle,width:width)
    }
    func selectWord(at point:CGPoint) {
        guard let position = closestPosition(to:point) else { return }
        if let word = tokenizer.rangeEnclosingPosition(position,with:.word,inDirection:UITextDirection.storage(.forward)) {
            selectedTextRange = word
        } else if textStorage.length > 0 {
            let index = min(textStorage.length-1,offset(from:beginningOfDocument,to:position))
            selectedRange = (textStorage.string as NSString).rangeOfComposedCharacterSequence(at:index)
        }
        statusChanged()
    }

    func updateLineHeights() {
        guard !naturalLines, markedTextRange == nil, textStorage.length > 0 else { return }
        let ranges = TextBoxLayout.paragraphRanges(in:textStorage.string as NSString)
        let typing = typingAttributes
        var changes = [(NSRange,NSParagraphStyle)]()
        for (i,range) in ranges.enumerated() {
            let end = i+1 < ranges.count ? ranges[i+1].location : textStorage.length
            guard end > range.location else { continue }
            let sample = range.length == 0 ? NSRange(location:range.location,length:1) : range
            var largest:CGFloat = 0
            textStorage.enumerateAttribute(.font,in:sample) { value,_,_ in largest = max(largest,(value as? UIFont)?.pointSize ?? 18*objectScale*displayZoom) }
            let height = 26*largest/18
            let full = NSRange(location:range.location,length:end-range.location)
            var effective = NSRange()
            if let prior = textStorage.attribute(.paragraphStyle,at:range.location,longestEffectiveRange:&effective,in:full) as? NSParagraphStyle,
               effective == full, prior.minimumLineHeight == height && prior.maximumLineHeight == height { continue }
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = height; p.maximumLineHeight = height
            changes.append((full,p))
        }
        guard !changes.isEmpty else { return }
        textStorage.beginEditing()
        for (range,p) in changes { textStorage.addAttribute(.paragraphStyle,value:p,range:range) }
        textStorage.endEditing()
        typingAttributes = typing
    }

    func apply(_ change:(inout TextStyle)->Void) {
        if markedTextRange != nil { unmarkText() }
        redisplay(at:displayZoom,natural:true)
        let all = NSRange(location:0,length:textStorage.length)
        let requested = formatPanel == nil ? selectedRange : formatSelection
        let start = min(requested.location,all.length)
        let selection = NSRange(location:start,length:min(requested.length,all.length-start))
        if formatPanel != nil { formatSelection = selection }
        var next = style(typingAttributes)
        change(&next)
        if selection.length == 0 {
            typingAttributes = attributes(next)
            formatChanged(); statusChanged()
            return
        }
        var edits = [(NSRange,TextStyle)]()
        textStorage.enumerateAttributes(in:selection) { attrs,r,_ in
            var current = self.style(attrs); change(&current); edits.append((r,current))
        }
        textStorage.beginEditing()
        for (r,style) in edits { textStorage.setAttributes(attributes(style),range:r) }
        textStorage.endEditing()
        selectedRange = selection
        typingAttributes = attributes(next)
        updateLineHeights(); formatChanged(); statusChanged()
    }

    func showFormat(from presenter:UIViewController,selection:NSRange? = nil) {
        guard formatPanel == nil, presenter.presentedViewController == nil else { return }
        let panel = UITextFormattingViewController(configuration:Self.configuration)
        formatSelection = selection ?? selectedRange
        selectedRange = formatSelection
        formatPanel = panel; panel.delegate = self
        updateDescriptor(panel)
        panel.modalPresentationStyle = .popover
        panel.popoverPresentationController?.sourceView = self
        panel.popoverPresentationController?.sourceRect = caretRect(for:selectedTextRange?.start ?? beginningOfDocument)
        panel.popoverPresentationController?.delegate = self
        presenter.present(panel,animated:true)
    }
    func textFormattingViewController(_ viewController:UITextFormattingViewController,didChangeValue change:UITextFormattingViewController.ChangeValue) {
        switch change {
        case .font(let font): apply { $0.fontName = font.fontName }
        case .fontSize(let value): setSize(value)
        case .increaseFontSize: apply { $0.pointSize = min(512,$0.pointSize+1/objectScale) }
        case .decreaseFontSize: apply { $0.pointSize = max(1,$0.pointSize-1/objectScale) }
        case .textColor(let color):
            let rgba = Self.rgba(color); apply { $0.rgba = rgba == inheritedRGBA ? nil : rgba }
        default: return
        }
        updateDescriptor(viewController)
    }
    private func updateDescriptor(_ controller:UITextFormattingViewController) {
        if formatSelection.length > 0 {
            let canonical = documentText(in:formatSelection)
            controller.formattingDescriptor = .init(string:canonical,range:NSRange(location:0,length:canonical.length))
        } else {
            controller.formattingDescriptor = .init(attributes:attributes(style(typingAttributes),zoom:1))
        }
    }
    func setColor(_ color:InkColor) {
        setRGBA(Self.rgba(UIColor(cgColor:color.fillColor)))
    }
    func setRGBA(_ value:UInt32) {
        apply { $0.rgba = value == inheritedRGBA ? nil : value }
    }
    func setSize(_ value:Double) { apply { $0.pointSize = min(512,max(1,value/objectScale)) } }
    func textFormattingDidFinish(_ viewController:UITextFormattingViewController) { formatPanel = nil; becomeFirstResponder() }
    func presentationControllerDidDismiss(_ presentationController:UIPresentationController) { formatPanel = nil; becomeFirstResponder() }
}
#endif
