#if canImport(UIKit)
import DocumentCore
import ImageEngine
import UIKit
import UniformTypeIdentifiers

final class ImageSurface: UIView, UIDropInteractionDelegate {
    var lockedRefs = Set<LayerRef>()
    var appearanceChanged: (CGRect) -> Void = { _ in }
    weak var contentHost: UIView?
    var displayedLayers: [(LayerRef,CALayer)] { entries.map { (LayerRef(.image,$0.object.id),$0.view.layer) } }
    var url: (String) -> URL? = { _ in nil }
    var tapObject: (PageImage?,Point) -> Void = { _,_ in }
    var move: (PageImage,Point) -> Void = { _,_ in }
    var drop: (ImageSource,Point) -> Void = { _,_ in }
    var failure: (String) -> Void = { _ in }
    private var entries = [(object:PageImage,view:UIImageView)]()
    private var active: (object:PageImage,view:UIImageView)?
    private var generation = UUID()
    private var density: CGFloat = 1
    private var refinement: Task<Void,Never>?
    private func pixelSide(_ object: PageImage) -> Int {
        let pixels = min(4096,max(1,ceil(max(object.frame.width,object.frame.height)*density)))
        let bucket = Int(pow(2,ceil(log2(pixels))))
        return min(bucket,max(object.resource.pixelWidth,object.resource.pixelHeight))
    }
    func setDensity(_ value: CGFloat) {
        guard value != density else { return }
        density = value
        refinement?.cancel()
        let pending = entries.filter {
            let size = $0.view.image?.size ?? .zero
            return Int(max(size.width,size.height)) < pixelSide($0.object)
        }
        guard !pending.isEmpty else { return }
        refinement = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds:120_000_000)
                guard let self else { return }
                for entry in pending {
                    let object = entry.object, url = url(object.resource.hash), side = pixelSide(object)
                    let bitmap = try await Task.detached { try ImageSource.read(object,url:url,longestSide:side) }.value
                    try Task.checkCancellation()
                    entry.view.image = UIImage(cgImage:bitmap)
                    appearanceChanged(entry.view.frame)
                }
            } catch is CancellationError {} catch {
                if !Task.isCancelled { self?.failure(error.localizedDescription) }
            }
        }
    }
    var editing = false {
        didSet {
            isUserInteractionEnabled = editing
            isAccessibilityElement = editing
            if !editing { cancelDrag() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        addInteraction(UIDropInteraction(delegate:self))
        let tap = UITapGestureRecognizer(target:self,action:#selector(tapped))
        let pan = PageDragGesture(target:self,action:#selector(dragged))
        pan.maximumNumberOfTouches = 1
        tap.require(toFail:pan)
        addGestureRecognizer(tap)
        addGestureRecognizer(pan)
    }
    required init?(coder:NSCoder) { fatalError("Programmatic view") }

    func clear() {
        refinement?.cancel(); refinement = nil
        generation = UUID()
        active = nil
        entries.forEach { $0.view.removeFromSuperview() }
        entries.removeAll()
        accessibilityValue = String(localized: "图片 0 张")
    }
    private func describe(_ objects: [PageImage]) -> String {
        if objects.count == 1, let f = objects.first?.frame {
            return String(format:String(localized: "图片 1 张，%.1f × %.1f pt"),f.width,f.height)
        }
        return String(localized: "图片 \(objects.count) 张")
    }
    @discardableResult
    func display(_ objects: [PageImage]) async throws -> Bool {
        guard entries.map({ $0.object }) != objects else { accessibilityValue = describe(objects); return false }
        let requests = objects.map { (object:$0,url:url($0.resource.hash),side:pixelSide($0)) }
        let bitmaps = try await Task.detached(priority:.userInitiated) {
            try requests.map { try ImageSource.read($0.object,url:$0.url,longestSide:$0.side) }
        }.value
        try Task.checkCancellation()
        clear()
        for (object,image) in zip(objects,bitmaps) {
            let v = UIImageView(image:UIImage(cgImage:image))
            let f = object.frame
            v.frame = CGRect(x:f.x,y:f.y,width:f.width,height:f.height)
            v.transform = CGAffineTransform(rotationAngle:object.rotation ?? 0)
            v.isUserInteractionEnabled = false
            (contentHost ?? self).addSubview(v)
            entries.append((object,v))
        }
        accessibilityValue = describe(objects)
        return true
    }
    private func hit(_ p: CGPoint) -> (object:PageImage,view:UIImageView)? { entries.last { $0.view.bounds.contains($0.view.convert(p,from:self)) } }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let p = gesture.location(in:self)
        let target = hit(p)?.object
        if let target, lockedRefs.contains(LayerRef(.image,target.id)) { return }
        tapObject(target,Point(p.x,p.y))
    }
    private func reposition(_ image: UIImageView,to origin: CGPoint) {
        let old = image.frame
        image.center = CGPoint(x:origin.x+image.bounds.midX,y:origin.y+image.bounds.midY)
        appearanceChanged(old.union(image.frame))
    }
    private func cancelDrag() {
        if let active { reposition(active.view,to:CGPoint(x:active.object.frame.x,y:active.object.frame.y)) }
        active = nil
    }
    @objc private func dragged(_ gesture: PageDragGesture) {
        guard let start = gesture.contact else { cancelDrag(); return }
        if gesture.state == .began { active = hit(start) }
        guard let active, !lockedRefs.contains(LayerRef(.image,active.object.id)) else { return }
        let f = active.object.frame, p = gesture.location(in:self)
        let point = f.draggedOrigin(by:Point(p.x-start.x,p.y-start.y),rotation:active.object.rotation,width:bounds.width,height:bounds.height)
        switch gesture.state {
        case .began,.changed: reposition(active.view,to:CGPoint(x:point.x,y:point.y))
        case .ended:
            cancelDrag()
            if point != Point(f.x,f.y) { move(active.object,point) }
        default: cancelDrag()
        }
    }

    private func imageType(_ provider: NSItemProvider) -> String? {
        [UTType.png.identifier,UTType.jpeg.identifier].first { provider.hasItemConformingToTypeIdentifier($0) }
    }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        editing && session.items.count==1 && session.items.first.flatMap { imageType($0.itemProvider) } != nil
    }
    func dropInteraction(_ interaction: UIDropInteraction,sessionDidUpdate session: UIDropSession) -> UIDropProposal { UIDropProposal(operation:.copy) }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        guard let item = session.items.first?.itemProvider, let type = imageType(item) else { return }
        let p = session.location(in:self), token = generation
        item.loadFileRepresentation(forTypeIdentifier:type) { [weak self] url,error in
            let result = Result {
                if let error { throw error }
                guard let url else { throw NoteError.invalid("拖入的图片无法读取") }
                return try ImageSource(url)
            }
            Task { @MainActor in
                guard let self, self.generation==token else { return }
                do { self.drop(try result.get(),Point(p.x,p.y)) }
                catch { self.failure(error.localizedDescription) }
            }
        }
    }
}
#endif
