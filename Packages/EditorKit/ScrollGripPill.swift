#if canImport(UIKit)
import UIKit

/// The visible part of a document navigation handle. Its owner provides the larger touch target.
public final class ScrollGripPill: UIView {
    private let mark = UIView()
    public static let length:CGFloat = 56
    public static let thickness:CGFloat = 14
    public var engaged = false {
        didSet { backgroundColor = engaged ? .systemBlue : .secondaryLabel }
    }

    public override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled = false
        backgroundColor = .secondaryLabel
        mark.backgroundColor = .systemBackground
        mark.layer.cornerRadius = 1.5
        addSubview(mark)
    }

    required init?(coder:NSCoder) { fatalError("Programmatic grip") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height,bounds.width)/2
        let horizontal = bounds.width > bounds.height
        mark.bounds = CGRect(origin:.zero,size:horizontal ? CGSize(width:18,height:3) : CGSize(width:3,height:18))
        mark.center = CGPoint(x:bounds.midX,y:bounds.midY)
    }
}
#endif
