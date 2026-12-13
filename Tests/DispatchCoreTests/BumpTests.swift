import Foundation
import Testing

@testable import DispatchCore

struct VersionBumpTests {
  @Test func computesTheNextVersion() throws {
    #expect(try VersionBump.next("0.4.12", .patch) == "0.4.13")
    #expect(try VersionBump.next("0.4.12", .minor) == "0.5.0")
    #expect(try VersionBump.next("0.4.12", .major) == "1.0.0")
    #expect(try VersionBump.next("2.4", .patch) == "2.4.1")
    #expect(try VersionBump.next("0.1.5.54", .patch) == "0.1.6.0")
    #expect(try VersionBump.next("0.4.12", .build) == "0.4.12")
    #expect(throws: BumpError.notNumeric("1.0-beta")) { try VersionBump.next("1.0-beta", .patch) }
    #expect(try VersionBump.nextBuild("59") == "60")
    #expect(throws: BumpError.buildNotNumeric("0.4.12")) { try VersionBump.nextBuild("0.4.12") }
  }

  @Test func replacesPbxprojAndYamlSettings() {
    let pbx = """
      				CURRENT_PROJECT_VERSION = 1;
      				MARKETING_VERSION = 0.4.12;
      				MARKETING_VERSION = 0.4.12;
      				OTHER_MARKETING_VERSION = 0.4.12;
      """
    let r = VersionBump.replaceSetting("MARKETING_VERSION", from: "0.4.12", to: "0.4.13", in: pbx)
    #expect(r.count == 2)
    #expect(r.text.contains("\t\t\t\tMARKETING_VERSION = 0.4.13;"))
    #expect(r.text.contains("OTHER_MARKETING_VERSION = 0.4.12;"))

    let yml = """
      settings:
        base:
          MARKETING_VERSION: "0.1.16"
          CURRENT_PROJECT_VERSION: 24
          CFBundleVersion: "$(CURRENT_PROJECT_VERSION)"
      """
    let m = VersionBump.replaceSetting("MARKETING_VERSION", from: "0.1.16", to: "0.1.17", in: yml)
    #expect(m.count == 1 && m.text.contains(#"MARKETING_VERSION: "0.1.17""#))
    let b = VersionBump.replaceSetting("CURRENT_PROJECT_VERSION", from: "24", to: "25", in: m.text)
    #expect(b.count == 1 && b.text.contains("CURRENT_PROJECT_VERSION: 25\n"))
    // A different value is left alone.
    #expect(VersionBump.replaceSetting("CURRENT_PROJECT_VERSION", from: "2", to: "3", in: yml).count == 0)
  }

  @Test func addsTheChangelogHeading() {
    let plain = "# Changelog\n\n## [0.4.12] - 2026-12-09\n\n- Old.\n"
    #expect(VersionBump.addChangelogSection(plain, version: "0.4.13", date: "2026-12-14")
      == "# Changelog\n\n## [0.4.13] - 2026-12-14\n\n\n## [0.4.12] - 2026-12-09\n\n- Old.\n")
    let unreleased = "# Changelog\n\n## [Unreleased]\n\n- New.\n\n## [0.1.0] - 2026-12-13\n"
    let moved = VersionBump.addChangelogSection(unreleased, version: "0.2.0", date: "2026-12-14")
    #expect(moved == "# Changelog\n\n## [Unreleased]\n\n## [0.2.0] - 2026-12-14\n\n- New.\n\n## [0.1.0] - 2026-12-13\n")
    #expect(Changelog(markdown: moved).firstBullet(for: "0.2.0") == "New.")
  }

  @Test func bumpsAnXcodeGenProject() throws {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-bump-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fm = FileManager.default
    try fm.createDirectory(at: tmp.appending(path: "Demo.xcodeproj"), withIntermediateDirectories: true)
    try "settings:\n  base:\n    MARKETING_VERSION: \"1.2.3\"\n    CURRENT_PROJECT_VERSION: 41\n"
      .write(to: tmp.appending(path: "project.yml"), atomically: true, encoding: .utf8)
    try "# Changelog\n\n## [1.2.3] - 2026-01-01\n\n- One.\n"
      .write(to: tmp.appending(path: "CHANGELOG.md"), atomically: true, encoding: .utf8)
    let config = try ResolvedConfig(
      config: AppConfig(app: "Demo", build: .init(kind: .xcodegen)), repoRoot: tmp, user: .fixture)
    let runner = FakeRunner()
    runner.responses["xcodebuild -project"] = CommandResult(
      status: 0,
      output: "    MARKETING_VERSION = 1.2.3\n    CURRENT_PROJECT_VERSION = 41\n    MACOSX_DEPLOYMENT_TARGET = 14.0\n")
    runner.responses["git -C"] = CommandResult(
      status: 0, output: "project.yml\nCHANGELOG.md\nSources/Version.swift\n")

    let result = try VersionBumper(config: config, runner: runner)
      .run(part: .minor, date: Date(timeIntervalSince1970: 1_797_000_000))
    #expect(result.version == "1.3.0" && result.build == "42")
    #expect(result.edited == ["project.yml", "CHANGELOG.md"])
    #expect(result.otherMentions == ["Sources/Version.swift"])
    let yml = try String(contentsOf: tmp.appending(path: "project.yml"), encoding: .utf8)
    #expect(yml.contains(#"MARKETING_VERSION: "1.3.0""#) && yml.contains("CURRENT_PROJECT_VERSION: 42"))
    let changelog = try String(contentsOf: tmp.appending(path: "CHANGELOG.md"), encoding: .utf8)
    #expect(changelog.contains("## [1.3.0] - "))
    #expect(runner.calls.filter { $0.first == "xcodegen" }.count == 2)  // before reading and after editing

    #expect(throws: BumpError.sectionExists("1.2.3")) {
      try VersionBumper(config: config, runner: runner).run(part: .patch, version: "1.2.3")
    }
  }

  @Test func tagsAndPushesTheTap() throws {
    let config = try ResolvedConfig(
      config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj)), repoRoot: URL(filePath: "/repo"),
      user: .fixture)
    let runner = FakeRunner()
    runner.handler = { args in
      args.contains("rev-parse") ? CommandResult(status: 1) : CommandResult(status: 0)
    }
    let publisher = Publisher(config: config, runner: runner)
    #expect(publisher.tagRelease(version: "1.2.0"))
    #expect(publisher.pushTap())
    let git = runner.calls.filter { $0.first == "git" }.map { Array($0.dropFirst(3)) }
    #expect(git == [
      ["rev-parse", "-q", "--verify", "refs/tags/v1.2.0"], ["tag", "-a", "v1.2.0", "-m", "Demo 1.2.0"],
      ["push", "origin", "v1.2.0"], ["push"],
    ])

    let existing = FakeRunner()
    #expect(!Publisher(config: config, runner: existing).tagRelease(version: "1.2.0"))
    #expect(!existing.calls.contains { $0.contains("tag") })
  }
}
