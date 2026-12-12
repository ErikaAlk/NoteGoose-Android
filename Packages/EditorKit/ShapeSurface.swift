#if canImport(UIKit)
import ObjectEngine
import DocumentCore
import InkGeometry
import UIKit

final class ShapeSurface: UIView {
    var lockedRefs = Set<LayerRef>()
    var appearanceChanged: (CGRect) -> Void = { _ in }
    weak var contentHost: UIView?
    var displayedLayers: [(LayerRef,CALayer)] { outlines.map { (LayerRef(.shape,$0.key),$0.value) } }
    var commit: (PageShape?, PageShape) -> Void = { _,_ in }
    var select: (PageShape) -> Void = { _ in }
    var kind: ShapeKind? {
        didSet {
            guard oldValue != kind else { return }
            isUserInteractionEnabled = kind != nil
            isAccessibilityElement = kind != nil
            discardPreview()
        }
    }
    private let guide = RulerGuide()
    private var movingRulerFrom: Point?
    var rulerDegrees: Double? {
        didSet {
            guard rulerDegrees != oldValue else { return }
            discardPreview()
            updateGuide()
        }
    }
    private func updateGuide() {
        guide.refresh(in:bounds,degrees:rulerDegrees,density:density,screenScale:window?.screen.scale ?? 1)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        updateGuide()
    }
    private var objects = [PageShape]()
    private var outlines = [UUID:CAShapeLayer]()
    private let preview = CAShapeLayer()
    private var moving: PageShape?
    private var candidateID = UUID()
    var density: CGFloat = 1 {
        didSet {
            guard density != oldValue else { return }
            outlines.values.forEach { $0.contentsScale = density }
            preview.contentsScale = density
            updateGuide()
        }
    }

    override init(frame: CGRect) {
        super.init(frame:frame)
        layer.addSublayer(guide.body)
        clipsToBounds = true
        isUserInteractionEnabled = false
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapped))
        let pan = PageDragGesture(target:self,action:#selector(dragged))
        pan.maximumNumberOfTouches = 1
        tap.require(toFail:pan)
        addGestureRecognizer(tap)
        addGestureRecognizer(pan)
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    private func configure(_ layer: CAShapeLayer, _ shape: PageShape) {
        layer.contentsScale = density
        layer.path = ShapeDrawing.path(shape)
        layer.strokeColor = shape.color.fillColor
        layer.fillColor = nil
        layer.lineWidth = shape.lineWidth
        layer.lineJoin = .round
        layer.lineCap = .round
    }

    func display(_ shapes: [PageShape]) {
        accessibilityValue = shapes.map { s in
            String(format:"%@ (%.1f, %.1f) → (%.1f, %.1f)",s.kind.title,s.start.x,s.start.y,s.end.x,s.end.y)
        }.joined(separator:"；")
        guard shapes != objects else { return }
        discardPreview()
        outlines.values.forEach { $0.removeFromSuperlayer() }
        outlines.removeAll()
        objects = shapes
        for shape in shapes {
            let outline = CAShapeLayer()
            configure(outline,shape)
            (contentHost ?? self).layer.addSublayer(outline)
            outlines[shape.id] = outline
        }
    }

    private func hit(_ p: CGPoint) -> PageShape? {
        let zoom = max(0.01,density/(window?.screen.scale ?? 1))
        return objects.last { ShapeDrawing.hits($0,at:p,tolerance:8/zoom) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let p = gesture.location(in:self)
        if rulerDegrees != nil {
            guide.place(Point(p.x,p.y))
            updateGuide()
        } else if let target = hit(p), !lockedRefs.contains(LayerRef(.shape,target.id)) { select(target) }
    }

    private func show(_ shape: PageShape,hidden: Bool) {
        guard let layer = outlines[shape.id] else { return }
        layer.isHidden = hidden
        if let box = layer.path?.boundingBoxOfPath { appearanceChanged(box.insetBy(dx:-shape.lineWidth,dy:-shape.lineWidth)) }
    }

    private func discardPreview() {
        if let moving { show(moving,hidden:false) }
        moving = nil
        movingRulerFrom = nil
        preview.removeFromSuperlayer()
    }

    @objc private func dragged(_ gesture: PageDragGesture) {
        guard let kind, let a = gesture.contact else { discardPreview(); return }
        if rulerDegrees == nil, let target = hit(a), lockedRefs.contains(LayerRef(.shape,target.id)) { discardPreview(); return }
        if gesture.state == .began {
            movingRulerFrom = guide.touchesBody(a) ? guide.ruler?.origin : nil
            moving = rulerDegrees == nil ? hit(a) : nil
            candidateID = UUID()
            if let moving { show(moving,hidden:true) }
            layer.addSublayer(preview)
        }
        let p = gesture.location(in:self)
        if let start = movingRulerFrom {
            switch gesture.state {
            case .began,.changed,.ended:
                guide.place(Point(start.x+p.x-a.x,start.y+p.y-a.y))
            default: guide.place(start)
            }
            updateGuide()
            if gesture.state != .changed && gesture.state != .began { discardPreview() }
            return
        }
        let updated: PageShape
        if let ruler = guide.ruler {
            updated = PageShape(id:candidateID,kind:.line,start:ruler.project(Point(a.x,a.y)),end:ruler.project(Point(p.x,p.y)))
        } else if let moving {
            let box = ShapeDrawing.path(moving).boundingBoxOfPath.insetBy(dx:-moving.lineWidth/2,dy:-moving.lineWidth/2)
            let dx = max(-box.minX,min(bounds.width-box.maxX,p.x-a.x))
            let dy = max(-box.minY,min(bounds.height-box.maxY,p.y-a.y))
            updated = moving.moved(by:Point(dx,dy))
        } else {
            func clamped(_ p: CGPoint) -> Point {
                Point(min(max(1,p.x),bounds.width-1),min(max(1,p.y),bounds.height-1))
            }
            updated = PageShape(id:candidateID,kind:kind,start:clamped(a),end:clamped(p))
        }
        switch gesture.state {
        case .began,.changed:
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            configure(preview,updated)
            CATransaction.commit()
        case .ended:
            let prior = moving
            discardPreview()
            if updated != prior, updated.start != updated.end { commit(prior,updated) }
        default: discardPreview()
        }
    }

    func clear() {
        rulerDegrees = nil
        guide.place(nil)
        discardPreview()
        display([])
    }
}
#endif
