import DocumentCore
import Foundation
import GoogleInkWindow
import InkModel

/// One real-input stream per active fountain stroke. UIKit may revise earlier
/// coordinates; replay that prefix only when positions or timestamps changed.
final class FountainWindow {
    // Matches StartStroke's position epsilon in Tools/GoogleInkWindow/window.cc.
    static func isAtContact(_ point: Point, origin: Point) -> Bool {
        hypot(point.x-origin.x,point.y-origin.y) <= 0.1
    }

    let smoothing: Double
    private var model: OpaquePointer
    private var previous = [Sample]()
    private var windowMillis: Double { 20 * (smoothing / 0.72) }

    init(smoothing: Double) throws {
        self.smoothing = smoothing
        guard let model = ng_window_create(20 * (smoothing / 0.72)) else {
            throw NoteError.invalid("无法初始化钢笔轨迹模型")
        }
        self.model = model
    }
    deinit { ng_window_destroy(model) }

    func knots(samples: [Sample], radii: [InkKnot], finished: Bool) throws -> [InkKnot] {
        let appended = previous.count <= samples.count && zip(previous,samples).allSatisfy {
            $0.seconds == $1.seconds && $0.point == $1.point
        }
        if !appended {
            guard let fresh = ng_window_create(windowMillis) else { throw NoteError.invalid("无法修订钢笔轨迹") }
            ng_window_destroy(model)
            model = fresh; previous = []
        }
        let epoch = samples[0].seconds
        let batch = samples.dropFirst(previous.count).map { NGWindowPoint(t:$0.seconds-epoch,x:$0.point.x,y:$0.point.y) }
        guard let number = Int32(exactly:batch.count) else { throw NoteError.invalid("钢笔采样过多") }
        var output: UnsafePointer<NGWindowPoint>?, count: Int32 = 0
        let status = batch.withUnsafeBufferPointer {
            ng_window_extend(model,$0.baseAddress,number,finished ? 1 : 0,&output,&count)
        }
        guard status == 0, let output, count > 0 else { throw NoteError.invalid(String(localized: "钢笔轨迹建模失败（\(status)）")) }
        previous = samples
        var j = 0
        return UnsafeBufferPointer(start:output,count:Int(count)).map { point in
            let t = point.t + epoch
            while j+1 < samples.count, samples[j+1].seconds <= t { j += 1 }
            var radius = radii[j].radius
            if j+1 < samples.count, t > samples[j].seconds {
                let f = (t-samples[j].seconds)/(samples[j+1].seconds-samples[j].seconds)
                radius += f*(radii[j+1].radius-radius)
            }
            return InkKnot(x:point.x,y:point.y,radius:radius)
        }
    }
}
