import Foundation
import CoreGraphics

/// Reflows text selected from a PDF text layer. PDFKit reports one newline per
/// visual line, even when the line break is only layout. This keeps paragraph
/// boundaries (blank lines, large vertical gaps, list starts) while joining
/// ordinary wrapped lines for copy, lookup, translation and sharing.
public enum TextFlowNormalizer {
    public static func normalize(_ text:String, boxes:[CGRect] = [], vertical:Bool = false) -> String {
        let canonical = text
            .replacingOccurrences(of:"\r\n",with:"\n")
            .replacingOccurrences(of:"\r",with:"\n")
        let lines = canonical.components(separatedBy:"\n")
        guard lines.count > 1 else { return canonical.trimmingCharacters(in:.whitespacesAndNewlines) }

        let sizes = boxes.compactMap { box -> CGFloat? in
            let value = vertical ? box.width : box.height
            return value.isFinite && value > 0 ? value : nil
        }.sorted()
        let median = sizes.isEmpty ? 12 : sizes[sizes.count/2]

        var output = ""
        var previousWasParagraph = true
        func appendLine(_ line:String,joinDirectly:Bool = false) {
            let trimmed = line.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if output.isEmpty {
                output = trimmed
            } else {
                if previousWasParagraph {
                    output += output.hasSuffix("\n") ? "\n" : "\n\n"
                } else if isListStart(trimmed) {
                    output += "\n"
                } else if joinDirectly || shouldJoinWithoutSpace(output,trimmed) {
                    // no separator
                } else {
                    output += " "
                }
                output += trimmed
            }
            previousWasParagraph = false
        }

        for (index,line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in:.whitespacesAndNewlines)
            if trimmed.isEmpty {
                previousWasParagraph = true
                continue
            }
            if index > 0 {
                if isParagraphGap(index,boxes:boxes,median:median,vertical:vertical) {
                    previousWasParagraph = true
                }
            }
            var joinDirectly = false
            if index > 0, shouldDropHyphen(output,trimmed) {
                output.removeLast(); joinDirectly = true
            }
            appendLine(line,joinDirectly:joinDirectly)
        }
        return output.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private static func isParagraphGap(_ index:Int, boxes:[CGRect], median:CGFloat, vertical:Bool) -> Bool {
        guard boxes.indices.contains(index),boxes.indices.contains(index-1) else { return false }
        let previous = boxes[index-1], current = boxes[index]
        let distance = vertical ? abs(current.midX-previous.midX) : abs(current.midY-previous.midY)
        return distance > max(median*1.55, median+8)
    }

    private static func isListStart(_ line:String) -> Bool {
        let value = line.drop(while:{ $0 == " " || $0 == "\t" })
        guard let first = value.first else { return false }
        if "•·▪◦‣–—*".contains(first) { return true }
        if first == "-" {
            return value.dropFirst().first == " "
        }
        var digits = 0
        for character in value {
            if character.isNumber { digits += 1; continue }
            if digits > 0,character == "." || character == ")" { return true }
            break
        }
        return false
    }

    private static func isListContinuation(_ output:String,_ next:String) -> Bool {
        guard let last = output.last else { return false }
        return last == ":" || last == ";" || last == ","
    }

    private static func shouldDropHyphen(_ output:String,_ next:String) -> Bool {
        guard let last = output.last,last == "-" || last == "‐" || last == "‑",
              let first = next.first else { return false }
        return first.isLowercase || first.isNumber
    }

    private static func shouldJoinWithoutSpace(_ output:String,_ next:String) -> Bool {
        guard let previous = output.last,let following = next.first else { return true }
        if previous == " " || following == " " { return true }
        if isCJK(previous) || isCJK(following) { return true }
        if "([{“‘".contains(previous) { return true }
        if ".,;:!?)]}”’".contains(following) { return true }
        return false
    }

    private static func isCJK(_ character:Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(scalar) ||
            (0x3040...0x30FF).contains(scalar) ||
            (0x3400...0x4DBF).contains(scalar) ||
            (0xAC00...0xD7AF).contains(scalar) ||
            (0xF900...0xFAFF).contains(scalar) ||
            (0x20000...0x2FA1F).contains(scalar)
    }
}
