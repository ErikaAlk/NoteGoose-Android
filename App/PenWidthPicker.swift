import DocumentCore
import SwiftUI

struct PenWidthPicker: View {
    let width:Double
    let marker:Bool
    let commit:(Double)->Void
    let picked:()->Void
    @State private var wide = false
    @State private var preview:Double?
    private var scale:PenWidths { PenWidths(marker:marker,wide:wide) }

    var body: some View {
        VStack(spacing:2) {
            HStack {
                Text("笔宽").font(.subheadline)
                Text((preview ?? width).formatted()+" pt").monospacedDigit()
                    .accessibilityIdentifier("current-pen-width")
                Spacer()
                Button {
                    wide.toggle(); preview = nil
                } label: {
                    Text(wide ? String(localized: "常用范围") : String(localized: "完整范围")).font(.caption).padding(.horizontal,4)
                        .frame(minHeight:44).contentShape(Rectangle())
                }
            }
            HStack(spacing:2) {
                adjust(String(localized: "减小笔宽"),symbol:"minus",direction:-1)
                WidthTrack(value:preview ?? width,scale:scale,update:{ preview = $0 },commit:{ value in
                    preview = nil
                    if value != width { commit(value) }
                },cancel:{ preview = nil })
                .frame(minWidth:140).frame(height:44)
                adjust(String(localized: "增大笔宽"),symbol:"plus",direction:1)
            }
            HStack(spacing:0) {
                ForEach(scale.presets,id:\.self) { preset in
                    Button {
                        commit(preset); picked()
                    } label: {
                        VStack(spacing:4) {
                            Capsule().fill(Color(uiColor:.label).opacity(width == preset ? 1 : 0.55))
                                .frame(width:24,height:max(1,min(10,preset*(marker ? 0.4 : 1.5)))).frame(height:12)
                            Text(preset.formatted()).font(.caption2.monospacedDigit())
                        }.frame(maxWidth:.infinity,minHeight:48)
                         .toolSelection(width == preset)
                         .contentShape(Rectangle())
                    }.accessibilityLabel(preset.formatted()+" pt")
                        .accessibilityAddTraits(width == preset ? .isSelected : [])
                }
            }
        }.frame(minWidth:264,maxWidth:320)
    }

    private func adjust(_ title:String,symbol:String,direction:Double) -> some View {
        Button { commit(scale.snapped(width+direction*scale.step)) } label: {
            Image(systemName:symbol).frame(width:44,height:44).contentShape(Rectangle())
        }.accessibilityLabel(title)
         .disabled(direction < 0 ? width <= scale.range.lowerBound : width >= scale.range.upperBound)
    }
}

/// Both Pencil and finger track anywhere inside the control, including the space above and below its visible rail.
private struct WidthTrack: UIViewRepresentable {
    let value:Double
    let scale:PenWidths
    let update:(Double)->Void
    let commit:(Double)->Void
    let cancel:()->Void
    func makeUIView(context:Context) -> Track {
        let track = Track()
        track.accessibilityLabel = String(localized: "笔宽滑杆")
        track.accessibilityIdentifier = "pen-width-track"
        return track
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Track, context: Context) -> CGSize? {
        CGSize(width:proposal.width ?? 160,height:44)
    }
    func updateUIView(_ track:Track,context:Context) {
        track.scale = scale
        track.slider.minimumValue = Float(scale.range.lowerBound)
        track.slider.maximumValue = Float(scale.range.upperBound)
        track.slider.value = Float(value)
        track.accessibilityValue = value.formatted()+" pt"
        track.update = update; track.commit = commit; track.cancel = cancel
    }
    final class Track: UIControl {
        let slider = UISlider()
        override init(frame:CGRect) {
            super.init(frame:frame)
            slider.isUserInteractionEnabled = false
            slider.isAccessibilityElement = false
            addSubview(slider)
            isAccessibilityElement = true
            accessibilityTraits = [.adjustable]
        }
        required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() {
            super.layoutSubviews()
            slider.frame = bounds
        }
        var scale = PenWidths(marker:false,wide:false)
        var update:((Double)->Void)?,commit:((Double)->Void)?,cancel:(()->Void)?
        private func track(_ touch:UITouch) -> Double {
            let rail = slider.trackRect(forBounds:bounds)
            let start = slider.thumbRect(forBounds:bounds,trackRect:rail,value:slider.minimumValue).midX
            let end = slider.thumbRect(forBounds:bounds,trackRect:rail,value:slider.maximumValue).midX
            let fraction = end == start ? 0 : min(1,max(0,(touch.location(in:self).x-start)/(end-start)))
            let width = scale.snapped(scale.range.lowerBound+fraction*(scale.range.upperBound-scale.range.lowerBound))
            slider.value = Float(width); accessibilityValue = width.formatted()+" pt"
            return width
        }
        override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { bounds.contains(point) }
        override func beginTracking(_ touch:UITouch,with event:UIEvent?) -> Bool { update?(track(touch)); return true }
        override func continueTracking(_ touch:UITouch,with event:UIEvent?) -> Bool { update?(track(touch)); return true }
        override func endTracking(_ touch:UITouch?,with event:UIEvent?) {
            if let touch { commit?(track(touch)) } else { cancel?() }
        }
        override func cancelTracking(with event:UIEvent?) { cancel?() }
        override func accessibilityIncrement() { commit?(scale.snapped(Double(slider.value)+scale.step)) }
        override func accessibilityDecrement() { commit?(scale.snapped(Double(slider.value)-scale.step)) }
    }
}
