import CoreGraphics
import DocumentCore
import Foundation
import ImageEngine
import ObjectEngine
import TextEngine

public extension PageContent {
    func drawObjects(in context: CGContext, imageURLs: [String:URL], density: Double? = nil) throws {
        try PageObjectDrawing.draw(objects,in:context,imageURLs:imageURLs,density:density)
    }
}

public enum PageObjectDrawing {
    public static func draw(_ objects: [PageObject],in context: CGContext,imageURLs: [String:URL],density: Double? = nil) throws {
        for object in objects {
            try Task.checkCancellation()
            switch object {
            case .image(let image): try ImageSource.draw([image],urls:imageURLs,context:context,density:density)
            case .shape(let shape): ShapeDrawing.draw([shape],in:context)
            case .ink(let stroke): context.fillInk(stroke)
            case .text(let box): try TextBoxLayout.draw([box],in:context)
            }
        }
    }
}
