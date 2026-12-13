import Foundation
import Testing

@testable import DispatchCore

struct VersionTests {
  @Test func versionMatchesTheNewestChangelogRelease() throws {
    let changelog = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "CHANGELOG.md")
    let text = try String(contentsOf: changelog, encoding: .utf8)
    let newest = text.firstMatch(of: /^## \[(\d+\.\d+\.\d+)\]/.anchorsMatchLineEndings())
    #expect(newest.map { String($0.1) } == DispatchVersion.current)
  }
}
