#if canImport(UIKit)
import UIKit

/// Screen-point chrome around the text box currently being edited. The native
/// text view stays first responder inside; the top capsule, side dots and the
/// capsule's system context menu are separate object hit regions. Nothing here
/// draws a fake menu or owns text input.
final class InlineBoxFrame: UIView, UIContextMenuInteractionDelegate {
    enum Grip { case left, right }
    let editor:InlineTextField
    var drag:((Grip,UIPanGestureRecognizer)->Void)?
    var move:((UIPanGestureRecognizer)->Void)?
    var menu:(()->UIMenu?)?
    var menuVisibility:((Bool)->Void)?
    private let outline = CAShapeLayer()
    private let placeholder = UILabel()
    private let moveButton = UIButton(type:.custom)
    private let capsule = UIView()
    private let grip = UIView()
    private let leftButton = UIButton(type:.custom), rightButton = UIButton(type:.custom)
    private let leftDot = UIView(), rightDot = UIView()
    private var insideTop = false
    init(editor:InlineTextField) {
        self.editor = editor
        super.init(frame:.zero)
        backgroundColor = .clear
        clipsToBounds = false
        addSubview(editor)
        outline.fillColor = nil
        outline.strokeColor = UIColor.label.withAlphaComponent(0.30).cgColor
        outline.lineWidth = 1
        outline.actions = ["path":NSNull(),"position":NSNull(),"bounds":NSNull()]
        layer.addSublayer(outline)
        placeholder.text = String(localized: "输入文字"); placeholder.textColor = .placeholderText
        placeholder.isUserInteractionEnabled = false; placeholder.isAccessibilityElement = false
        addSubview(placeholder)

        moveButton.backgroundColor = .clear
        moveButton.accessibilityLabel = String(localized: "移动文字框")
        moveButton.accessibilityHint = String(localized: "拖动移动整个文字框；长按打开对象菜单")
        moveButton.accessibilityTraits = .button
        moveButton.isAccessibilityElement = true
        moveButton.isPointerInteractionEnabled = true
        capsule.backgroundColor = .secondarySystemFill
        capsule.layer.cornerRadius = 7
        capsule.layer.borderWidth = 0.5
        capsule.layer.borderColor = UIColor.separator.cgColor
        capsule.isUserInteractionEnabled = false
        moveButton.addSubview(capsule)
        for _ in 0..<3 {
            let bar = UIView()
            bar.backgroundColor = .secondaryLabel
            bar.layer.cornerRadius = 1
            grip.addSubview(bar)
        }
        grip.isUserInteractionEnabled = false
        capsule.addSubview(grip)
        let movePan = PageDragGesture(target:self,action:#selector(pannedMove))
        moveButton.addGestureRecognizer(movePan)
        moveButton.addInteraction(UIContextMenuInteraction(delegate:self))
        addSubview(moveButton)

        for (button,dot,name) in [(leftButton,leftDot,String(localized: "调整文字框左边缘")),(rightButton,rightDot,String(localized: "调整文字框右边缘"))] {
            button.backgroundColor = .clear
            button.clipsToBounds = false
            button.accessibilityLabel = name
            button.accessibilityHint = String(localized: "向左或向右拖动，文字将重新换行")
            button.accessibilityTraits = .button
            button.isAccessibilityElement = true
            button.isPointerInteractionEnabled = true
            dot.backgroundColor = .systemBlue
            dot.layer.cornerRadius = 6
            dot.layer.borderWidth = 2
            dot.layer.borderColor = UIColor.systemBackground.cgColor
            dot.isUserInteractionEnabled = false
            dot.isAccessibilityElement = false
            button.addSubview(dot)
            let pan = PageDragGesture(target:self,action:#selector(pannedResize))
            pan.maximumNumberOfTouches = 1
            button.addGestureRecognizer(pan)
            addSubview(button)
        }
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }
    func update(screenWidth:CGFloat,screenHeight:CGFloat,insideTop:Bool) {
        self.insideTop = insideTop
        bounds.size = CGSize(width:screenWidth,height:screenHeight)
        editor.frame = bounds
        outline.frame = bounds
        outline.path = UIBezierPath(roundedRect:bounds,cornerRadius:2.5).cgPath
        placeholder.isHidden = editor.hasText
        placeholder.font = editor.typingAttributes[.font] as? UIFont
        placeholder.frame = bounds.inset(by:editor.textContainerInset)
        placeholder.numberOfLines = 1; placeholder.sizeToFit()
        placeholder.frame.origin = CGPoint(x:editor.textContainerInset.left,y:editor.textContainerInset.top)
        let top:CGFloat = insideTop ? 12 : -10
        moveButton.bounds.size = CGSize(width:44,height:44)
        moveButton.center = CGPoint(x:bounds.midX,y:top)
        capsule.bounds.size = CGSize(width:36,height:14)
        capsule.center = CGPoint(x:22,y:22)
        grip.bounds.size = CGSize(width:18,height:10)
        grip.center = CGPoint(x:18,y:7)
        for (index,bar) in grip.subviews.enumerated() {
            bar.bounds.size = CGSize(width:1.6,height:7)
            bar.center = CGPoint(x:3+CGFloat(index)*6,y:5)
        }
        for (button,dot,isLeft) in [(leftButton,leftDot,true),(rightButton,rightDot,false)] {
            button.bounds.size = CGSize(width:44,height:44)
            button.center = CGPoint(x:isLeft ? 22 : bounds.width-22,y:bounds.midY)
            dot.bounds.size = CGSize(width:12,height:12)
            dot.center = CGPoint(x:isLeft ? 0 : 44,y:22)
        }
    }
    override func hitTest(_ point:CGPoint,with event:UIEvent?) -> UIView? {
        guard !isHidden,isUserInteractionEnabled,alpha > 0.01 else { return nil }
        // The point is already in this view's bounds coordinate.
        for button in [moveButton,leftButton,rightButton] where button.frame.contains(point) {
            return button
        }
        return super.hitTest(point,with:event)
    }
    func contextMenuInteraction(_ interaction:UIContextMenuInteraction,
                                configurationForMenuAtLocation location:CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = menu?() else { return nil }
        return UIContextMenuConfiguration(identifier:nil,previewProvider:nil) { _ in menu }
    }
    func contextMenuInteraction(_ interaction:UIContextMenuInteraction,
                                willDisplayMenuFor configuration:UIContextMenuConfiguration,
                                animator:UIContextMenuInteractionAnimating?) {
        menuVisibility?(true)
    }
    func contextMenuInteraction(_ interaction:UIContextMenuInteraction,
                                willEndFor configuration:UIContextMenuConfiguration,
                                animator:UIContextMenuInteractionAnimating?) {
        animator?.addCompletion { [weak self] in self?.menuVisibility?(false) }
    }
    @objc private func pannedMove(_ gesture:UIPanGestureRecognizer) { move?(gesture) }
    @objc private func pannedResize(_ gesture:UIPanGestureRecognizer) {
        drag?(gesture.view === leftButton ? .left : .right,gesture)
    }
}
#endif
