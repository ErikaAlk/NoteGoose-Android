#if canImport(UIKit)
import DocumentCore
import PDFEngine
import PDFTiles
import UIKit

/// A scaled crop of the current page. UIKit converts touch locations through the
/// page transform before PencilSurface captures the original samples.
@MainActor final class WritingLens: UIView {
    let paper = PageSurface()
    private let crop = UIView(), bar = UIStackView(), marker = UIView()
    private let factorButton = UIButton(type:.system)
    private var centerOnPage = CGPoint.zero
    private(set) var displayedPage: NotePage?
    private var cropRect = CGRect.zero
    private var factor: CGFloat = 2
    private var pageScale: CGFloat = 1
    var changed: () -> Void = {}
    var close: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame:frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 14; clipsToBounds = true
        layer.borderWidth = 1; layer.borderColor = UIColor.separator.cgColor
        crop.backgroundColor = .tertiarySystemFill; crop.clipsToBounds = true
        addSubview(crop); crop.addSubview(paper)
        addSubview(bar)
        bar.axis = .horizontal; bar.alignment = .center
        bar.tintColor = .label
        marker.isUserInteractionEnabled = false
        marker.isAccessibilityElement = true
        marker.accessibilityTraits = .image
        marker.accessibilityLabel = String(localized: "原页书写取景框")
        marker.accessibilityIdentifier = "writing-lens-target"
        marker.layer.borderColor = UIColor.systemBlue.cgColor
        marker.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.06)
        let grip = control(String(localized: "移动书写区域"),"arrow.up.and.down.and.arrow.left.and.right") { [weak self] in self?.advance() }
        grip.accessibilityHint = String(localized: "拖动可平移取景框，轻点移到右侧书写区域")
        grip.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pan(_:))))
        bar.addArrangedSubview(grip)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow,for:.horizontal); bar.addArrangedSubview(spacer)
        bar.addArrangedSubview(control(String(localized: "放大窗换行"),"return") { [weak self] in
            guard let self, !paper.ink.hasActiveInput else { return }
            centerOnPage = CGPoint(x:cropRect.width/2,y:centerOnPage.y+cropRect.height*0.8); changed()
        })
        bar.addArrangedSubview(control(String(localized: "下一书写区域"),"chevron.right") { [weak self] in self?.advance() })
        factorButton.accessibilityLabel = String(localized: "书写放大倍率")
        factorButton.widthAnchor.constraint(greaterThanOrEqualToConstant:48).isActive = true
        factorButton.heightAnchor.constraint(equalToConstant:44).isActive = true
        factorButton.addAction(UIAction { [weak self] _ in
            guard let self, !paper.ink.hasActiveInput else { return }
            factor = factor == 2 ? 3 : factor == 3 ? 4 : 2; changed()
        },for:.touchUpInside)
        bar.addArrangedSubview(factorButton)
        bar.addArrangedSubview(control(String(localized: "关闭书写放大窗"),"xmark") { [weak self] in self?.close() })
        // Use the visible crop, rather than the entire scaled page, for direct interaction.
        crop.isAccessibilityElement = true
        crop.accessibilityIdentifier = "writing-lens-crop"
        crop.accessibilityLabel = String(localized: "放大书写区域")
        crop.accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder:NSCoder) { fatalError("Programmatic writing lens") }

    private func control(_ label:String,_ symbol:String,action:@escaping () -> Void) -> UIButton {
        let button = UIButton(type:.system)
        button.setImage(UIImage(systemName:symbol),for:.normal); button.accessibilityLabel = label
        button.widthAnchor.constraint(equalToConstant:44).isActive = true
        button.heightAnchor.constraint(equalToConstant:44).isActive = true
        button.addAction(UIAction { _ in action() },for:.touchUpInside)
        return button
    }

    private func advance() {
        guard !paper.ink.hasActiveInput else { return }
        centerOnPage.x += cropRect.width*0.8; changed()
    }

    @objc private func pan(_ gesture:UIPanGestureRecognizer) {
        guard !paper.ink.hasActiveInput else { return }
        let delta = gesture.translation(in:self)
        centerOnPage.x += delta.x/pageScale; centerOnPage.y += delta.y/pageScale
        gesture.setTranslation(.zero,in:self); changed()
    }

    func aim(at point:CGPoint) {
        guard !paper.ink.hasActiveInput else { return }
        centerOnPage = point; changed()
    }

    func show(page:NotePage,in main:PageSurface,anchor:Point,readerScale:CGFloat,source:(String,URL)?,
              renderer:TileRenderer,load:@escaping (UUID) async throws -> PageContent) {
        guard bounds.width>0,bounds.height>44 else { return }
        if paper.ink.hasActiveInput && displayedPage == page { return }
        bar.frame = CGRect(x:8,y:0,width:bounds.width-16,height:44)
        crop.frame = CGRect(x:0,y:44,width:bounds.width,height:bounds.height-44)
        if displayedPage != page {
            finishInput()
            if displayedPage != nil { paper.recycle(); crop.addSubview(paper) }
            if let prior = displayedPage, prior.id == page.id {
                let moved = page.mapping.canonical(prior.mapping.source(Point(centerOnPage.x,centerOnPage.y)))
                centerOnPage = CGPoint(x:moved.x,y:moved.y)
            } else { centerOnPage = CGPoint(x:anchor.x,y:anchor.y) }
            displayedPage = page
            paper.bounds = CGRect(x:0,y:0,width:page.mapping.width,height:page.mapping.height)
            paper.bind(page,url:source?.1,load:load)
        }
        pageScale = readerScale
        let scale = readerScale*factor
        let w = min(paper.bounds.width,crop.bounds.width/scale), h = min(paper.bounds.height,crop.bounds.height/scale)
        let x = min(max(0,centerOnPage.x-w/2),paper.bounds.width-w)
        let y = min(max(0,centerOnPage.y-h/2),paper.bounds.height-h)
        cropRect = CGRect(x:x,y:y,width:w,height:h)
        centerOnPage = CGPoint(x:cropRect.midX,y:cropRect.midY)
        paper.transform = CGAffineTransform(scaleX:scale,y:scale)
        paper.center = CGPoint(x:crop.bounds.midX+(paper.bounds.midX-centerOnPage.x)*scale,
                               y:crop.bounds.midY+(paper.bounds.midY-centerOnPage.y)*scale)
        let density = ceil(scale*(window?.screen.scale ?? 1)*8)/8
        if !paper.covers(cropRect,at:density,annotationDensity:density) {
            paper.render(page:page,source:source,area:cropRect,density:density,annotationDensity:density,renderer:renderer)
        }
        marker.layer.borderWidth = 2/readerScale
        marker.frame = cropRect
        if marker.superview !== main { main.addSubview(marker) }
        let title = "\(Int(factor))×"
        if factorButton.title(for:.normal) != title {
            factorButton.setTitle(title,for:.normal); crop.accessibilityValue = title
        }
    }

    func finishInput() { paper.ink.finishLensInput() }

    func remove() {
        finishInput(); marker.removeFromSuperview(); paper.recycle(); removeFromSuperview()
    }
}
#endif
