#if canImport(UIKit)
import DocumentCore
import UIKit

/// A temporary page-space selection. Only the final translation enters document history.
final class ObjectDragSurface: UIView {
    private let originalFrame: CGRect
    private let placements: [(layer: CALayer, position: CGPoint)]
    var appearanceChanged: (CGRect) -> Void = { _ in }
    private let move: (Point) -> Void

    init(selection: ObjectSelection, layers: [CALayer], move: @escaping (Point) -> Void) {
        let frame = selection.bounds
        originalFrame = CGRect(x:frame.x,y:frame.y,width:frame.width,height:frame.height)
        placements = layers.map { ($0,$0.position) }
        self.move = move
        super.init(frame:originalFrame)
        backgroundColor = .clear
        layer.borderColor = UIColor.systemBlue.cgColor
        layer.borderWidth = 1
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "拖动所选对象")
        accessibilityIdentifier = "object-drag-selection"
        let pan = PageDragGesture(target:self,action:#selector(dragged))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    override func willMove(toSuperview newSuperview: UIView?) {
        if newSuperview == nil { superview?.isAccessibilityElement = true }
        else { newSuperview?.isAccessibilityElement = false }
        super.willMove(toSuperview:newSuperview)
    }

    private func preview(_ delta: Point) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (layer,position) in placements { layer.position = CGPoint(x:position.x+delta.x,y:position.y+delta.y) }
        let previous = frame
        frame = originalFrame.offsetBy(dx:delta.x,dy:delta.y)
        appearanceChanged(previous.union(frame))
        CATransaction.commit()
    }

    func cancel() {
        preview(Point(0,0))
        removeFromSuperview()
    }

    @objc private func dragged(_ pan: PageDragGesture) {
        guard let page = superview, let start = pan.contact else { return }
        let now = pan.location(in:page)
        let x = now.x-originalFrame.minX-start.x, y = now.y-originalFrame.minY-start.y
        let delta = Point(min(max(0,page.bounds.width-originalFrame.maxX),max(min(0,-originalFrame.minX),x)),
                          min(max(0,page.bounds.height-originalFrame.maxY),max(min(0,-originalFrame.minY),y)))
        switch pan.state {
        case .began,.changed: preview(delta)
        case .ended:
            cancel()
            if delta != Point(0,0) { move(delta) }
        default: preview(Point(0,0))
        }
    }
}
#endif
