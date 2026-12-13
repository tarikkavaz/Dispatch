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
