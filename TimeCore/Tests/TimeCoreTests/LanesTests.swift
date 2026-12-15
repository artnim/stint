import XCTest
@testable import TimeCore

final class LanesTests: XCTestCase {
    private func check(_ ranges: [(Double, Double)], _ expected: [[Int]], line: UInt = #line) {
        let result = lanes(ranges.map { (Date(timeIntervalSince1970: $0.0), Date(timeIntervalSince1970: $0.1)) })
        XCTAssertEqual(result.map { [$0.lane, $0.count] }, expected, line: line)
    }
    func testLanes() {
        check([], [])
        check([(0, 10), (10, 20)], [[0, 1], [0, 1]])                         // touching is not overlapping
        check([(0, 10), (5, 15)], [[0, 2], [1, 2]])
        check([(0, 30), (5, 10), (10, 20), (40, 50)], [[0, 2], [1, 2], [1, 2], [0, 1]])   // a lane is used again
        check([(0, 10), (2, 12), (4, 14)], [[0, 3], [1, 3], [2, 3]])
    }
}
