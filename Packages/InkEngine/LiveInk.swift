import DocumentCore
import Foundation

/// The latest drawable geometry is also the geometry handed to persistence.
public struct LiveInk {
    public private(set) var visible: Stroke?
    private var window: FountainWindow?
    public init() {}

    public mutating func update(_ samples: [Sample], brush: Brush, color: InkColor,
                                lifting: Bool, pointTolerance: Double) throws {
        if lifting, !brush.usesEndpointLine, let visible, let last = visible.raw.last, samples.count >= visible.raw.count,
           samples.dropFirst(visible.raw.count).allSatisfy({
               hypot($0.point.x-last.point.x,$0.point.y-last.point.y) <= pointTolerance
           }) {
            // A stationary Pencil press may receive its first real force on lift.
            // A pressure release must never shrink the ink already deposited.
            guard brush.kind == .fountain, brush.version >= 7, last.altitude != nil,
                  visible.center.count == 1 else { return }
            let tail = samples.dropFirst(visible.raw.count)
            if !Self.hasStationaryPressure(tail, at:samples[0].point) {
                let peak = visible.raw.compactMap(\.pressure).max() ?? -1
                guard tail.contains(where:{ ($0.pressure ?? -1) > peak }) else { return }
            }
        }
        if brush.kind == .fountain, brush.version >= 5, brush.smoothing > 0 {
            if window?.smoothing != brush.smoothing || !isKnownUniquelyReferenced(&window) {
                window = try FountainWindow(smoothing:brush.smoothing)
            }
        } else { window = nil }
        do {
            visible = try NativePenModel().stroke(samples,brush:brush,finished:window == nil,window:window).recolored(color)
        } catch {
            window = nil
            throw error
        }
    }

    private static func hasStationaryPressure(_ tail: ArraySlice<Sample>, at point: Point) -> Bool {
        tail.contains { $0.pressure != nil } && tail.allSatisfy { FountainWindow.isAtContact($0.point,origin:point) }
    }

    /// A late force update can belong to a stationary lift sample which had
    /// no geometry when first delivered. Moving strokes keep their displayed prefix.
    public mutating func reviseDisplayed(_ samples: [Sample]) throws {
        guard let visible, visible.brush.version >= 7 || visible.brush.usesEndpointLine, visible.raw.count <= samples.count else { return }
        if visible.brush.kind == .fountain, visible.center.count == 1,
           let last = visible.raw.last, last.altitude != nil,
           Self.hasStationaryPressure(samples.dropFirst(visible.raw.count), at:samples[0].point),
           samples.prefix(visible.raw.count).allSatisfy({ FountainWindow.isAtContact($0.point,origin:samples[0].point) }) {
            try update(samples,brush:visible.brush,color:visible.inkColor ?? .graphite,lifting:false,pointTolerance:0)
            return
        }
        let corrected = Array(samples.prefix(visible.raw.count))
        guard zip(corrected,visible.raw).contains(where:{
            $0.point != $1.point || $0.pressure != $1.pressure || $0.altitude != $1.altitude
        }) else { return }
        try update(corrected,brush:visible.brush,color:visible.inkColor ?? .graphite,lifting:false,pointTolerance:0)
    }

    public func freeze(recording actual: [Sample]) -> Stroke? { visible?.recording(actual) }
}
