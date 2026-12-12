import Foundation

public struct ReadingPosition: Equatable, Codable, Sendable {
    public let pageID: UUID
    public let point: Point
    public let alignment: Point
    public let zoom: Double

    public init(pageID: UUID, point: Point, alignment: Point, zoom: Double) {
        self.pageID = pageID
        self.point = point
        self.alignment = alignment
        self.zoom = zoom
    }

    /// Both drag endpoints are in upright, top-left page coordinates.
    public static func fittingRegion(on page:UUID,from start:Point,to end:Point,
                                     pageWidth:Double,pageHeight:Double,
                                     viewportWidth:Double,viewportHeight:Double) -> ReadingPosition? {
        guard [start.x,start.y,end.x,end.y,pageWidth,pageHeight,viewportWidth,viewportHeight].allSatisfy(\.isFinite),
              pageWidth > 0,pageHeight > 0,viewportWidth > 0,viewportHeight > 0 else { return nil }
        let left = max(0,min(start.x,end.x)), right = min(pageWidth,max(start.x,end.x))
        let top = max(0,min(start.y,end.y)), bottom = min(pageHeight,max(start.y,end.y))
        guard right > left,bottom > top else { return nil }
        return ReadingPosition(pageID:page,point:Point((left+right)/2,(top+bottom)/2),alignment:Point(0.5,0.5),
                               zoom:min(viewportWidth/(right-left),viewportHeight/(bottom-top)))
    }

    public func mapped(from before: PageMapping,to after: PageMapping) -> ReadingPosition {
        guard before != after else { return self }
        return ReadingPosition(pageID:pageID,point:after.canonical(before.source(point)),alignment:alignment,zoom:zoom)
    }

    public var isValid: Bool {
        zoom.isFinite && zoom > 0 && [point.x, point.y, alignment.x, alignment.y].allSatisfy(\.isFinite)
    }
}

public extension PageBox {
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width/2 }
    var midY: Double { y + height/2 }
}

public enum PageAxisAlignment: String, CaseIterable, Sendable {
    case start, center, end
    public var fraction: Double {
        switch self { case .start: return 0; case .center: return 0.5; case .end: return 1 }
    }
}

public enum ReaderScrollAxis: String, CaseIterable, Sendable { case vertical, horizontal }

/// Resolves a single drag on the reading axis in viewport points.
public struct SinglePagePan {
    public let start, length, before, after: Double
    public let readingScale: Bool
    public init(start:Double,length:Double,before:Double,after:Double,readingScale:Bool) {
        self.start = start; self.length = length
        self.before = max(0,before); self.after = max(0,after)
        self.readingScale = readingScale
    }
    public static let edgeWidth = 48.0
    public func pageDelta(travel:Double,cross:Double,velocity:Double) -> Int? {
        let distance = abs(travel)
        guard distance >= 44, distance > abs(cross)*1.15 else { return nil }
        let next = travel < 0
        let fromEdge = next ? start >= length-Self.edgeWidth : start <= Self.edgeWidth
        let pastBoundary = distance >= (next ? after : before)+44
        let flick = travel*velocity > 0 && abs(velocity) >= 650
        let pageSwipe = readingScale && (distance >= max(72,length*0.30) || flick)
        return fromEdge || pastBoundary || pageSwipe ? (next ? 1 : -1) : nil
    }
}

public enum PageSpread:String,CaseIterable,Sendable {
    case individual, paired, separateCover
    public var title:String {
        switch self { case .individual: String(localized: "单张"); case .paired: String(localized: "双页"); case .separateCover: String(localized: "双页，封面单独显示") }
    }
    public func range(containing index:Int,count:Int) -> Range<Int> {
        guard (0..<count).contains(index) else { return 0..<0 }
        if self == .individual || (self == .separateCover && index == 0) { return index..<(index+1) }
        let first = self == .separateCover ? 1 : 0
        let start = first+(index-first)/2*2
        return start..<min(count,start+2)
    }
}

/// Upright page frames in unscaled document space. Only metadata grows with page count.
public struct ContinuousLayout {
    public let frames: [PageBox]
    public let width, height: Double
    private let indices: [UUID: Int]
    private let ids: [UUID]

    public let widestPage: Double
    private let axis: ReaderScrollAxis
    private let spread:PageSpread
    private let bands:[PageBox]
    private let starts:[Int]
    public let fitWidth:Double
    public var firstBand:PageBox? { bands.first ?? frames.first }
    public var lastBand:PageBox? { bands.last ?? frames.last }

    public init(_ pages: [NotePage], gap: Double = 4, horizontal:PageAxisAlignment = .center,
                vertical:PageAxisAlignment = .center, axis:ReaderScrollAxis = .vertical,spread:PageSpread = .individual) {
        self.axis = axis
        self.spread = spread
        ids = pages.map(\.id)
        indices = Dictionary(uniqueKeysWithValues:ids.enumerated().map { ($1,$0) })
        widestPage = pages.map { $0.mapping.width }.max() ?? 0
        if spread == .individual {
            let widest = widestPage
            let tallest = axis == .horizontal ? pages.map { $0.mapping.height }.max() ?? 0 : 0
            var offset = 0.0
            frames = pages.map { page in
                let m = page.mapping
                if axis == .vertical {
                    defer { offset += m.height+gap }
                    return PageBox(x:(widest-m.width)*horizontal.fraction,y:offset,width:m.width,height:m.height)
                }
                defer { offset += m.width+gap }
                return PageBox(x:offset,y:(tallest-m.height)*vertical.fraction,width:m.width,height:m.height)
            }
            width = axis == .vertical ? widest : frames.last?.maxX ?? 0
            height = axis == .horizontal ? tallest : frames.last?.maxY ?? 0
            bands = []; starts = []; fitWidth = widest
            return
        }
        var groups = [PageBox](), offsets = [Int]()
        var i = 0
        while i < pages.count {
            let range = spread.range(containing:i,count:pages.count)
            let sizes = pages[range].map(\.mapping)
            let w = sizes.reduce(0) { $0+$1.width } + Double(sizes.count-1)*gap
            groups.append(PageBox(width:w,height:sizes.map(\.height).max() ?? 0))
            offsets.append(i)
            i = range.upperBound
        }
        let widest = groups.map(\.width).max() ?? 0, tallest = groups.map(\.height).max() ?? 0
        fitWidth = widest
        var boxes:[PageBox] = [], offset = 0.0
        for index in groups.indices {
            let size = groups[index]
            let x = axis == .vertical ? (widest-size.width)*horizontal.fraction : offset
            let y = axis == .horizontal ? (tallest-size.height)*vertical.fraction : offset
            groups[index] = PageBox(x:x,y:y,width:size.width,height:size.height)
            var pageX = x
            for slot in spread.range(containing:offsets[index],count:pages.count) {
                let m = pages[slot].mapping
                boxes.append(PageBox(x:pageX,y:y+(size.height-m.height)*vertical.fraction,width:m.width,height:m.height))
                pageX += m.width+gap
            }
            offset += (axis == .vertical ? size.height : size.width)+gap
        }
        frames = boxes
        bands = groups
        starts = offsets
        width = axis == .vertical ? widest : groups.last?.maxX ?? 0
        height = axis == .horizontal ? tallest : groups.last?.maxY ?? 0
    }

    private var units:[PageBox] { spread == .individual ? frames : bands }
    private func firstIndex(in units:[PageBox],_ matches:(PageBox)->Bool) -> Int {
        var low = 0, high = units.count
        while low < high {
            let mid = low + (high-low)/2
            if matches(units[mid]) { high = mid } else { low = mid+1 }
        }
        return low
    }
    private func pageStart(_ unit:Int) -> Int {
        if spread == .individual { return unit }
        return starts.indices.contains(unit) ? starts[unit] : frames.count
    }
    public func visible(in rect: PageBox) -> Range<Int> {
        guard rect.width > 0, rect.height > 0 else { return 0..<0 }
        let boxes = units
        let lo = firstIndex(in:boxes) { axis == .horizontal ? $0.maxX > rect.x : $0.maxY > rect.y }
        let hi = firstIndex(in:boxes) { axis == .horizontal ? $0.x >= rect.maxX : $0.y >= rect.maxY }
        return pageStart(lo)..<pageStart(hi)
    }

    public func position(in rect:PageBox,zoom:Double,preferred:UUID? = nil) -> ReadingPosition? {
        guard !frames.isEmpty,rect.width > 0,rect.height > 0 else { return nil }
        let boxes = units,center = axis == .horizontal ? rect.midX : rect.midY
        func start(_ box:PageBox) -> Double { axis == .horizontal ? box.x : box.y }
        func end(_ box:PageBox) -> Double { axis == .horizontal ? box.maxX : box.maxY }
        var unit = min(boxes.count-1,firstIndex(in:boxes) { end($0) >= center })
        if unit > 0,start(boxes[unit])-center > center-end(boxes[unit-1]) { unit -= 1 }
        let range = pageStart(unit)..<pageStart(unit+1)
        var selected = range.lowerBound
        if range.count > 1 {
            func distance(_ idx:Int) -> Double {
                let b = frames[idx]
                return hypot(max(0,b.x-rect.midX,rect.midX-b.maxX),max(0,b.y-rect.midY,rect.midY-b.maxY))
            }
            if let preferred,let index = indices[preferred],range.contains(index),
               frames[index].midX >= rect.x,frames[index].midX <= rect.maxX,
               frames[index].midY >= rect.y,frames[index].midY <= rect.maxY { selected = index }
            else { selected = range.min { distance($0)<distance($1) } ?? selected }
        }
        let frame = frames[selected]
        let x = max(frame.x,min(rect.midX,frame.maxX)),y = max(frame.y,min(rect.midY,frame.maxY))
        return ReadingPosition(pageID:ids[selected],point:Point(x-frame.x,y-frame.y),
                               alignment:Point((x-rect.x)/rect.width,(y-rect.y)/rect.height),zoom:zoom)
    }

    public func boundsOfSpread(containing index:Int) -> PageBox? {
        guard frames.indices.contains(index) else { return nil }
        switch spread {
        case .individual: return frames[index]
        case .paired: return bands[index/2]
        case .separateCover: return bands[(index+1)/2]
        }
    }
    public func heightFitAnchor(for current:ReadingPosition,viewportWidth:Double,viewportHeight:Double) -> ReadingPosition? {
        guard viewportWidth > 0,viewportHeight > 0,let index = indices[current.pageID],
              let band = boundsOfSpread(containing:index),band.height > 0 else { return nil }
        let page = frames[index]
        let zoom = viewportHeight / band.height
        let visibleWidth = viewportWidth / zoom
        let x = band.width <= visibleWidth ? band.midX :
            min(band.maxX-visibleWidth/2,max(band.x+visibleWidth/2,page.x+current.point.x))
        let point = Point(page.width/2,page.height/2)
        let alignment = Point(0.5+(page.midX-x)/visibleWidth,0.5+(page.midY-band.midY)/band.height)
        return ReadingPosition(pageID:current.pageID,point:point,alignment:alignment,zoom:zoom)
    }

    public func spreadAnchor(at index:Int,viewportWidth:Double,viewportHeight:Double,entire:Bool) -> ReadingPosition? {
        guard let band = boundsOfSpread(containing:index),viewportWidth > 0,viewportHeight > 0 else { return nil }
        let box = frames[index],widthFit = viewportWidth/band.width
        let zoom = entire ? min(widthFit,viewportHeight/band.height) : widthFit
        let viewWidth = viewportWidth/zoom,viewHeight = viewportHeight/zoom
        let align = Point(0.5+(box.midX-band.midX)/viewWidth,entire ? 0.5+(box.midY-band.midY)/viewHeight : (box.y-band.y)/viewHeight)
        return ReadingPosition(pageID:ids[index],point:Point(box.width/2,entire ? box.height/2 : 0),alignment:align,zoom:zoom)
    }

    public func index(of id: UUID) -> Int? { indices[id] }

    public func origin(for anchor: ReadingPosition, visibleWidth: Double, visibleHeight: Double) -> Point? {
        guard anchor.isValid, let i = indices[anchor.pageID] else { return nil }
        let frame = frames[i]
        return Point(frame.x + min(max(0, anchor.point.x), frame.width) - visibleWidth * anchor.alignment.x,
                     frame.y + min(max(0, anchor.point.y), frame.height) - visibleHeight * anchor.alignment.y)
    }
}
