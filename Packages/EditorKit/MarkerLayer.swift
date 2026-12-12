#if canImport(UIKit)
import UIKit

/// A vector mask exposes the multiplied backdrop only where this marker deposits ink.
/// Cache patches while the live path grows so updates inside a patch only change its mask.
@MainActor
final class MarkerLayer: CAShapeLayer {
    private let patches = CALayer()
    private let clip = CAShapeLayer()
    private var tiles = [CGRect:CALayer]()
    private var lastDensity: CGFloat = 0
    private var lastPath: CGPath?
    private var lastVisible = CGRect.null
    let pigment: CGColor

    init(pigment: CGColor) {
        self.pigment = pigment
        super.init()
        fillColor = nil
        patches.anchorPoint = .zero
        patches.mask = clip
        clip.fillColor = UIColor.black.cgColor
        addSublayer(patches)
        actions = ["path":NSNull(),"zPosition":NSNull()]
    }
    override init(layer: Any) {
        pigment = (layer as? MarkerLayer)?.pigment ?? UIColor.clear.cgColor
        super.init(layer:layer)
    }
    required init?(coder:NSCoder) { fatalError("Programmatic layer") }

    func refresh(page: CGRect, visible: CGRect, density: CGFloat, dirty: CGRect?,
                 drawBackdrop: (CGContext,CGRect) -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let viewport = visible.intersection(page)
        let current = path
        if lastDensity == density, lastVisible == viewport, current === lastPath,
           dirty.map({ !viewport.intersects($0) || current?.boundingBoxOfPath.intersects($0) == false }) ?? true { return }
        let sameMask = current === lastPath
        lastPath = current
        lastVisible = viewport
        patches.frame = page; clip.frame = page; clip.contentsScale = density
        if !sameMask { clip.path = current }
        var wanted = Set<CGRect>()
        if let current {
            let side = 192/density
            MarkerCoverage(path:current,visible:viewport,side:side).forEachTile { x,y in
                let rect = CGRect(x:CGFloat(x)*side,y:CGFloat(y)*side,width:side,height:side).intersection(page)
                wanted.insert(rect)
                if tiles[rect] != nil, lastDensity == density, dirty?.intersects(rect) != true { return }
                // A fractional viewport transform can sample transparent pixels
                // between adjacent images. Opaque one-pixel gutters share the
                // same backdrop and pigment, underneath a single stroke mask.
                let pixels = CGRect(x:x*192-1,y:y*192-1,width:194,height:194)
                let patch = pixels.applying(CGAffineTransform(scaleX:1/density,y:1/density))
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true; format.scale = 1; format.preferredRange = .standard
                let image = UIGraphicsImageRenderer(size:pixels.size,format:format).image { renderer in
                    let c = renderer.cgContext
                    c.translateBy(x:-pixels.minX,y:-pixels.minY)
                    c.scaleBy(x:density,y:density)
                    drawBackdrop(c,patch)
                    c.setBlendMode(.multiply); c.setFillColor(pigment); c.fill(patch)
                }
                let tile = tiles[rect] ?? CALayer()
                tile.frame = patch; tile.contents = image.cgImage; tile.contentsScale = density
                if tile.superlayer == nil { patches.addSublayer(tile) }
                tiles[rect] = tile
            }
        }
        for rect in tiles.keys where !wanted.contains(rect) { tiles.removeValue(forKey:rect)?.removeFromSuperlayer() }
        lastDensity = density
    }
}
#endif
