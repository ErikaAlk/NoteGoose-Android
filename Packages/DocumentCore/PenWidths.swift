import Foundation

public struct PenWidths: Sendable {
    public let range: ClosedRange<Double>
    public let step: Double
    public let presets: [Double]
    public init(marker:Bool,wide:Bool) {
        if wide {
            range = 0.1...40; step = 0.1
            presets = marker ? [4,8,12,16,24,32] : [1,2,3,4,6,8]
        } else if marker {
            range = 3...16; step = 0.25
            presets = [4,6,8,10,12,16]
        } else {
            range = 2...4; step = 0.01
            presets = [2,2.4,2.8,3.2,3.6,4]
        }
    }
    public func snapped(_ width:Double) -> Double {
        let bounded = min(range.upperBound,max(range.lowerBound,width))
        let value = range.lowerBound + ((bounded-range.lowerBound)/step).rounded()*step
        return min(range.upperBound,max(range.lowerBound,(value*100).rounded()/100))
    }
}

public extension Brush {
    static func toolbarDefault(_ kind:BrushKind?) -> Self {
        var brush = Brush(kind:kind)
        if kind != .highlighter { brush.width = 2 }
        return brush
    }
}
