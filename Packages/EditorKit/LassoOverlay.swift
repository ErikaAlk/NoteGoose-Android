#if canImport(UIKit)
import DocumentCore
import ObjectEngine
import InkGeometry
import TextEngine
import UIKit

/// Tracks one page-space gesture. No preview mutates the committed ink.
final class LassoOverlay: UIView {
    var lockedRefs = Set<LayerRef>()
    var move: ([LayerRef], Point) -> Void = { _,_ in }
    var began: () -> Void = {}
    var selectionChanged: (Int) -> Void = { _ in }
    private var objects = [PageObject]()
    private var index = PageObjectLasso([])
    private(set) var selected = [LayerRef]()
    private(set) var colors = Set<InkColor>()
    private(set) var selectionBox = CGRect.null
    private(set) var transformBounds = CGRect.null
    private let contour = CAShapeLayer(), highlight = CAShapeLayer(), frameLayer = CAShapeLayer()
    private var vertices = [CGPoint](), trail = [CGPoint]()
    private var touch: UITouch?
    private var start = CGPoint.zero, dragging = false

    override init(frame: CGRect) {
        super.init(frame:frame)
        isMultipleTouchEnabled = true
        isOpaque = false
        backgroundColor = .clear
        for shape in [highlight, frameLayer, contour] { layer.addSublayer(shape) }
        highlight.fillColor = UIColor.systemBlue.withAlphaComponent(0.15).cgColor
        for shape in [frameLayer, contour] {
            shape.strokeColor = UIColor.systemBlue.cgColor
            shape.lineWidth = 1.5; shape.lineDashPattern = [5,3]
            shape.fillColor = UIColor.systemBlue.withAlphaComponent(0.07).cgColor
        }
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func load(_ objects: [PageObject]) {
        reset()
        self.objects = objects
        index = PageObjectLasso(objects)
    }

    func reset() {
        touch = nil; dragging = false
        vertices.removeAll(); trail.removeAll(); contour.path = nil
        selected.removeAll(); colors.removeAll(); selectionBox = .null; transformBounds = .null
        highlight.path = nil; frameLayer.path = nil
        preview(.zero)
        selectionChanged(0)
    }

    private func showContour(_ points: [CGPoint]) {
        let path = CGMutablePath()
        if let first = points.first {
            path.move(to:first)
            for p in points.dropFirst() { path.addLine(to:p) }
            path.addEllipse(in:CGRect(x:first.x-2,y:first.y-2,width:4,height:4))
        }
        contour.path = path
    }

    private func select(_ points: [CGPoint]) {
        select(ids:index.select(in:points.map { Point($0.x,$0.y) }))
    }

    func select(ids: [LayerRef]) {
        let wanted = Set(ids)
        selected = objects.map(\.ref).filter(wanted.contains)
        vertices.removeAll(); contour.path = nil
        let ids = Set(selected), path = CGMutablePath()
        let chosen = objects.filter { ids.contains($0.ref) }
        colors = Set(chosen.flatMap { object -> [InkColor] in
            switch object {
            case .ink(let stroke): return [stroke.inkColor ?? .graphite]
            case .text(let text):
                let base = text.inkColor ?? .graphite
                guard let runs = text.styleRuns else { return [base] }
                return runs.compactMap { run in
                    guard let rgba = run.style.rgba else { return base }
                    if let preset = InkColor.presets.first(where:{ TextStyle.packedColor($0.fillColor) == rgba }) {
                        return preset
                    }
                    guard rgba & 255 == 255 else { return nil }
                    return .rgb(UInt8(rgba >> 24),UInt8((rgba >> 16) & 255),UInt8((rgba >> 8) & 255))
                }
            case .shape(let shape): return [shape.color]
            case .image: return []
            }
        })
        if let bounds = try? ObjectSelection(chosen).bounds {
            transformBounds = CGRect(x:bounds.x,y:bounds.y,width:bounds.width,height:bounds.height)
        } else { transformBounds = .null }
        for object in chosen {
            path.addPath(PageObjectLasso.selectionPath(object))
        }
        selectionBox = path.boundingBoxOfPath
        highlight.path = path
        frameLayer.path = selected.isEmpty ? nil : CGPath(rect:selectionBox.insetBy(dx:-4,dy:-4),transform:nil)
        selectionChanged(selected.count)
    }

    private func offset(to p: CGPoint) -> CGPoint {
        // Keep the group on its originating page, including strokes already clipped at an edge.
        CGPoint(x:min(max(0,bounds.maxX-selectionBox.maxX),max(min(0,-selectionBox.minX),p.x-start.x)),
                y:min(max(0,bounds.maxY-selectionBox.maxY),max(min(0,-selectionBox.minY),p.y-start.y)))
    }

    private func preview(_ delta: CGPoint) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let transform = CGAffineTransform(translationX:delta.x,y:delta.y)
        highlight.setAffineTransform(transform); frameLayer.setAffineTransform(transform)
        CATransaction.commit()
    }

    func previewScale(_ factor:CGFloat,about center:CGPoint) {
        let transform = CGAffineTransform(translationX:center.x,y:center.y).scaledBy(x:factor,y:factor)
            .translatedBy(x:-center.x,y:-center.y)
        highlight.setAffineTransform(transform); frameLayer.setAffineTransform(transform)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touch == nil, touches.count == 1, let t = touches.first, t.type == .direct || t.type == .pencil else { reset(); return }
        began()
        touch = t; start = t.preciseLocation(in:self); trail = [start]
        if !lockedRefs.isDisjoint(with:selected), selectionBox.insetBy(dx:-6,dy:-6).contains(start) {
            touch = nil
            return
        }
        dragging = !selected.isEmpty && selectionBox.insetBy(dx:-6,dy:-6).contains(start)
        if !dragging && !selected.isEmpty { select([]) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        if dragging { preview(offset(to:touch.preciseLocation(in:self))); return }
        for sample in event?.coalescedTouches(for:touch) ?? [touch] {
            let p = sample.preciseLocation(in:self)
            if let last = trail.last, hypot(p.x-last.x,p.y-last.y) >= 1 { trail.append(p) }
        }
        showContour(vertices + trail)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        let end = touch.preciseLocation(in:self)
        self.touch = nil
        if dragging {
            let delta = offset(to:end), ids = selected
            dragging = false
            if hypot(delta.x,delta.y) >= 1 { reset(); move(ids,Point(delta.x,delta.y)) }
            else { preview(.zero) }
        } else if trail.contains(where:{ hypot($0.x-start.x,$0.y-start.y) > 3 }) || hypot(end.x-start.x,end.y-start.y) > 3 {
            select(vertices + trail + [end])
        } else if let first = vertices.first, vertices.count >= 3, hypot(end.x-first.x,end.y-first.y) <= 10 {
            select(vertices)
        } else {
            vertices.append(end); showContour(vertices)
        }
        trail.removeAll()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { reset() }
}
#endif
