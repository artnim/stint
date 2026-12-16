import XCTest
@testable import TimeCore

final class ActivityLogTests: XCTestCase {
    func testRepoFullNameFromRemoteForms() {
        XCTAssertEqual(ActivityLog.repoFullName(fromRemote: "git@github.com:artnim/Stint.git"), "artnim/Stint")
        XCTAssertEqual(ActivityLog.repoFullName(fromRemote: "https://github.com/artnim/Stint"), "artnim/Stint")
        XCTAssertEqual(ActivityLog.repoFullName(fromRemote: "https://github.com/artnim/Stint.git/"), "artnim/Stint")
        XCTAssertEqual(ActivityLog.repoFullName(fromRemote: "ssh://git@github.com/artnim/Stint.git"), "artnim/Stint")
        XCTAssertEqual(ActivityLog.repoFullName(fromRemote: "https://gitlab.com/group/sub/name.git"), "sub/name")
        XCTAssertNil(ActivityLog.repoFullName(fromRemote: ""))
        XCTAssertNil(ActivityLog.repoFullName(fromRemote: "/local/path"))   // no host: not a remote
        XCTAssertNil(ActivityLog.repoFullName(fromRemote: "git@github.com:onlyone.git"))
    }

    func testParseKeepsOnlyCompleteLines() {
        let text = """
        2026-12-01T10:27:59Z\t/w/scm\tfeature/gh-issue-1766-x\tgit@github.com:Artnim/AltensoSCM.git
        2026-12-01T10:28:10Z\t/w/scm\t\thttps://github.com/artnim/AltensoSCM
        2026-12-01T10:29:00Z\t/w/notes\tmain
        2026-12-01T10:29:30Z\t/w/notes\tmain\t
        not-a-date\t/w/scm\tmain\tgit@github.com:artnim/AltensoSCM.git
        """
        let lines = ActivityLog.parse(text)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].date, ISO8601DateFormatter().date(from: "2026-12-01T10:27:59Z"))
        XCTAssertEqual(lines[0].branch, "feature/gh-issue-1766-x")
        XCTAssertEqual(lines[0].repoFullName, "Artnim/AltensoSCM")
        XCTAssertEqual(lines[0].repoKey, "artnim/altensoscm")
        XCTAssertEqual(lines[1].branch, "")
    }

    func testReadMissingFileIsEmpty() {
        XCTAssertEqual(ActivityLog.read(at: URL(fileURLWithPath: "/nonexistent/prompt-activity.tsv")), [])
    }

    func testReadSkipsPartialFirstLine() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: url) }
        let line = "2026-12-01T10:27:59Z\t/w/scm\tmain\tgit@github.com:artnim/AltensoSCM.git\n"
        let size = line.utf8.count
        try String(repeating: line, count: 10).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(ActivityLog.read(at: url, maxBytes: size * 2 + size / 2).count, 2)   // cut inside the remote URL
        XCTAssertEqual(ActivityLog.read(at: url, maxBytes: size * 2 + 60).count, 2)         // cut inside the timestamp
        XCTAssertEqual(ActivityLog.read(at: url, maxBytes: size * 2).count, 2)              // cut on a line boundary
        XCTAssertEqual(ActivityLog.read(at: url).count, 10)                                 // smaller than the limit
    }

    func testReadSkipsLinesBeforeSince() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString).tsv")
        defer { try? FileManager.default.removeItem(at: url) }
        try ["2026-12-14T23:59:59Z", "2026-12-15T08:00:00Z", "2026-12-15T09:00:00Z"]
            .map { "\($0)\t/x\tmain\tgit@github.com:a/b.git\n" }.joined().write(to: url, atomically: true, encoding: .utf8)
        let since = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T08:00:00Z"))
        XCTAssertEqual(ActivityLog.read(at: url, since: since).map(\.date), [since, since + 3600])
        XCTAssertEqual(ActivityLog.read(at: url).count, 3)
    }
}
