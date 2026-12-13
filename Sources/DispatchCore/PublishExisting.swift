import Foundation

/// Publishes a release folder that `dispatch release` already built, without building again.
/// Every step checks what is already served, so it can be run again after any failure:
/// - the served appcast has this version with the same signature: the feeds are out, only the
///   latest copies, the DMG and the cask are (re)done;
/// - it has this version with another signature: other bytes are out, refuse;
/// - it has an older version or none: upload everything;
/// - it has a newer version: refuse.
public struct PublishExisting: Sendable {
  public let config: ResolvedConfig
  public let runner: any CommandRunning

  public init(config: ResolvedConfig, runner: any CommandRunning = SystemCommandRunner()) {
    self.config = config
    self.runner = runner
  }

  /// What one run did, for the summary and the tests.
  public struct Outcome: Equatable, Sendable {
    public var feedsUploaded: Bool
    public var caskUpdated: Bool
  }

  /// The newest release folder for `info`, or nil.
  public func newestRelease(for info: VersionInfo) -> URL? {
    let names =
      (try? FileManager.default.contentsOfDirectory(
        atPath: config.releasesRoot.path(percentEncoded: false))) ?? []
    return ReleaseDirectory.newest(
      in: names, base: ReleaseDirectory.baseName(app: config.appName, info: info)
    ).map { config.releasesRoot.appending(path: $0) }
  }

  public func run(releaseDir: URL) throws -> Outcome {
    let fm = FileManager.default
    func path(_ url: URL) -> String { url.path(percentEncoded: false) }
    for tool in ["curl", "rsync", "git"] where !runner.isAvailable(tool) {
      throw PipelineError.toolMissing(tool)
    }

    let appcastURL = releaseDir.appending(path: "appcast.xml")
    let latestJSON = releaseDir.appending(path: "latest.json")

    let local: Record
    // The channel of the built release: its appcast's first item is the new one.
    var channel: String?
    if config.appcastURL != nil {
      guard let appcastText = try? String(contentsOf: appcastURL, encoding: .utf8),
        let item = Appcast.items(in: appcastText).first?.item
      else { throw PipelineError.notFound(path(appcastURL)) }
      local = Record(item)
      channel = item.channel
    } else {
      guard let text = try? String(contentsOf: latestJSON, encoding: .utf8),
        let latest = LatestJSON.decode(text), let record = Record(latest)
      else { throw PipelineError.notFound(path(latestJSON)) }
      let app = releaseDir.appending(path: "export/\(config.appName).app")
      local = Record(
        version: record.version, bundleVersion: record.bundleVersion,
        fingerprint: record.fingerprint,
        minimumSystemVersion: try BundleInfo(app: app).minimumSystemVersion)
    }
    // latest.json belongs to default-channel releases only.
    let hasLatestJSON = config.feedURL != nil && channel == nil
    if hasLatestJSON && !fm.fileExists(atPath: path(latestJSON)) {
      throw PipelineError.notFound(path(latestJSON))
    }
    let version = local.version
    let zip = releaseDir.appending(path: "\(config.appName)-\(version).zip")
    guard fm.fileExists(atPath: path(zip)) else { throw PipelineError.notFound(path(zip)) }
    // The record must describe this exact ZIP, or Sparkle or the checksum would reject it.
    let size = try fm.attributesOfItem(atPath: path(zip))[.size] as? Int
    let sha = try FileDigest.sha256(of: zip)
    let matches =
      config.appcastURL != nil ? local.fingerprint.hasSuffix("|\(size ?? -1)") : local.fingerprint == sha
    guard matches else { throw PipelineError.appcastDoesNotMatchZip(path(zip)) }
    guard let minimum = local.minimumSystemVersion,
      let macOS = Homebrew.macOSSymbol(forDeploymentTarget: minimum)
    else { throw PipelineError.noMacOSSymbol(local.minimumSystemVersion ?? "?") }
    try Preflight(config: config, runner: runner).checkTap()

    let publisher = Publisher(config: config, runner: runner)
    Console.step("Publishing \(config.appName) \(version) from \(releaseDir.lastPathComponent)")
    let servedText = try publisher.fetch(publisher.recordURL)
    let served: Record? =
      config.appcastURL != nil
      ? servedText.flatMap { Appcast.item(in: $0, channel: channel) }.map(Record.init)
      : servedText.flatMap { LatestJSON.decode($0) }.flatMap { Record($0) }
    let stable = channel == nil

    var feedsUploaded = false
    switch Self.compare(local: local, served: served) {
    case .sameRelease:
      Console.info("\(publisher.recordURL) already serves this release. Skipping the ZIP and feeds.")
      // A published GitHub release already has its latest copies; a channel release has none.
      if config.githubRepo == nil && stable {
        publisher.uploadLatestCopy(zip, as: config.latestZipName, version: version)
      }
    case .otherBytes:
      throw PipelineError.otherBytesServed(version)
    case .newerServed(let servedVersion):
      throw PipelineError.alreadyServed(version: version, served: servedVersion)
    case .notServed:
      if config.githubRepo != nil {
        let dmg = releaseDir.appending(path: "\(config.appName)-\(version).dmg")
        let notes = (try? Changelog(contentsOf: config.changelogPath))?.section(for: version)?
          .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try publisher.publishGitHubRelease(
          zip: zip, latestJSON: hasLatestJSON ? latestJSON : nil,
          appcast: config.appcastURL != nil ? appcastURL : nil,
          dmg: fm.fileExists(atPath: path(dmg)) ? dmg : nil, version: version,
          bundleVersion: local.bundleVersion,
          notes: notes, releaseDir: releaseDir)
      } else {
        try publisher.upload(
          zip: zip, latestJSON: hasLatestJSON ? latestJSON : nil,
          appcast: config.appcastURL != nil ? appcastURL : nil,
          version: version, bundleVersion: local.bundleVersion, latestCopy: stable)
      }
      feedsUploaded = true
    }

    let dmg = releaseDir.appending(path: "\(config.appName)-\(version).dmg")
    if config.githubRepo == nil && fm.fileExists(atPath: path(dmg)) {
      publisher.uploadDMG(dmg, version: version, latestCopy: stable)
    }

    var caskUpdated = false
    if !stable {
      Console.info("\(channel!) release: the cask stays on the default-channel release.")
    } else if let caskPath = config.caskPath, let cask = try? String(contentsOf: caskPath, encoding: .utf8),
      cask.contains("version \"\(version)\""), cask.contains("sha256 \"\(sha)\"")
    {
      Console.info("The cask already has \(version) with this ZIP's hash.")
    } else {
      caskUpdated = try publisher.bumpCask(version: version, sha256: sha, macOS: macOS)
    }
    if caskUpdated, let tapDir = config.tapDir {
      Console.info("Cask updated and committed. Push the tap: git -C \(path(tapDir)) push")
    }
    Console.info("\(config.appName) \(version) is published.")
    return Outcome(feedsUploaded: feedsUploaded, caskUpdated: caskUpdated)
  }

  public enum Comparison: Equatable, Sendable {
    case notServed
    case sameRelease
    case otherBytes
    case newerServed(String)
  }

  /// One release as the release record describes it: the appcast's first item, or `latest.json`
  /// for an app without Sparkle. `fingerprint` identifies the bytes: the Sparkle signature and
  /// length, or the ZIP's SHA-256.
  public struct Record: Equatable, Sendable {
    public var version: String
    public var bundleVersion: String
    public var fingerprint: String
    public var minimumSystemVersion: String?

    public init(
      version: String, bundleVersion: String, fingerprint: String, minimumSystemVersion: String?
    ) {
      self.version = version
      self.bundleVersion = bundleVersion
      self.fingerprint = fingerprint
      self.minimumSystemVersion = minimumSystemVersion
    }

    public init(_ item: Appcast.Item) {
      self.init(
        version: item.shortVersion, bundleVersion: item.bundleVersion,
        fingerprint: "\(item.edSignature ?? "")|\(item.length.map(String.init) ?? "")",
        minimumSystemVersion: item.minimumSystemVersion)
    }

    /// Nil for a `latest.json` without the SHA-256 (one written for a Sparkle app).
    public init?(_ latest: LatestJSON) {
      guard let sha = latest.sha256 else { return nil }
      self.init(
        version: latest.version, bundleVersion: latest.version, fingerprint: sha,
        minimumSystemVersion: nil)
    }
  }

  public static func compare(local: Appcast.Item, served: Appcast.Item?) -> Comparison {
    compare(local: Record(local), served: served.map(Record.init))
  }

  public static func compare(local: Record, served: Record?) -> Comparison {
    guard let served else { return .notServed }
    if served.version == local.version {
      return served.fingerprint == local.fingerprint ? .sameRelease : .otherBytes
    }
    if let a = DottedVersion(local.version), let b = DottedVersion(served.version), a < b {
      return .newerServed(served.version)
    }
    return .notServed
  }
}
