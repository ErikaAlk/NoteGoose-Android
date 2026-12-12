import DocumentCore
import Foundation

/// Knock out tiny paper pores wholly inside the contact patch. Scan only rows
/// touched by its boundary; empty space between branches needs no grain search.
enum GraphiteGrain {
    private struct Row {
        var crossings = [(x:Double, sign:Int)]()
        var edges = [ClosedRange<Double>]()
    }
    private static let pitch = 0.96
    private static let clearance = 0.24

    private static func noise(_ column: Int,_ row: Int) -> UInt64 {
        var value = UInt64(truncatingIfNeeded:column) &* 0x9e3779b97f4a7c15
        value ^= UInt64(truncatingIfNeeded:row) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        return value ^ (value >> 27)
    }
    private static func rowY(_ row: Int) -> Double {
        (Double(row) + 0.35 + Double(noise(73,row) & 255)/850) * pitch
    }

    static func pores(in outline: [Point]) throws -> [[Point]] {
        guard var prior = outline.last else { return [] }
        guard outline.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 65536 && abs($0.y) <= 65536 }) else {
            throw NoteError.invalid("铅笔笔迹超出支持的页坐标范围")
        }
        var rows = [Int:Row]()
        for p in outline {
            let low = min(prior.y,p.y), high = max(prior.y,p.y)
            let dy = p.y-prior.y
            func x(at y: Double) -> Double { prior.x + (p.x-prior.x) * ((y-prior.y)/dy) }
            for row in Int(floor((low-clearance)/pitch))...Int(floor((high+clearance)/pitch)) {
                let y = rowY(row)
                let from = max(low,y-clearance), to = min(high,y+clearance)
                guard from <= to else { continue }
                let x1 = dy == 0 ? prior.x : x(at:from)
                let x2 = dy == 0 ? p.x : x(at:to)
                rows[row,default:Row()].edges.append(min(x1,x2)...max(x1,x2))
                if y >= low && y < high {
                    rows[row,default:Row()].crossings.append((x(at:y),dy < 0 ? 1 : -1))
                }
            }
            prior = p
        }
        var pores = [[Point]]()
        for row in rows.keys.sorted() {
            guard let data = rows[row] else { continue }
            let crossings = data.crossings.sorted { $0.x < $1.x }
            let edges = data.edges.sorted { $0.lowerBound < $1.lowerBound }
            let y = rowY(row)
            var winding = 0, edgeIndex = 0, start = 0.0
            for cross in crossings {
                if abs(winding) == 1 && cross.x-start > 2*clearance {
                    for col in Int(floor(start/pitch))...Int(floor(cross.x/pitch)) {
                        let bits = noise(col,row)
                        if bits & 7 == 0 { continue }
                        let x = (Double(col)+0.22+Double((bits>>8)&255)/460)*pitch
                        guard x > start+clearance && x < cross.x-clearance else { continue }
                        while edgeIndex < edges.count && edges[edgeIndex].upperBound < x-clearance { edgeIndex += 1 }
                        guard edgeIndex == edges.count || edges[edgeIndex].lowerBound > x+clearance else { continue }
                        let r = 0.12 + Double((bits>>24)&255)/2400
                        let h = 0.10 + Double((bits>>32)&255)/2200
                        // Reverse the surrounding winding so this ring is transparent.
                        let vertical = winding > 0 ? -h : h
                        pores.append([Point(x-r,y),Point(x,y-vertical),Point(x+r,y),Point(x+r*0.2,y+vertical)])
                    }
                }
                winding += cross.sign
                start = cross.x
            }
        }
        return pores
    }
}
