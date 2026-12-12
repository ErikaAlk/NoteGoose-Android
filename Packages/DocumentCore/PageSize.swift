import Foundation

extension PageBox {
    public var isFiniteRectangle: Bool {
        [x,y,maxX,maxY,width,height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }

    public func contains(_ box: PageBox) -> Bool {
        x <= box.x && y <= box.y && maxX >= box.maxX && maxY >= box.maxY
    }

    func enclosing(_ other: PageBox) -> PageBox {
        let left = min(x,other.x), bottom = min(y,other.y)
        return PageBox(x:left,y:bottom,width:max(maxX,other.maxX)-left,height:max(maxY,other.maxY)-bottom)
    }
}

public extension NotePage {
    /// Bounds in the current upright coordinate system, before changing the sheet.
    func resized(to bounds: PageBox) throws -> NotePage {
        // 200 inches in default PDF user space. An already larger imported axis can be retained.
        guard bounds.isFiniteRectangle, bounds.width <= max(14400,mapping.width),
              bounds.height <= max(14400,mapping.height) else { throw NoteError.invalid("页面尺寸无效或超出可用范围") }
        let first = mapping.source(Point(bounds.x,bounds.y)), last = mapping.source(Point(bounds.maxX,bounds.maxY))
        let crop = PageBox(x:min(first.x,last.x),y:min(first.y,last.y),
                           width:abs(last.x-first.x),height:abs(last.y-first.y))
        let next = try PageMapping(crop:crop,rotation:mapping.rotation)
        guard next != mapping else { return self }
        let retained = (retainedCrop ?? physicalMapping.crop).enclosing(crop)
        guard retained.isFiniteRectangle else { throw NoteError.invalid("纸面范围无效") }
        return NotePage(id:id,mapping:next,sourceIndex:sourceIndex,hasSourceAnnotations:hasSourceAnnotations,
                        template:template,assetHash:assetHash,originalMapping:next == physicalMapping ? nil : physicalMapping,
                        retainedCrop:retained).withBookmarks(bookmarks ?? [])
    }
}
