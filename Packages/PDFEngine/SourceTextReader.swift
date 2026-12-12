import DocumentCore
import Foundation
import PDFKit

/// Confines PDFKit objects to one worker. Only immutable text and source-space rectangles leave the actor.
public actor SourceTextReader {
    private let asset: @Sendable (String) -> URL
    private var cached: (String,PDFDocument)?
    public init(asset: @escaping @Sendable (String) -> URL) { self.asset = asset }

    private func page(_ hash: String,_ index: Int) throws -> PDFPage {
        if cached?.0 != hash {
            let document = try PDFProtection.semanticDocument(asset(hash))
            guard document.allowsCopying else { throw NoteError.invalid("原件权限禁止提取文字") }
            cached = (hash,document)
        }
        guard let page = cached?.1.page(at:index) else { throw NoteError.invalid("PDF 源页不存在") }
        return page
    }

    public func text(hash: String, index: Int) throws -> String {
        try autoreleasepool { try page(hash,index).string ?? "" }
    }

    public func rectangles(for hit: PDFTextHit) throws -> [PageBox] {
        try autoreleasepool {
            let page = try page(hit.hash,hit.sourceIndex)
            guard let selection = page.selection(for:NSRange(location:hit.start,length:hit.length)) else {
                throw NoteError.invalid("无法定位此 PDF 字符范围")
            }
            return try Self.lineBounds(selection,on:page)
        }
    }

    public struct Passage: Equatable, Sendable {
        public let text: String
        public let boxes: [PageBox]
    }

    // Only the current source page is indexed. The bins keep Pencil moves local on dense pages.
    fileprivate struct GlyphIndex: Sendable {
        struct Glyph: Sendable {
            let index: Int
            let box: CGRect
        }
        var rows = [Int:[Glyph]]()
        var boundsByOffset = [Int:CGRect]()
        var lineByOffset = [Int:Int]()
        init(_ page:PDFPage, body:NSString) {
            if body.length > 0,let all = page.selection(for:NSRange(location:0,length:body.length)) {
                for (lineID,line) in all.selectionsByLine().enumerated() {
                    for n in 0..<line.numberOfTextRanges(on:page) {
                        let range = line.range(at:n,on:page)
                        guard range.location != NSNotFound,NSMaxRange(range) <= body.length else { continue }
                        for i in range.location..<NSMaxRange(range) { lineByOffset[i] = lineID }
                    }
                }
            }
            var offset = 0
            while offset < body.length {
                let range = body.rangeOfComposedCharacterSequence(at:offset)
                let i = offset
                offset = NSMaxRange(range)
                let unit = body.character(at:i)
                guard unit != 0xfffc,!Self.isSpace(unit),
                      let selected = page.selection(for:range) else { continue }
                // PDFKit's characterBounds index can diverge from NSString offsets after images
                // or synthetic newlines. Use the same text-range API for content and geometry.
                let box = selected.bounds(for:page).standardized
                guard !box.isEmpty,!box.isInfinite,abs(box.midY) < 1e7,box.height < 1000 else { continue }
                boundsByOffset[i] = box
                let margin = min(5,box.height*0.25)
                for row in Int(floor((box.minY-margin)/32))...Int(floor((box.maxY+margin)/32)) {
                    rows[row,default:[]].append(Glyph(index:i,box:box))
                }
            }
        }
        static func isSpace(_ unit:unichar) -> Bool {
            UnicodeScalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
        }
        func hit(_ point:CGPoint) -> Glyph? {
            guard point.y.isFinite, abs(point.y) < 1e7 else { return nil }
            var winner:Glyph?
            var best = Double.infinity
            for glyph in rows[Int(floor(point.y/32))] ?? [] {
                let box = glyph.box
                let dx = max(box.minX-point.x,point.x-box.maxX,0)
                let dy = max(box.minY-point.y,point.y-box.maxY,0)
                guard dx <= min(8,box.height*0.45),dy <= min(5,box.height*0.25) else { continue }
                let distance = hypot(dx,dy)
                if distance < best || (distance == best && winner.map({
                    hypot(point.x-box.midX,point.y-box.midY) < hypot(point.x-$0.box.midX,point.y-$0.box.midY)
                }) == true) { winner = glyph; best = distance }
            }
            return winner
        }
    }
    private var glyphs:(hash:String,index:Int,body:NSString,grid:GlyphIndex)?

    public struct MarkerSelection: Sendable {
        fileprivate let grid:GlyphIndex
        fileprivate let text:String
        fileprivate let first:GlyphIndex.Glyph
        fileprivate let mapping:PageMapping
        public var anchorBox:PageBox { mapping.canonical(Self.pageBox(first.box)) }

        private static func pageBox(_ box:CGRect) -> PageBox {
            PageBox(x:box.minX,y:box.minY,width:box.width,height:box.height)
        }

        package var anchorOffset:Int { first.index }

        package func endpoint(at end:Point) -> Int? {
            let source = mapping.source(end)
            return grid.hit(CGPoint(x:source.x,y:source.y))?.index
        }

        package func passage(through offset:Int) -> Passage? {
            guard grid.boundsByOffset[offset] != nil else { return nil }
            let body = text as NSString
            let offsets = min(first.index,offset)...max(first.index,offset)
            let length = NSMaxRange(body.rangeOfComposedCharacterSequence(at:offsets.upperBound))-offsets.lowerBound
            let range = NSRange(location:offsets.lowerBound,length:length)
            var boxes = [PageBox]()
            var run = CGRect.null, previous = CGRect.null
            var line:Int?
            for i in offsets {
                guard let box = grid.boundsByOffset[i] else { continue }
                let gap = max(box.height,previous.height)
                if !run.isNull && (line != grid.lineByOffset[i] || !previous.insetBy(dx:-gap,dy:-gap).intersects(box)) {
                    boxes.append(mapping.canonical(Self.pageBox(run))); run = .null
                }
                run = run.union(box); previous = box; line = grid.lineByOffset[i]
            }
            guard !run.isNull else { return nil }
            boxes.append(mapping.canonical(Self.pageBox(run)))
            let lineRects = boxes.map { CGRect(x:$0.x,y:$0.y,width:$0.width,height:$0.height) }
            let text = TextFlowNormalizer.normalize(body.substring(with:range),boxes:lineRects,vertical:mapping.rotation % 180 != 0)
            return Passage(text:text,boxes:boxes)
        }
    }

    private func indexedPage(_ page:PDFPage,hash:String,index:Int) -> (hash:String,index:Int,body:NSString,grid:GlyphIndex) {
        if let glyphs,glyphs.hash == hash,glyphs.index == index { return glyphs }
        let body = (page.string ?? "") as NSString
        let value = (hash,index,body,GlyphIndex(page,body:body))
        glyphs = value
        return value
    }

    /// Immutable geometry for UIKit text selection. Positions are UTF-16 offsets into the
    /// original PDF string, including synthetic spaces and composed characters.
    public struct PageText: Sendable {
        public let string: String
        fileprivate let grid: GlyphIndex
        let mapping: PageMapping
        package var vertical: Bool { mapping.rotation % 180 != 0 }

        package func glyph(at point:CGPoint) -> (offset:Int, box:CGRect)? {
            let source = mapping.source(Point(point.x,point.y))
            guard let glyph = grid.hit(CGPoint(x:source.x,y:source.y)) else { return nil }
            return (glyph.index,canonical(glyph.box))
        }

        private func canonical(_ rect:CGRect) -> CGRect {
            let box = mapping.canonical(PageBox(x:rect.minX,y:rect.minY,width:rect.width,height:rect.height))
            return CGRect(x:box.x,y:box.y,width:box.width,height:box.height)
        }

        package func normalizedText(in range:NSRange) -> String {
            let raw = (string as NSString).substring(with:range)
            return TextFlowNormalizer.normalize(raw,boxes:lines(in:range),vertical:vertical)
        }

        package func lines(in range:NSRange) -> [CGRect] {
            var result = [CGRect]()
            var run = CGRect.null, previous = CGRect.null
            var line:Int?
            for offset in range.location..<NSMaxRange(range) {
                guard let box = grid.boundsByOffset[offset] else { continue }
                let gap = max(box.height,previous.height)
                if !run.isNull && (grid.lineByOffset[offset] != line || !previous.insetBy(dx:-gap,dy:-gap).intersects(box)) {
                    result.append(canonical(run)); run = .null
                }
                run = run.union(box); previous = box; line = grid.lineByOffset[offset]
            }
            if !run.isNull { result.append(canonical(run)) }
            return result
        }

        package func caret(at offset:Int) -> CGRect {
            let body = string as NSString
            for (index, trailing) in [(offset,false),(offset-1,true)] where index >= 0 && index < body.length {
                let start = body.rangeOfComposedCharacterSequence(at:index).location
                if let rect = grid.boundsByOffset[start] {
                    return canonical(CGRect(x:trailing ? rect.maxX : rect.minX,y:rect.minY,width:1,height:rect.height))
                }
            }
            return .zero
        }

        package func insertionOffset(at point:CGPoint) -> Int? {
            guard let glyph = glyph(at:point) else { return nil }
            let trailing:Bool
            switch mapping.rotation {
            case 90: trailing = point.y > glyph.box.midY
            case 180: trailing = point.x < glyph.box.midX
            case 270: trailing = point.y < glyph.box.midY
            default: trailing = point.x > glyph.box.midX
            }
            return trailing ? NSMaxRange((string as NSString).rangeOfComposedCharacterSequence(at:glyph.offset)) : glyph.offset
        }
    }

    public func selectableText(hash:String,index:Int,mapping:PageMapping) throws -> PageText? {
        try autoreleasepool {
            let data = indexedPage(try page(hash,index),hash:hash,index:index)
            guard !data.grid.boundsByOffset.isEmpty else { return nil }
            return PageText(string:data.body as String,grid:data.grid,mapping:mapping)
        }
    }

    /// Resolve identical words by verifying their frozen line rectangles against the source glyphs.
    public func highlightGlyphs(hash:String,index:Int,mapping:PageMapping,text:String,boxes:[PageBox]) throws -> [HighlightGlyph]? {
        let data = try indexedPage(page(hash,index),hash:hash,index:index)
        var start = 0
        guard !text.isEmpty, !boxes.isEmpty else { return nil }
        while start < data.body.length {
            let match = data.body.range(of:text,options:.literal,range:NSRange(location:start,length:data.body.length-start))
            guard match.location != NSNotFound else { break }
            start = NSMaxRange(data.body.rangeOfComposedCharacterSequence(at:match.location))
            var glyphs = [HighlightGlyph]()
            var covered = Array(repeating:CGRect.null,count:boxes.count)
            var complete = true
            for i in match.location..<NSMaxRange(match) {
                guard let raw = data.grid.boundsByOffset[i] else { continue }
                let box = mapping.canonical(PageBox(x:raw.minX,y:raw.minY,width:raw.width,height:raw.height))
                let rect = CGRect(x:box.x,y:box.y,width:box.width,height:box.height)
                    .intersection(CGRect(x:0,y:0,width:mapping.width,height:mapping.height))
                guard !rect.isNull, !rect.isEmpty else { continue }
                guard let line = boxes.firstIndex(where:{
                    CGRect(x:$0.x,y:$0.y,width:$0.width,height:$0.height).insetBy(dx:-0.02,dy:-0.02).contains(rect)
                }) else { complete = false; break }
                covered[line] = covered[line].union(rect)
                glyphs.append(HighlightGlyph(offset:i-match.location,line:line,
                    box:PageBox(x:rect.minX,y:rect.minY,width:rect.width,height:rect.height)))
            }
            if complete && zip(covered,boxes).allSatisfy({ r,b in
                !r.isNull && abs(r.minX-b.x)<0.02 && abs(r.maxX-b.maxX)<0.02 &&
                abs(r.minY-b.y)<0.02 && abs(r.maxY-b.maxY)<0.02
            }) { return glyphs }
        }
        return nil
    }

    public func markerSelection(hash:String,index:Int,mapping:PageMapping,from start:Point) throws -> MarkerSelection? {
        try autoreleasepool {
            let data = indexedPage(try page(hash,index),hash:hash,index:index)
            let point = mapping.source(start)
            guard let first = data.grid.hit(CGPoint(x:point.x,y:point.y)) else { return nil }
            return MarkerSelection(grid:data.grid,text:data.body as String,first:first,mapping:mapping)
        }
    }

    public func passage(hash: String, index: Int, mapping: PageMapping, from start: Point, to end: Point?) throws -> Passage? {
        try autoreleasepool {
            let page = try page(hash,index)
            guard page.document?.allowsCopying == true else { throw NoteError.invalid("原件权限禁止复制文字") }
            func source(_ point: Point) -> CGPoint {
                let mapped = mapping.source(point)
                return CGPoint(x:mapped.x,y:mapped.y)
            }
            let glyphs = indexedPage(page,hash:hash,index:index)
            guard let first = glyphs.grid.hit(source(start)) else { return nil }
            let selection:PDFSelection?
            if let end {
                guard let last = glyphs.grid.hit(source(end)) else { return nil }
                let range = NSRange(location:min(first.index,last.index),length:abs(first.index-last.index)+1)
                selection = page.selection(for:glyphs.body.rangeOfComposedCharacterSequences(for:range))
            } else {
                selection = page.selectionForWord(at:CGPoint(x:first.box.midX,y:first.box.midY))
                    ?? page.selection(for:glyphs.body.rangeOfComposedCharacterSequence(at:first.index))
            }
            guard let selection,let text = selection.string,!text.isEmpty else { return nil }
            let boxes = Self.glyphBoxes(selection,on:page,grid:glyphs.grid)
            guard !boxes.isEmpty else { return nil }
            let lineBoxes = (selection.selectionsByLine().isEmpty ? [selection] : selection.selectionsByLine())
                .map { $0.bounds(for:page) }
            let normalized = TextFlowNormalizer.normalize(text,boxes:lineBoxes,vertical:mapping.rotation % 180 != 0)
            return Passage(text:normalized,boxes:boxes.map(mapping.canonical))
        }
    }

    private static func glyphBoxes(_ selection:PDFSelection,on page:PDFPage,grid:GlyphIndex) -> [PageBox] {
        var boxes = [PageBox]()
        let lines = selection.selectionsByLine()
        for line in lines.isEmpty ? [selection] : lines {
            for n in 0..<line.numberOfTextRanges(on:page) {
                let range = line.range(at:n,on:page)
                guard range.location != NSNotFound,NSMaxRange(range) <= page.numberOfCharacters else { continue }
                var run = CGRect.null
                var previous = CGRect.null
                func appendRun() {
                    if !run.isNull { boxes.append(PageBox(x:run.minX,y:run.minY,width:run.width,height:run.height)) }
                }
                for i in range.location..<NSMaxRange(range) {
                    guard let box = grid.boundsByOffset[i] else { continue }
                    let gap = max(previous.height,box.height)
                    if !previous.isNull && !previous.insetBy(dx:-gap,dy:-gap).intersects(box) {
                        appendRun(); run = .null
                    }
                    run = run.union(box); previous = box
                }
                appendRun()
            }
        }
        return boxes
    }

    private static func lineBounds(_ selection: PDFSelection,on page: PDFPage) throws -> [PageBox] {
        let lines = selection.selectionsByLine()
        let rects = (lines.isEmpty ? [selection] : lines).compactMap { part -> PageBox? in
            let b = part.bounds(for:page)
            guard !b.isNull, !b.isInfinite, b.width>0, b.height>0 else { return nil }
            return PageBox(x:b.minX,y:b.minY,width:b.width,height:b.height)
        }
        guard !rects.isEmpty else { throw NoteError.invalid("PDF 文字层未提供可高亮的位置") }
        return rects
    }
}
