import Foundation

public enum PageRanges {
    public static func indices(_ input: String, count: Int) throws -> [Int] {
        let text = input.folding(options:.widthInsensitive,locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:"、",with:",").replacingOccurrences(of:"–",with:"-")
        var result = [Int](), seen = Set<Int>()
        func number(_ value: Substring) throws -> Int {
            let clean = value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf8.allSatisfy({ (48...57).contains($0) }),
                  let n = Int(clean), n >= 1, n <= count else { throw NoteError.invalid(String(localized: "页码应在 1 到 \(count) 之间")) }
            return n
        }
        for entry in text.split(separator:",",omittingEmptySubsequences:false) {
            let limits = entry.split(separator:"-",omittingEmptySubsequences:false)
            guard (1...2).contains(limits.count) else { throw NoteError.invalid("页码范围格式无效") }
            let first = try number(limits[0]), last = try number(limits[limits.count-1])
            guard first <= last else { throw NoteError.invalid("页码范围终点小于起点") }
            for n in first...last {
                guard seen.insert(n).inserted else { throw NoteError.invalid(String(localized: "第 \(n) 页重复出现")) }
                result.append(n-1)
            }
        }
        guard !result.isEmpty else { throw NoteError.invalid("请至少选择一页") }
        return result
    }
}
