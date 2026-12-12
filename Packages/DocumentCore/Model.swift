import Foundation

public struct Point: Codable, Hashable, Sendable {
    public var x, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct PageBox: Codable, Hashable, Sendable {
    public let x, y, width, height: Double
    public init(x: Double = 0, y: Double = 0, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

public enum NoteError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let reason): return Bundle.main.localizedString(forKey:reason, value:reason, table:"Errors") }
    }
}

/// PDF source coordinates to upright, top-left page points (including /Rotate).
public struct PageMapping: Codable, Hashable, Sendable {
    public let crop: PageBox
    public let rotation: Int
    public init(crop: PageBox, rotation: Int = 0) throws {
        guard [crop.x, crop.y, crop.width, crop.height].allSatisfy(\.isFinite),
              crop.width > 0, crop.height > 0, rotation % 90 == 0 else {
            throw NoteError.invalid("页面尺寸或旋转无效")
        }
        self.crop = crop
        self.rotation = (rotation % 360 + 360) % 360
    }
    public var width: Double { rotation % 180 == 0 ? crop.width : crop.height }
    public var height: Double { rotation % 180 == 0 ? crop.height : crop.width }
    public func canonical(_ source: Point) -> Point {
        let x = source.x - crop.x, y = source.y - crop.y
        switch rotation {
        case 90: return Point(y, x)
        case 180: return Point(crop.width - x, y)
        case 270: return Point(crop.height - y, crop.width - x)
        default: return Point(x, crop.height - y)
        }
    }
    public func source(_ page: Point) -> Point {
        let local: Point
        switch rotation {
        case 90: local = Point(page.y, page.x)
        case 180: local = Point(crop.width - page.x, page.y)
        case 270: local = Point(crop.width - page.y, crop.height - page.x)
        default: local = Point(page.x, crop.height - page.y)
        }
        return Point(crop.x + local.x, crop.y + local.y)
    }
}

public struct Sample: Codable, Equatable, Sendable {
    public var point: Point
    public var seconds: Double
    public var pressure, altitude, azimuth: Double?
    // The adapter stores UIKit TouchProperties bits verbatim. Optional for older recordings.
    public var estimatedMask, awaitingMask: Int?
    public var updateIndex: Int?
    public init(_ point: Point, _ seconds: Double, pressure: Double? = nil,
                altitude: Double? = nil, azimuth: Double? = nil) {
        self.point = point; self.seconds = seconds; self.pressure = pressure
        self.altitude = altitude; self.azimuth = azimuth
    }
}

public enum BrushKind: String, Codable, Sendable {
    case ballpoint = "ballpoint.v1"
    case fountain = "fountain.v1"
    case highlighter = "highlighter.v1"
    case brushPen = "brushPen.v1"
    case pencil = "pencil.v1"
}

public struct Brush: Codable, Equatable, Sendable {
    public private(set) var version: Int
    public var width = 3.0, smoothing = 0.45, velocity = 0.15, corner = 0.9
    public var pressureCurve = 0.75, taper = 0.4, aspect = 0.8, angle = -0.35
    public private(set) var markerAutoStraight: Bool?
    public var usesSweptNib: Bool { kind == nil && version == 2 }
    public var usesEndpointLine:Bool { kind == .highlighter && version == 2 && markerAutoStraight == true }
    public func settingMarkerStraight(_ enabled:Bool) -> Brush {
        guard kind == .highlighter else { return self }
        var updated = self
        updated.version = enabled ? 2 : 1
        updated.markerAutoStraight = enabled ? true : nil
        return updated
    }
    public let kind: BrushKind?
    public var isValid: Bool {
        (markerAutoStraight == nil || kind == .highlighter) && (version == 1 || usesSweptNib || usesEndpointLine || (kind == .fountain && (2...7).contains(version))) && (0.1...40).contains(width) && (0.1...1).contains(aspect) &&
        (0.1...4).contains(pressureCurve) && angle.isFinite &&
        [smoothing,velocity,corner,taper].allSatisfy { (0...1).contains($0) }
    }
    public var opacity: Double {
        switch kind {
        case .highlighter: return 0.36
        case .pencil: return 0.76
        default: return 1
        }
    }
    public init(kind: BrushKind? = nil) {
        version = kind == nil ? 2 : (kind == .fountain ? 7 : 1)
        self.kind = kind
        switch kind {
        case .pencil:
            width = 4; aspect = 1; angle = 0
            smoothing = 0.35; corner = 1; velocity = 0; taper = 0
            pressureCurve = 0.85
        case .brushPen:
            width = 8; aspect = 0.94; angle = 0
            smoothing = 0.48; corner = 1; velocity = 0.06
            pressureCurve = 0.72; taper = 0.6
        case .highlighter: width = 12
        case .ballpoint:
            width = 2; aspect = 1; taper = 0; velocity = 0.04
        case .fountain:
            width = 4; aspect = 0.86; angle = -.pi/5
            smoothing = 0.72; velocity = 0; corner = 1
            pressureCurve = 0.85; taper = 0.12
        case nil: break
        }
    }
    /// Upgrade editable tool settings; stored strokes retain their original brush.
    public var forNewWriting: Brush {
        if kind == nil, version == 1 {
            var updated = self
            updated.version = 2
            return updated
        }
        if kind == .highlighter, version == 1, markerAutoStraight == true { return settingMarkerStraight(true) }
        guard kind == .fountain, version < 7 else { return self }
        var updated = Brush(kind:.fountain)
        updated.width = width
        updated.angle = angle
        updated.pressureCurve = pressureCurve
        if version >= 2 || aspect != 0.52 { updated.aspect = aspect }
        if version >= 2 || taper != 0.65 { updated.taper = taper }
        if version >= 3 || smoothing != (version == 2 ? 0 : 0.45) { updated.smoothing = smoothing }
        if version >= 2 || velocity != 0.15 { updated.velocity = velocity }
        if version >= 2 || corner != 0.9 { updated.corner = corner }
        return updated
    }

}

public enum InkColor: RawRepresentable, Hashable, Codable, Sendable {
    case graphite, red, blue, green, yellow
    case rgb(UInt8, UInt8, UInt8)

    public static let presets: [Self] = [.graphite, .red, .blue, .green, .yellow]

    public var isCustom: Bool {
        if case .rgb = self { return true }
        return false
    }

    public var rawValue: String {
        switch self {
        case .graphite: return "graphite.v1"
        case .red: return "red.v1"
        case .blue: return "blue.v1"
        case .green: return "green.v1"
        case .yellow: return "yellow.v1"
        case let .rgb(r,g,b): return String(format:"#%02X%02X%02X",Int(r),Int(g),Int(b))
        }
    }

    public init?(rawValue: String) {
        if let preset = Self.presets.first(where: { $0.rawValue == rawValue }) {
            self = preset
            return
        }
        guard rawValue.utf8.count == 7, rawValue.first == "#",
              rawValue.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let rgb = UInt32(rawValue.dropFirst(),radix:16) else { return nil }
        self = .rgb(UInt8(rgb >> 16), UInt8((rgb >> 8) & 255), UInt8(rgb & 255))
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        guard let color = Self(rawValue:try value.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in:value,debugDescription:"Invalid ink color")
        }
        self = color
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(rawValue)
    }
}

public struct HighlightGlyph: Codable, Equatable, Sendable {
    public let offset, line: Int
    public let box: PageBox
    public init(offset:Int,line:Int,box:PageBox) {
        self.offset = offset
        self.line = line
        self.box = box
    }
}

public struct Stroke: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public private(set) var raw: [Sample]
    public var link: ObjectLink?
    public let center, outline: [Point]
    public let brush: Brush
    public private(set) var inkColor: InkColor?
    public let highlightGlyphs: [HighlightGlyph]?
    public let highlightedText: String?
    public let fragmentOf: UUID?
    public let additionalContours: [[Point]]?
    public private(set) var rotation: Double?
    public private(set) var uniformScale: Double?
    public private(set) var translation: Point?
    public init(id: UUID = UUID(), raw: [Sample], center: [Point], outline: [Point], brush: Brush, translation: Point? = nil,
                fragmentOf: UUID? = nil, additionalContours: [[Point]]? = nil, link: ObjectLink? = nil, highlightedText:String? = nil, highlightGlyphs:[HighlightGlyph]? = nil) {
        self.highlightGlyphs = highlightGlyphs
        self.highlightedText = highlightedText
        self.link = link
        self.fragmentOf = fragmentOf; self.additionalContours = additionalContours
        self.translation = translation
        self.id = id; self.raw = raw; self.center = center; self.outline = outline; self.brush = brush
    }
}

extension Stroke {
    /// Late UIKit estimates refine the captured input without moving already-visible ink.
    public func recording(_ samples: [Sample]) -> Stroke {
        var value = self
        value.raw = samples
        return value
    }

    public func placed(_ points: [Point]) -> [Point] {
        guard translation != nil || uniformScale != nil || rotation != nil else { return points }
        let scale = uniformScale ?? 1, offset = translation ?? Point(0,0)
        let basis = ObjectRotation(rotation ?? 0)
        return points.map { p in
            Point((basis.cosine*p.x-basis.sine*p.y)*scale+offset.x,
                  (basis.sine*p.x+basis.cosine*p.y)*scale+offset.y)
        }
    }

    public func placed(_ point: Point) -> Point {
        let scale = uniformScale ?? 1
        let p = rotation.map { ObjectRotation($0).apply(point,about:Point(0,0)) } ?? point
        return Point(p.x * scale + (translation?.x ?? 0), p.y * scale + (translation?.y ?? 0))
    }

    public func localPoint(_ point: Point) -> Point {
        let scale = uniformScale ?? 1
        let p = Point((point.x - (translation?.x ?? 0)) / scale, (point.y - (translation?.y ?? 0)) / scale)
        return rotation.map { ObjectRotation(-$0).apply(p,about:Point(0,0)) } ?? p
    }

    public func rotated(by angle:Double,around pivot:Point) throws -> Stroke {
        let offset = ObjectRotation(angle).apply(translation ?? Point(0,0),about:pivot)
        guard angle.isFinite, offset.x.isFinite, offset.y.isFinite else { throw NoteError.invalid("笔迹旋转无效") }
        var value = self
        value.rotation = ObjectRotation.adding(angle,to:rotation)
        value.translation = offset == Point(0,0) ? nil : offset
        return value
    }

    public func scaled(by factor: Double, around pivot: Point) throws -> Stroke {
        let scale = (uniformScale ?? 1) * factor
        let offset = translation ?? Point(0,0)
        let x = offset.x * factor + pivot.x * (1-factor)
        let y = offset.y * factor + pivot.y * (1-factor)
        guard factor.isFinite, factor > 0, scale.isFinite, scale > 0, x.isFinite, y.isFinite else {
            throw NoteError.invalid("笔迹缩放比例或中心无效")
        }
        var result = self
        result.uniformScale = scale == 1 ? nil : scale
        result.translation = x == 0 && y == 0 ? nil : Point(x,y)
        return result
    }

    public func withPlacement(of source: Stroke) -> Stroke {
        var result = self
        result.rotation = source.rotation
        result.uniformScale = source.uniformScale
        result.translation = source.translation
        return result
    }

    public var placedContours: [[Point]] { [placedOutline] + (additionalContours ?? []).map(placed) }

    public var placedOutline: [Point] { placed(outline) }

    public func translated(by delta: Point) throws -> Stroke {
        let x = (translation?.x ?? 0) + delta.x, y = (translation?.y ?? 0) + delta.y
        guard x.isFinite, y.isFinite else { throw NoteError.invalid("笔迹位移无效") }
        var result = self
        result.translation = x == 0 && y == 0 ? nil : Point(x,y)
        return result
    }

    public func recolored(_ color: InkColor) -> Stroke {
        var result = self
        result.inkColor = color == .graphite ? nil : color
        return result
    }

    public func duplicate() -> Stroke {
        Stroke(raw:raw, center:center, outline:outline, brush:brush, translation:translation, fragmentOf:fragmentOf, additionalContours:additionalContours,link:link,highlightedText:highlightedText,highlightGlyphs:highlightGlyphs)
            .withPlacement(of:self).recolored(inkColor ?? .graphite)
    }
}

/// PDF points. Keep the three historical preset wire values byte-for-byte.
public struct PaperTemplate: RawRepresentable, Hashable, Codable, Sendable {
    public enum Kind: String, Sendable { case blank, ruled, grid }
    public static let blank = PaperTemplate(kind:.blank, spacing:0)
    public static let ruled = PaperTemplate(kind:.ruled, spacing:24)
    public static let grid = PaperTemplate(kind:.grid, spacing:18)
    public static let allCases = [blank, ruled, grid]
    public static let spacingRange = 8...60
    public static let weights = 1...4
    public let kind: Kind
    public let spacing: Int
    public let quarterPoints: Int
    public var lineWidth: Double { Double(quarterPoints) / 4 }

    private init(kind:Kind, spacing:Int, quarterPoints:Int = 2) {
        self.kind = kind; self.spacing = spacing; self.quarterPoints = quarterPoints
    }
    public func adjusted(spacing:Int, quarterPoints:Int) -> Self {
        guard kind != .blank, Self.spacingRange.contains(spacing), Self.weights.contains(quarterPoints) else { return self }
        return Self(kind:kind,spacing:spacing,quarterPoints:quarterPoints)
    }
    public var rawValue: String {
        if Self.allCases.contains(where: { $0.kind == kind && $0.spacing == spacing && $0.quarterPoints == quarterPoints }) { return kind.rawValue + ".v1" }
        return "\(kind.rawValue).v2.\(spacing).\(quarterPoints)"
    }
    public init?(rawValue:String) {
        let parts = rawValue.split(separator:".",omittingEmptySubsequences:false)
        guard let first = parts.first, let preset = Self.allCases.first(where: { $0.kind.rawValue == first }) else { return nil }
        if parts.count == 2, parts[1] == "v1" { self = preset; return }
        guard parts.count == 4, parts[1] == "v2", preset.kind != .blank,
              let spacing = Int(parts[2]), Self.spacingRange.contains(spacing),
              let weight = Int(parts[3]), Self.weights.contains(weight) else { return nil }
        self = preset.adjusted(spacing:spacing,quarterPoints:weight)
    }
}

public enum InsertionSide: String, Codable, Sendable {
    case before, after
}

public struct NotePage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let mapping: PageMapping
    /// Mapping of the immutable source (or original template) before a manual page turn.
    public let originalMapping: PageMapping?
    /// Source-space extent retained when the visible sheet is cropped.
    public let retainedCrop: PageBox?
    public var physicalMapping: PageMapping { originalMapping ?? mapping }
    public let assetHash: String?
    public let sourceIndex: Int?
    public let hasSourceAnnotations: Bool?
    public let template: PaperTemplate?
    public private(set) var bookmarks: [ReadingBookmark]?
    public func withBookmarks(_ values:[ReadingBookmark]) -> NotePage {
        var page = self; page.bookmarks = values.isEmpty ? nil : values; return page
    }
    public var paper: PaperTemplate? { sourceIndex == nil ? (template ?? .blank) : nil }

    public init(id: UUID = UUID(), mapping: PageMapping, sourceIndex: Int?, hasSourceAnnotations: Bool? = nil,
                template: PaperTemplate? = nil, assetHash: String? = nil, originalMapping: PageMapping? = nil, retainedCrop: PageBox? = nil) {
        self.retainedCrop = retainedCrop
        self.originalMapping = originalMapping
        self.assetHash = assetHash
        self.template = template
        self.id = id; self.mapping = mapping; self.sourceIndex = sourceIndex
        self.hasSourceAnnotations = hasSourceAnnotations
    }
}

public struct Notebook: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let sourceHash: String?
    public let pages: [NotePage]
    public var contents: NotebookContents?
    public var coverPageID: UUID?
    public var coverPage: NotePage? {
        if let coverPageID,let page = pages.first(where:{ $0.id == coverPageID }) { return page }
        return pages.first
    }
    public func hash(for page: NotePage) -> String? { page.sourceIndex == nil ? nil : (page.assetHash ?? sourceHash) }
    public init(id: UUID = UUID(), title: String, sourceHash: String?, pages: [NotePage],coverPageID: UUID? = nil,contents:NotebookContents? = nil) {
        self.contents = contents
        self.coverPageID = coverPageID
        self.id = id; self.title = title; self.sourceHash = sourceHash; self.pages = pages
    }
}

public struct CommittedPage: Codable, Equatable, Sendable {
    public let lockedRefs: Set<LayerRef>?
    public let page: NotePage
    public let strokes: [Stroke]
    public let layerOrder: [LayerRef]
    public let shapes: [PageShape]
    public let images: [PageImage]
    public let textBoxes: [TextBox]
    public init(page: NotePage, strokes: [Stroke], textBoxes: [TextBox] = [], images: [PageImage] = [], shapes: [PageShape] = [], layerOrder: [LayerRef] = [], lockedRefs: Set<LayerRef> = []) {
        self.lockedRefs = lockedRefs.isEmpty ? nil : lockedRefs
        self.layerOrder = layerOrder
        self.images = images
        self.shapes = shapes
        self.page = page; self.strokes = strokes; self.textBoxes = textBoxes
    }
}

public struct DocumentSnapshot: Sendable {
    public let document: Notebook
    public let revision: Int
    public let pages: [CommittedPage]
    public let audio: [DocumentAudio]
    public let tags: [String]
    public let cues: [AudioCue]
    public init(document: Notebook, revision: Int, pages: [CommittedPage],audio:[DocumentAudio] = [],cues:[AudioCue] = [],tags:[String] = []) {
        self.audio = audio; self.cues = cues; self.tags = tags
        self.document = document; self.revision = revision; self.pages = pages
    }
}

public struct InkRecording: Codable, Sendable {
    public let formatVersion: Int
    public let page: NotePage
    public let strokes: [Stroke]
    public init(page: NotePage, strokes: [Stroke]) {
        if strokes.contains(where:{ $0.inkColor?.isCustom == true }) { formatVersion = 12 }
        else if strokes.contains(where:{ $0.brush.usesEndpointLine }) { formatVersion = 11 }
        else if strokes.contains(where:{ $0.brush.markerAutoStraight == true || $0.highlightedText != nil }) { formatVersion = 10 }
        else if strokes.contains(where:{ $0.link != nil }) { formatVersion = 9 }
        else if strokes.contains(where:{ $0.rotation != nil }) { formatVersion = 8 }
        else if strokes.contains(where:{ $0.brush.kind == .brushPen || $0.brush.kind == .pencil }) { formatVersion = 7 }
        else if strokes.contains(where:{ $0.brush.kind != nil || $0.inkColor == .yellow }) { formatVersion = 6 }
        else if strokes.contains(where:{ $0.uniformScale != nil }) { formatVersion = 5 }
        else if strokes.contains(where:{ $0.inkColor != nil }) { formatVersion = 4 }
        else if strokes.contains(where:{ $0.fragmentOf != nil }) { formatVersion = 3 }
        else if strokes.contains(where:{ $0.translation != nil }) { formatVersion = 2 }
        else { formatVersion = 1 }
        self.page = page
        self.strokes = strokes
    }
}

public enum PageCommand: Codable, Equatable, Sendable {
    /// Destination is the zero-based slot in the final page order.
    case editContents(page:UUID,before:NotebookContents?,after:NotebookContents?)
    case updateBookmark(page:UUID,before:ReadingBookmark?,after:ReadingBookmark?)
    case resizePage(page: UUID, bounds: PageBox)
    case rotatePage(page: UUID, clockwise: Bool)
    case move(UUID, to: Int)
    case insert(relativeTo: UUID, side: InsertionSide, template: PaperTemplate)
    case insertPDF(relativeTo: UUID, side: InsertionSide, hash: String, indices: [Int])
    case duplicate(UUID)
    case insertTemplate(relativeTo:UUID,side:InsertionSide,template:UUID)
    case duplicatePages([UUID])
    case movePages([UUID], to: Int)
    case transferPages([UUID], to: UUID, before: UUID?)
    case deletePages([UUID])
    case delete(UUID)
    case translateStrokes(page: UUID, ids: [UUID], delta: Point)
    case highlightPassage(page:UUID,text:String,boxes:[PageBox],color:InkColor,glyphs:[HighlightGlyph]? = nil)
    case partialErase(page: UUID, trail: [Point], wholeIDs:[UUID]? = nil, legacyGlyphs:[UUID:[HighlightGlyph]]? = nil, radius:Double? = nil)
    case recolorObjects(page: UUID, refs: [LayerRef], color: InkColor)
    case rotateObjects(page: UUID, refs: [LayerRef], degrees: Double)
    case scaleObjects(page: UUID, refs: [LayerRef], factor: Double)
    case moveObjects(page: UUID, refs: [LayerRef], delta: Point)
    case deleteObjects(page: UUID, refs: [LayerRef])
    case insertElement(page: UUID, favorite: UUID)
    case pasteObjects(page: UUID, token: UUID)
    case pasteInk(page: UUID, token: UUID)
    case attachAudio(page:UUID,clip:DocumentAudio)
    case removeAudio(page:UUID,clip:UUID)
    case setObjectLink(page: UUID, ref: LayerRef, target: ObjectLink?)
    case setLocked(page: UUID, refs: [LayerRef], locked: Bool)
    case recognizeShape(page: UUID, stroke: UUID)
    case createShape(page: UUID, object: PageShape)
    case moveShape(page: UUID, before: PageShape, delta: Point)
    case placeLayer(page: UUID, target: LayerRef, order: [LayerRef], at: Int)
    case reorderLayer(page: UUID, target: LayerRef, order: [LayerRef], move: LayerMove)
    case scaleShape(page: UUID, before: PageShape, factor: Double)
    case insertImage(page: UUID, object: PageImage)
    case moveImage(page: UUID, before: PageImage, origin: Point)
    case scaleImage(page: UUID, before: PageImage, factor: Double)
    case createTextBox(page: UUID, box: TextBox)
    case updateTextBox(page: UUID, before: TextBox, after: TextBox)
    case scaleInk(page: UUID, ids: [UUID], factor: Double)
    case recolorInk(page: UUID, ids: [UUID], color: InkColor)
    case deleteInk(page: UUID, ids: [UUID])
    case eraseStrokes(page: UUID, ids: [UUID])
    case undo, redo
}

public struct PageEditResult: Sendable {
    public let notebook: Notebook
    public let focus: UUID
    public let selectedRefs: [LayerRef]
    public var selectedIDs: [UUID] { selectedRefs.map(\.id) }
    public let canUndo: Bool
    public let canRedo: Bool
    public init(notebook: Notebook, focus: UUID, canUndo: Bool, canRedo: Bool = false, selectedIDs: [UUID] = [], selectedRefs: [LayerRef]? = nil) {
        self.selectedRefs = selectedRefs ?? selectedIDs.map { LayerRef(.ink,$0) }
        self.notebook = notebook
        self.focus = focus
        self.canUndo = canUndo
        self.canRedo = canRedo
    }
}
