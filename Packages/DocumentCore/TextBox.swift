import Foundation

public struct TextStyle: Codable, Equatable, Sendable {
    public var fontName: String
    public var pointSize: Double
    /// Packed sRGB (RRGGBBAA). nil inherits the object's ink color.
    public var rgba: UInt32?
    /// The native iPad editing keyboard exposes underline alongside font faces.
    public var underline: Bool?
    public init(fontName: String = "PingFangSC-Regular", pointSize: Double = 18, rgba: UInt32? = nil, underline: Bool = false) {
        self.fontName = fontName; self.pointSize = pointSize; self.rgba = rgba
        self.underline = underline ? true : nil
    }
    public var isValid: Bool {
        !fontName.isEmpty && fontName.utf8.count <= 255 && !fontName.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
            && (1...512).contains(pointSize)
    }
}

public struct TextStyleRun: Codable, Equatable, Sendable {
    public var length: Int
    public var style: TextStyle
    public init(length:Int,style:TextStyle) { self.length = length; self.style = style }

    public static func validate(_ runs:[Self], for text:String) -> Bool {
        let body = text as NSString
        var offset = 0
        for run in runs {
            guard run.style.isValid, run.length > 0, run.length <= body.length-offset else { return false }
            offset += run.length
            if offset < body.length, (0xDC00...0xDFFF).contains(body.character(at:offset)) { return false }
        }
        return !runs.isEmpty && offset == body.length
    }
}

public struct TextBox: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public var link: ObjectLink?
    public let rotation: Double?
    public let frame: PageBox
    public private(set) var inkColor: InkColor?
    public let layoutVersion: Int
    public let originalLayoutWidth: Double?
    public private(set) var styleRuns: [TextStyleRun]?
    public var textScale: Double { originalLayoutWidth.map { frame.width/$0 } ?? 1 }

    public init(id: UUID = UUID(), text: String, frame: PageBox, layoutVersion: Int = 1, originalLayoutWidth: Double? = nil, inkColor: InkColor? = nil, rotation: Double? = nil, link: ObjectLink? = nil, styleRuns:[TextStyleRun]? = nil) {
        self.link = link
        self.rotation = rotation
        self.inkColor = inkColor == .graphite ? nil : inkColor
        self.originalLayoutWidth = originalLayoutWidth
        self.id = id
        self.text = text
        self.frame = frame
        self.styleRuns = styleRuns
        self.layoutVersion = layoutVersion == 4 || styleRuns == nil ? layoutVersion : 3
    }

    public var supportedLayout: Bool {
        if let originalLayoutWidth, !(originalLayoutWidth.isFinite && originalLayoutWidth > 8 && textScale.isFinite && textScale > 0) { return false }
        if layoutVersion == 4 { return styleRuns.map { TextStyleRun.validate($0,for:text) } ?? true }
        if let styleRuns { return layoutVersion == 3 && TextStyleRun.validate(styleRuns,for:text) }
        return layoutVersion == (originalLayoutWidth == nil ? 1 : 2)
    }

    public func moved(to origin: Point) -> TextBox {
        TextBox(id:id,text:text,frame:PageBox(x:origin.x,y:origin.y,width:frame.width,height:frame.height),
                layoutVersion:layoutVersion,originalLayoutWidth:originalLayoutWidth,inkColor:inkColor,rotation:rotation,link:link,styleRuns:styleRuns)
    }

    public func recolored(_ color: InkColor) -> TextBox {
        var result = self
        result.inkColor = color == .graphite ? nil : color
        if let styleRuns { result.styleRuns = styleRuns.map { var run = $0; run.style.rgba = nil; return run } }
        return result
    }

    public func duplicate() -> TextBox { TextBox(text:text,frame:frame,layoutVersion:layoutVersion,originalLayoutWidth:originalLayoutWidth,inkColor:inkColor,rotation:rotation,link:link,styleRuns:styleRuns) }
}

public struct PageContent: Sendable {
    public let lockedRefs: Set<LayerRef>
    public let strokes: [Stroke]
    public let layerOrder: [LayerRef]
    public let shapes: [PageShape]
    public let images: [PageImage]
    public let textBoxes: [TextBox]
    public init(strokes: [Stroke], textBoxes: [TextBox] = [], images: [PageImage] = [], shapes: [PageShape] = [], layerOrder: [LayerRef] = [], lockedRefs: Set<LayerRef> = []) {
        self.lockedRefs = lockedRefs
        self.layerOrder = layerOrder
        self.images = images
        self.shapes = shapes
        self.strokes = strokes
        self.textBoxes = textBoxes
    }
}
