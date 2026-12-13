import Foundation
import Testing

@testable import DispatchCore

struct PublishExistingTests {
  let tmp: URL
  let releaseDir: URL
  let config: ResolvedConfig
  let zipSize = 42

  init() throws {
    tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-publish-\(UUID().uuidString)")
    releaseDir = tmp.appending(path: "repo/build/releases/Posta-0.4.11-1-20261208-120000")
    let casks = tmp.appending(path: "tap/Casks")
    let fm = FileManager.default
    try fm.createDirectory(at: releaseDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: casks, withIntermediateDirectories: true)
    try """
      cask "posta" do
        version "0.4.10"
        sha256 "\(String(repeating: "0", count: 64))"
        depends_on macos: :sonoma
      end

      """.write(to: casks.appending(path: "posta.rb"), atomically: true, encoding: .utf8)
    try Data(repeating: 7, count: zipSize).write(to: releaseDir.appending(path: "Posta-0.4.11.zip"))
    try LatestJSON(version: "0.4.11", notes: "x").encoded().write(to: releaseDir.appending(path: "latest.json"))
    try Data(Self.appcast(version: "0.4.11", signature: "local", length: zipSize).utf8)
      .write(to: releaseDir.appending(path: "appcast.xml"))
    config = try ResolvedConfig(
      config: AppConfig(app: "Posta", build: .init(kind: .xcodeproj)), repoRoot: tmp.appending(path: "repo"),
      environment: ["TAP_DIR": tmp.appending(path: "tap").path(percentEncoded: false)], user: .fixture)
  }

  static func appcast(version: String, signature: String, length: Int) -> String {
    (try? Appcast(
      appName: "Posta", shortVersion: version, bundleVersion: version, minimumSystemVersion: "14.0",
      notesHTML: "<ul>\n<li>x</li>\n</ul>",
      downloadURL: "https://casks.example.com/posta/Posta-\(version).zip",
      signature: SparkleSignature(edSignature: signature, length: length), date: Date(timeIntervalSince1970: 0)
    ).xml()) ?? ""
  }

  /// Serves `appcast` until an upload replaces it, and answers the tap check.
  func runner(serving appcast: String?) -> FakeRunner {
    let runner = FakeRunner()
    let tap = config.tapDir!.resolvingSymlinksInPath().path(percentEncoded: false)
    let releaseDir = self.releaseDir
    nonisolated(unsafe) var served: [String: String] = [:]
    if let appcast { served["appcast.xml"] = appcast }
    runner.handler = { args in
      switch args[0] {
      case "git" where args.contains("rev-parse"):
        return CommandResult(status: 0, output: tap + "\n")
      case "rsync":
        let file = URL(filePath: args[4]).lastPathComponent
        if file == "latest.json" || file == "appcast.xml" {
          served[file] = try? String(contentsOf: releaseDir.appending(path: file), encoding: .utf8)
        }
        return CommandResult(status: 0)
      case "curl" where args[1] == "-fsSI":
        return CommandResult(status: 0, output: "content-length: 42\n")
      case "curl":
        let name = URL(string: args.last!)!.lastPathComponent
        return served[name].map { CommandResult(status: 0, output: $0) } ?? CommandResult(status: 22)
      default:
        return nil
      }
    }
    return runner
  }

  func rsyncedFiles(_ runner: FakeRunner) -> [String] {
    runner.calls.filter { $0[0] == "rsync" }.map { URL(filePath: $0[4]).lastPathComponent }
  }

  @Test func publishesANotYetServedRelease() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = runner(serving: Self.appcast(version: "0.4.10", signature: "old", length: 1))
    let outcome = try PublishExisting(config: config, runner: runner).run(releaseDir: releaseDir)
    #expect(outcome == .init(feedsUploaded: true, caskUpdated: true))
    #expect(rsyncedFiles(runner) == ["Posta-0.4.11.zip", "latest.json", "appcast.xml", "Posta-0.4.11.zip"])
    #expect(try String(contentsOf: config.caskPath!, encoding: .utf8).contains(#"version "0.4.11""#))
  }

  @Test func finishesARunThatStoppedAfterTheAppcast() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = runner(serving: Self.appcast(version: "0.4.11", signature: "local", length: zipSize))
    let outcome = try PublishExisting(config: config, runner: runner).run(releaseDir: releaseDir)
    #expect(outcome == .init(feedsUploaded: false, caskUpdated: true))
    #expect(rsyncedFiles(runner) == ["Posta-0.4.11.zip"])  // only the latest copy
  }

  @Test func runningTwiceChangesNothingTheSecondTime() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = runner(serving: nil)
    let publish = PublishExisting(config: config, runner: runner)
    _ = try publish.run(releaseDir: releaseDir)
    let second = try publish.run(releaseDir: releaseDir)
    #expect(second == .init(feedsUploaded: false, caskUpdated: false))
  }

  @Test func refusesWhenOtherBytesAreServed() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = runner(serving: Self.appcast(version: "0.4.11", signature: "other", length: zipSize))
    #expect(throws: PipelineError.otherBytesServed("0.4.11")) {
      try PublishExisting(config: config, runner: runner).run(releaseDir: releaseDir)
    }
    #expect(rsyncedFiles(runner).isEmpty)
  }

  @Test func refusesWhenANewerVersionIsServed() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = runner(serving: Self.appcast(version: "0.5.0", signature: "x", length: 1))
    #expect(throws: PipelineError.alreadyServed(version: "0.4.11", served: "0.5.0")) {
      try PublishExisting(config: config, runner: runner).run(releaseDir: releaseDir)
    }
  }

  @Test func refusesAnAppcastForAnotherZip() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    try Data(repeating: 1, count: 99).write(to: releaseDir.appending(path: "Posta-0.4.11.zip"))
    #expect(throws: PipelineError.self) {
      try PublishExisting(config: config, runner: runner(serving: nil)).run(releaseDir: releaseDir)
    }
  }

  @Test func withoutSparkleLatestJSONIsTheRecord() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let noSparkle = try ResolvedConfig(
      config: AppConfig(app: "Posta", build: .init(kind: .xcodeproj), sparkle: false),
      repoRoot: tmp.appending(path: "repo"),
      environment: ["TAP_DIR": tmp.appending(path: "tap").path(percentEncoded: false)], user: .fixture)
    let zip = releaseDir.appending(path: "Posta-0.4.11.zip")
    let sha = try FileDigest.sha256(of: zip)
    try LatestJSON(version: "0.4.11", notes: "x", url: "u", sha256: sha).encoded()
      .write(to: releaseDir.appending(path: "latest.json"))
    try FileManager.default.removeItem(at: releaseDir.appending(path: "appcast.xml"))
    let contents = releaseDir.appending(path: "export/Posta.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleShortVersionString": "0.4.11", "CFBundleVersion": "0.4.11",
      "CFBundleExecutable": "Posta", "LSMinimumSystemVersion": "14.0",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))

    let runner = runner(serving: nil)
    let publish = PublishExisting(config: noSparkle, runner: runner)
    let first = try publish.run(releaseDir: releaseDir)
    #expect(first == .init(feedsUploaded: true, caskUpdated: true))
    #expect(rsyncedFiles(runner) == ["Posta-0.4.11.zip", "latest.json", "Posta-0.4.11.zip"])
    #expect(try publish.run(releaseDir: releaseDir) == .init(feedsUploaded: false, caskUpdated: false))
  }

  @Test func latestJSONPinsTheZipOnlyWithoutSparkle() throws {
    #expect(String(decoding: try LatestJSON(version: "1", notes: "n").encoded(), as: UTF8.self)
      == #"{"notes":"n","version":"1"}"#)
    let pinned = LatestJSON(version: "1", notes: "n", url: "https://x/A-1.zip", sha256: "ab")
    #expect(String(decoding: try pinned.encoded(), as: UTF8.self)
      == #"{"notes":"n","sha256":"ab","url":"https://x/A-1.zip","version":"1"}"#)
  }

  @Test func sparkleOffNeedsLatestJSON() {
    #expect(throws: ConfigError.noReleaseRecord) {
      try ResolvedConfig(
        config: AppConfig(app: "A", build: .init(kind: .xcodeproj), latestJSON: false, sparkle: false),
        repoRoot: URL(filePath: "/r"), user: .fixture)
    }
  }

  @Test func findsTheNewestReleaseFolder() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(
      at: config.releasesRoot.appending(path: "Posta-0.4.11-1-20261207-090000"), withIntermediateDirectories: true)
    let info = VersionInfo(version: "0.4.11", buildNumber: "1", minimumSystemVersion: "14.0")
    #expect(PublishExisting(config: config, runner: FakeRunner()).newestRelease(for: info)?.lastPathComponent
      == "Posta-0.4.11-1-20261208-120000")
  }

  @Test func parsesTheLiveAppcastLayout() throws {
    let item = try #require(Appcast.firstItem(in: Self.appcast(version: "0.4.10", signature: "abc=", length: 11)))
    #expect(item.shortVersion == "0.4.10")
    #expect(item.edSignature == "abc=")
    #expect(item.length == 11)
    #expect(item.minimumSystemVersion == "14.0")
    #expect(item.downloadURL == "https://casks.example.com/posta/Posta-0.4.10.zip")
  }
}
