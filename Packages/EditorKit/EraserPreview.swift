#if canImport(UIKit)
import DocumentCore
import InkGeometry
import UIKit

/// Changes the ink itself, so paper and objects below a cut stay visible.
@MainActor
final class EraserPreview {
    struct Sweep {
        let whole: Bool
        let radius: Double
        var points: [Point]
    }
    private var originals = [ObjectIdentifier:(CAShapeLayer,CGPath)]()
    private var glyphPieces = [UUID:[Stroke]]()

    func forgetLayers() {
        originals.removeAll()
        glyphPieces.removeAll()
    }

    func restore() -> CGRect {
        var dirty = CGRect.null
        for (layer,path) in originals.values {
            layer.path = path
            dirty = dirty.union(path.boundingBoxOfPath)
        }
        forgetLayers()
        return dirty
    }

    func apply(_ sweep:Sweep,strokes:[Stroke],layers:[CALayer],targets:[StrokeHitTarget],
               locked:Set<LayerRef>,legacy:[UUID:[HighlightGlyph]]) -> (CGRect,Set<UUID>) {
        guard !sweep.points.isEmpty, let cut = try? PartialEraser(trail:sweep.points,radius:sweep.radius) else { return (.null,[]) }
        let area = cut.bounds
        var dirty = CGRect.null, hit = Set<UUID>()
        for (index,stroke) in strokes.enumerated() {
            guard layers.indices.contains(index), targets.indices.contains(index),
                  let layer = layers[index] as? CAShapeLayer, let path = layer.path,
                  path.boundingBoxOfPath.intersects(area), !locked.contains(LayerRef(.ink,stroke.id)) else { continue }
            let remaining:CGPath
            if stroke.highlightedText != nil {
                let pieces = glyphPieces[stroke.id] ?? [stroke]
                let combined = CGMutablePath()
                var kept = [Stroke](), changed = false
                for piece in pieces {
                    let glyphs = piece.highlightGlyphs ?? legacy[stroke.id] ?? []
                    if glyphs.isEmpty {
                        // The store can still resolve this historical mark when contact ends.
                        hit.insert(stroke.id)
                    }
                    if let fragments = cut.textFragments(of:piece,glyphs:glyphs) {
                        kept += fragments; changed = true
                    } else { kept.append(piece) }
                }
                guard changed else { continue }
                for piece in kept { combined.addPath(piece.frozenPath) }
                remaining = combined
                glyphPieces[stroke.id] = kept
                dirty = dirty.union(path.boundingBoxOfPath)
            } else if sweep.whole {
                var previous = sweep.points[0]
                guard sweep.points.contains(where:{ point in
                    defer { previous = point }
                    return targets[index].hits(from:previous,to:point,radius:sweep.radius)
                }) else { continue }
                remaining = CGMutablePath()
                dirty = dirty.union(path.boundingBoxOfPath)
            } else {
                guard let result = cut.remainder(of:path) else { continue }
                remaining = result
                dirty = dirty.union(area.intersection(path.boundingBoxOfPath))
            }
            let key = ObjectIdentifier(layer)
            if originals[key] == nil { originals[key] = (layer,path) }
            layer.path = remaining
            hit.insert(stroke.id)
        }
        return (dirty,hit)
    }
}
#endif
