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
    guard let appcastText = try? String(contentsOf: appcastURL, encoding: .utf8),
      let local = Appcast.firstItem(in: appcastText)
    else { throw PipelineError.notFound(path(appcastURL)) }
    let version = local.shortVersion
    let zip = releaseDir.appending(path: "\(config.appName)-\(version).zip")
    guard fm.fileExists(atPath: path(zip)) else { throw PipelineError.notFound(path(zip)) }
    // The appcast must describe this exact ZIP, or Sparkle would reject the download.
    let size = try fm.attributesOfItem(atPath: path(zip))[.size] as? Int
    guard local.length == size else { throw PipelineError.appcastDoesNotMatchZip(path(zip)) }
    let latestJSON = releaseDir.appending(path: "latest.json")
    let hasLatestJSON = config.feedURL != nil
    if hasLatestJSON && !fm.fileExists(atPath: path(latestJSON)) {
      throw PipelineError.notFound(path(latestJSON))
    }
    guard let minimum = local.minimumSystemVersion,
      let macOS = Homebrew.macOSSymbol(forDeploymentTarget: minimum)
    else { throw PipelineError.noMacOSSymbol(local.minimumSystemVersion ?? "?") }
    try Preflight(config: config, runner: runner).checkTap()

    let publisher = Publisher(config: config, runner: runner)
    Console.step("Publishing \(config.appName) \(version) from \(releaseDir.lastPathComponent)")
    let servedText = try publisher.fetch(config.appcastURL)
    let served = servedText.flatMap { Appcast.firstItem(in: $0) }

    var feedsUploaded = false
    switch Self.compare(local: local, served: served) {
    case .sameRelease:
      Console.info("\(config.appcastURL) already serves this release. Skipping the ZIP and feeds.")
      publisher.uploadLatestCopy(zip, as: config.latestZipName, version: version)
    case .otherBytes:
      throw PipelineError.otherBytesServed(version)
    case .newerServed(let servedVersion):
      throw PipelineError.alreadyServed(version: version, served: servedVersion)
    case .notServed:
      try publisher.upload(
        zip: zip, latestJSON: hasLatestJSON ? latestJSON : nil, appcast: appcastURL,
        version: version, bundleVersion: local.bundleVersion)
      feedsUploaded = true
    }

    let dmg = releaseDir.appending(path: "\(config.appName)-\(version).dmg")
    if fm.fileExists(atPath: path(dmg)) { publisher.uploadDMG(dmg, version: version) }

    let sha = try FileDigest.sha256(of: zip)
    var caskUpdated = false
    if let caskPath = config.caskPath, let cask = try? String(contentsOf: caskPath, encoding: .utf8),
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

  public static func compare(local: Appcast.Item, served: Appcast.Item?) -> Comparison {
    guard let served else { return .notServed }
    if served.shortVersion == local.shortVersion {
      return served.edSignature == local.edSignature && served.length == local.length
        ? .sameRelease : .otherBytes
    }
    if let a = DottedVersion(local.shortVersion), let b = DottedVersion(served.shortVersion), a < b {
      return .newerServed(served.shortVersion)
    }
    return .notServed
  }
}
