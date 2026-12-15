import Foundation

/// Side-by-side places for ranges that overlap: each range's lane and how many lanes its group needs.
/// `ranges` must be sorted by start.
public func lanes(_ ranges: [(Date, Date)]) -> [(lane: Int, count: Int)] {
    var result: [(lane: Int, count: Int)] = []
    var ends: [Date] = []        // where each lane of the current group is taken until
    var groupStart = 0
    func closeGroup() { for i in groupStart..<result.count { result[i].count = ends.count } }
    for (start, end) in ranges {
        if let last = ends.max(), last <= start {
            closeGroup()
            groupStart = result.count
            ends = []
        }
        let lane = ends.firstIndex { $0 <= start } ?? ends.count
        if lane == ends.count { ends.append(end) } else { ends[lane] = end }
        result.append((lane, 0))
    }
    closeGroup()
    return result
}
