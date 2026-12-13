import Foundation
import Testing

@testable import DispatchCore

struct PublisherTests {
  let tmp: URL
  let config: ResolvedConfig
  let sha = String(repeating: "b", count: 64)

  init() throws {
    tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-pub-\(UUID().uuidString)")
    let casks = tmp.appending(path: "tap/Casks")
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    try """
      cask "posta" do
        version "0.4.9"
        sha256 "\(String(repeating: "0", count: 64))"
        depends_on macos: :sonoma
      end

      """.write(to: casks.appending(path: "posta.rb"), atomically: true, encoding: .utf8)
    try Data(repeating: 1, count: 42).write(to: tmp.appending(path: "Posta-0.4.10.zip"))
    try Data("{}".utf8).write(to: tmp.appending(path: "latest.json"))
    try Data("<rss/>".utf8).write(to: tmp.appending(path: "appcast.xml"))
    config = try ResolvedConfig(
      config: AppConfig(app: "Posta", build: .init(kind: .xcodeproj)), repoRoot: tmp,
      environment: ["TAP_DIR": tmp.appending(path: "tap").path(percentEncoded: false)], user: .fixture)
  }

  static func appcast(short: String, bundle: String) -> String {
    """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
    <sparkle:version>\(bundle)</sparkle:version><sparkle:shortVersionString>\(short)</sparkle:shortVersionString>
    </item></channel></rss>
    """
  }

  /// A server that serves whatever was last "uploaded" for each feed.
  func server(appcast: String?, rsyncFails: String? = nil) -> FakeRunner {
    let runner = FakeRunner()
    nonisolated(unsafe) var served: [String: String] = [:]
    if let appcast { served["appcast.xml"] = appcast }
    runner.handler = { args in
      switch args[0] {
      case "rsync":
        let file = URL(filePath: args[4]).lastPathComponent
        if file == rsyncFails { return CommandResult(status: 23) }
        if file == "latest.json" { served[file] = #"{"version":"0.4.10","notes":"x"}"# }
        if file == "appcast.xml" { served[file] = Self.appcast(short: "0.4.10", bundle: "0.4.10") }
        return CommandResult(status: 0)
      case "curl" where args[1] == "-fsSI":
        return CommandResult(status: 0, output: "HTTP/2 200\r\ncontent-length: 42\r\n")
      case "curl":
        let name = URL(string: args.last!)!.lastPathComponent
        return served[name].map { CommandResult(status: 0, output: $0) } ?? CommandResult(status: 22)
      default:
        return nil
      }
    }
    return runner
  }

  @Test func refusesAServedOrOlderVersion() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let same = Publisher(config: config, runner: server(appcast: Self.appcast(short: "0.4.10", bundle: "1")))
    #expect(throws: PipelineError.alreadyServed(version: "0.4.10", served: "0.4.10")) {
      try same.checkNotServed(version: "0.4.10")
    }
    #expect(throws: PipelineError.alreadyServed(version: "0.4.9", served: "0.4.10")) {
      try same.checkNotServed(version: "0.4.9")
    }
    try same.checkNotServed(version: "0.4.11")
    try Publisher(config: config, runner: server(appcast: nil)).checkNotServed(version: "0.1.0")
  }

  @Test func uploadsInOrderAndReadsBack() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = server(appcast: nil)
    try Publisher(config: config, runner: runner).upload(
      zip: tmp.appending(path: "Posta-0.4.10.zip"), latestJSON: tmp.appending(path: "latest.json"),
      appcast: tmp.appending(path: "appcast.xml"), version: "0.4.10", bundleVersion: "0.4.10")
    let uploads = runner.calls.filter { $0[0] == "rsync" }.map { $0.last! }
    #expect(uploads == [
      "example.com:casks/posta/", "example.com:casks/posta/", "example.com:casks/posta/",
      "example.com:casks/posta/Posta-latest.zip",
    ])
    let files = runner.calls.filter { $0[0] == "rsync" }.map { URL(filePath: $0[4]).lastPathComponent }
    #expect(files == ["Posta-0.4.10.zip", "latest.json", "appcast.xml", "Posta-0.4.10.zip"])
    #expect(runner.calls.filter { $0[0] == "rsync" }.allSatisfy { $0[3] == "ssh -o RemoteCommand=none -o RequestTTY=no" })
  }

  @Test func stopsBeforeTheAppcastWhenTheFeedIsWrong() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = server(appcast: nil)
    let original = runner.handler!
    runner.handler = { args in
      if args[0] == "curl", args.last!.hasSuffix("latest.json") {
        return CommandResult(status: 0, output: #"{"version":"0.4.9","notes":""}"#)
      }
      return original(args)
    }
    #expect(throws: PipelineError.servedMismatch(
      url: "https://casks.example.com/posta/latest.json", served: "0.4.9", expected: "0.4.10")) {
      try Publisher(config: config, runner: runner).upload(
        zip: tmp.appending(path: "Posta-0.4.10.zip"), latestJSON: tmp.appending(path: "latest.json"),
        appcast: tmp.appending(path: "appcast.xml"), version: "0.4.10", bundleVersion: "0.4.10")
    }
    #expect(!runner.calls.contains { $0[0] == "rsync" && $0[4].hasSuffix("appcast.xml") })
  }

  @Test func failedZipUploadStopsEverything() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = server(appcast: nil, rsyncFails: "Posta-0.4.10.zip")
    #expect(throws: PipelineError.uploadFailed("Posta-0.4.10.zip")) {
      try Publisher(config: config, runner: runner).upload(
        zip: tmp.appending(path: "Posta-0.4.10.zip"), latestJSON: tmp.appending(path: "latest.json"),
        appcast: tmp.appending(path: "appcast.xml"), version: "0.4.10", bundleVersion: "0.4.10")
    }
    #expect(runner.calls.filter { $0[0] == "rsync" }.count == 1)
  }

  @Test func bumpsAndCommitsOnlyTheCask() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = FakeRunner()
    #expect(try Publisher(config: config, runner: runner).bumpCask(version: "0.4.10", sha256: sha, macOS: ":sequoia"))
    let cask = try String(contentsOf: config.caskPath!, encoding: .utf8)
    #expect(cask.contains(#"version "0.4.10""#))
    #expect(cask.contains("sha256 \"\(sha)\""))
    #expect(cask.contains("depends_on macos: :sequoia"))
    let commit = try #require(runner.calls.first { $0.contains("commit") })
    #expect(commit.suffix(4) == ["-m", "feat: posta 0.4.10", "--", "Casks/posta.rb"])
  }

  @Test func missingCaskIsSkipped() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.removeItem(at: config.caskPath!)
    let runner = FakeRunner()
    #expect(try !Publisher(config: config, runner: runner).bumpCask(version: "1", sha256: sha, macOS: ":sonoma"))
    #expect(runner.calls.isEmpty)
  }

  @Test func readsTheLastContentLength() {
    let headers = "HTTP/2 301\r\ncontent-length: 0\r\n\r\nHTTP/2 200\r\nContent-Length: 1234\r\n"
    #expect(Publisher.contentLength(in: headers) == 1234)
  }
}

struct ChannelGuardTests {
  @Test func comparesWithinTheChannel() throws {
    let config = try ResolvedConfig(
      config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj)), repoRoot: URL(filePath: "/r"),
      user: .fixture)
    let served = try CoreTestsAppcast.betaOverStable()
    let runner = FakeRunner()
    runner.responses["curl"] = CommandResult(status: 0, output: served)
    let publisher = Publisher(config: config, runner: runner)
    // Stable serves 1.2.0, beta serves 1.3.0.
    try publisher.checkNotServed(version: "1.2.1")
    #expect(throws: PipelineError.alreadyServed(version: "1.2.0", served: "1.2.0")) {
      try publisher.checkNotServed(version: "1.2.0")
    }
    try publisher.checkNotServed(version: "1.3.1", channel: "beta")
    #expect(throws: PipelineError.alreadyServed(version: "1.3.0", served: "1.3.0")) {
      try publisher.checkNotServed(version: "1.3.0", channel: "beta")
    }
  }
}

enum CoreTestsAppcast {
  static func betaOverStable() throws -> String {
    let signature = SparkleSignature(edSignature: "s", length: 1)
    func make(_ v: String, _ b: String, _ c: String?, _ keep: [String]) throws -> String {
      try Appcast(
        appName: "Demo", shortVersion: v, bundleVersion: b, minimumSystemVersion: "14.0",
        notesHTML: "<p>x</p>", downloadURL: "https://x/\(v).zip", signature: signature,
        date: Date(timeIntervalSince1970: 0), channel: c
      ).xml(keeping: keep)
    }
    let stable = try make("1.2.0", "50", nil, [])
    return try make("1.3.0", "52", "beta", Appcast.itemsToKeep(in: stable, newChannel: "beta", newBundleVersion: "52"))
  }
}

struct GitHubReleaseTests {
  let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-gh-\(UUID().uuidString)")

  func config() throws -> ResolvedConfig {
    try ResolvedConfig(
      config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj), github: "jane/demo"),
      repoRoot: tmp, user: UserConfig(signingIdentity: "Developer ID Application: Jane (ABCDE12345)"))
  }

  @Test func addressesPointAtTheRelease() throws {
    let c = try config()
    #expect(c.appcastURL == "https://github.com/jane/demo/releases/latest/download/appcast.xml")
    #expect(c.feedURL == "https://github.com/jane/demo/releases/latest/download/latest.json")
    #expect(c.downloadURL(for: "Demo-1.2.0.zip", version: "1.2.0")
      == "https://github.com/jane/demo/releases/download/v1.2.0/Demo-1.2.0.zip")
    #expect(c.latestURL(for: "Demo-latest.zip") == "https://github.com/jane/demo/releases/latest/download/Demo-latest.zip")
    #expect(c.caskURLTemplate == "https://github.com/jane/demo/releases/download/v#{version}/Demo-#{version}.zip")
    #expect(throws: ConfigError.noUploadServer) {
      try ResolvedConfig(
        config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj)), repoRoot: tmp,
        user: UserConfig(signingIdentity: "Developer ID Application: Jane (ABCDE12345)"))
    }
    #expect(throws: ConfigError.self) {
      try ResolvedConfig(
        config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj), github: "not a repo"), repoRoot: tmp,
        user: .fixture)
    }
  }

  @Test func draftsUploadsPublishesThenReadsBack() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let zip = tmp.appending(path: "Demo-1.2.0.zip")
    let dmg = tmp.appending(path: "Demo-1.2.0.dmg")
    let latest = tmp.appending(path: "latest.json")
    let appcast = tmp.appending(path: "appcast.xml")
    try Data("z".utf8).write(to: zip)
    try Data("d".utf8).write(to: dmg)
    try LatestJSON(version: "1.2.0", notes: "n").encoded().write(to: latest)
    try Data(PublisherTests.appcast(short: "1.2.0", bundle: "52").utf8).write(to: appcast)

    let runner = FakeRunner()
    nonisolated(unsafe) var published = false
    runner.handler = { args in
      switch (args[0], args.count > 1 ? args[1] : "") {
      case ("gh", "release") where args[2] == "view": return CommandResult(status: 1)
      case ("gh", "release") where args[2] == "edit": published = true; return CommandResult(status: 0)
      case ("git", _): return CommandResult(status: 0, output: "abc123\n")
      case ("curl", _) where published:
        let body = args.last!.hasSuffix("latest.json")
          ? #"{"notes":"n","version":"1.2.0"}"# : PublisherTests.appcast(short: "1.2.0", bundle: "52")
        return CommandResult(status: 0, output: body)
      case ("curl", _): return CommandResult(status: 22)
      default: return nil
      }
    }
    try Publisher(config: try config(), runner: runner).publishGitHubRelease(
      zip: zip, latestJSON: latest, appcast: appcast, dmg: dmg, version: "1.2.0", bundleVersion: "52",
      notes: "- n", releaseDir: tmp, retryDelay: 0)

    let gh = runner.calls.filter { $0[0] == "gh" }.map { $0[2] }
    #expect(gh == ["view", "create", "upload", "edit"])
    let create = try #require(runner.calls.first { $0.count > 2 && $0[2] == "create" })
    #expect(create.contains("--draft") && create.contains("abc123") && create.contains("v1.2.0"))
    let upload = try #require(runner.calls.first { $0.count > 2 && $0[2] == "upload" })
    #expect(upload.suffix(6).map { URL(filePath: $0).lastPathComponent }
      == ["Demo-1.2.0.zip", "Demo-latest.zip", "Demo-latest.dmg", "Demo-1.2.0.dmg", "latest.json", "appcast.xml"])
  }

  @Test func refusesAPublishedRelease() throws {
    let runner = FakeRunner()
    runner.responses["gh release"] = CommandResult(status: 0, output: "false\n")
    #expect(throws: PipelineError.githubReleasePublished("v1.0.0")) {
      try Publisher(config: try config(), runner: runner).publishGitHubRelease(
        zip: tmp, latestJSON: nil, appcast: nil, dmg: nil, version: "1.0.0", bundleVersion: "1",
        notes: "", releaseDir: tmp, retryDelay: 0)
    }
  }
}

struct StyledDMGTests {
  @Test func stagesBackgroundAndLayout() throws {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-style-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fm = FileManager.default
    try fm.createDirectory(at: tmp.appending(path: "dmg"), withIntermediateDirectories: true)
    try Data("png".utf8).write(to: tmp.appending(path: "dmg/bg.png"))
    try Data("store".utf8).write(to: tmp.appending(path: "dmg/DS_Store"))
    let app = tmp.appending(path: "Built.app")
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    let config = try ResolvedConfig(
      config: AppConfig(
        app: "Demo", build: .init(kind: .xcodeproj), dmgBackground: "dmg/bg.png", dmgLayout: "dmg/DS_Store"),
      repoRoot: tmp, user: .fixture)
    let staging = tmp.appending(path: "staging")
    let runner = FakeRunner()
    try ReleasePipeline.stageDMG(app: app, into: staging, config: config, runner: runner)
    #expect(fm.fileExists(atPath: staging.appending(path: ".background/background.png").path(percentEncoded: false)))
    #expect(try fm.destinationOfSymbolicLink(atPath: staging.appending(path: "Applications").path(percentEncoded: false)) == "/Applications")
    // The app is staged under the app's name, which the layout's icon positions refer to.
    #expect(runner.calls.first?.last == staging.appending(path: "Demo.app").path(percentEncoded: false))

    // With a layout: writable image, the .DS_Store copied onto the mounted volume, eject, convert.
    let image = FakeRunner()
    let dmg = tmp.appending(path: "Demo-1.0.dmg")
    try ReleasePipeline.createImage(staging: staging, dmg: dmg, config: config, runner: image)
    #expect(image.calls.map { Array($0.prefix(2)) } == [
      ["diskutil", "image"], ["diskutil", "image"], ["ditto", tmp.appending(path: "dmg/DS_Store").path(percentEncoded: false)],
      ["diskutil", "eject"], ["diskutil", "image"],
    ])
    #expect(image.calls[1].contains("attach"))
    #expect(image.calls.first?.contains("UDRW") == true)
    #expect(image.calls.last?.contains("UDZO") == true && image.calls.last?.last == dmg.path(percentEncoded: false))
    #expect(image.calls[2].last?.hasSuffix("mount/.DS_Store") == true)

    let missing = try ResolvedConfig(
      config: AppConfig(app: "Demo", build: .init(kind: .xcodeproj), dmgBackground: "dmg/none.png"),
      repoRoot: tmp, user: .fixture)
    #expect(throws: PipelineError.self) {
      try ReleasePipeline.stageDMG(app: app, into: tmp.appending(path: "s2"), config: missing, runner: FakeRunner())
    }
  }
}

struct DMGTests {
  func setUp() throws -> (tmp: URL, app: URL, config: ResolvedConfig) {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-dmg-\(UUID().uuidString)")
    let app = tmp.appending(path: "export/Posta.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    let config = try ResolvedConfig(
      config: AppConfig(app: "Posta", build: .init(kind: .xcodeproj)), repoRoot: tmp, user: .fixture)
    return (tmp, app, config)
  }

  @Test func buildsSignsNotarizesAndStaplesTheDMG() throws {
    let (tmp, app, config) = try setUp()
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = FakeRunner()
    runner.responses["xcrun notarytool"] = CommandResult(status: 0, output: #"{"id":"1","status":"Accepted"}"#)
    let dmg = try ReleasePipeline(config: config, runner: runner, environment: [:])
      .buildDMG(appURL: app, releaseDir: tmp, version: "0.4.10")

    #expect(dmg.lastPathComponent == "Posta-0.4.10.dmg")
    let steps = runner.calls.map { $0.prefix(2).joined(separator: " ") }
    #expect(steps == [
      "ditto \(app.path(percentEncoded: false))", "diskutil image", "codesign --sign",
      "xcrun notarytool", "xcrun stapler", "xcrun stapler", "spctl --assess",
    ])
    let create = try #require(runner.calls.first { $0.first == "diskutil" })
    #expect(Array(create.prefix(4)) == ["diskutil", "image", "create", "from"])
    #expect(create.contains("UDZO") && create.contains("Posta"))
    #expect(create.last == dmg.path(percentEncoded: false))
    #expect(!FileManager.default.fileExists(atPath: tmp.appending(path: "dmg").path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(
      atPath: tmp.appending(path: "dmg-notarization-result.json").path(percentEncoded: false)))
  }

  @Test func rejectedDMGStopsBeforeStapling() throws {
    let (tmp, app, config) = try setUp()
    defer { try? FileManager.default.removeItem(at: tmp) }
    let runner = FakeRunner()
    runner.responses["xcrun notarytool"] = CommandResult(status: 0, output: #"{"id":"1","status":"Invalid"}"#)
    #expect(throws: PipelineError.self) {
      try ReleasePipeline(config: config, runner: runner, environment: [:])
        .buildDMG(appURL: app, releaseDir: tmp, version: "0.4.10")
    }
    #expect(!runner.calls.contains { $0.contains("stapler") })
  }
}
