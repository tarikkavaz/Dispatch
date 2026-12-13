import Foundation

/// Uploads a release to the user config's upload host and bumps the cask in the tap, if any. The order is the one the
/// release scripts kept: ZIP, `latest.json`, `appcast.xml` (each feed read back before the next
/// step), then the version-less latest ZIP, then the cask, so nothing ever points at a missing file.
public struct Publisher: Sendable {
  public let config: ResolvedConfig
  public let runner: any CommandRunning

  public init(config: ResolvedConfig, runner: any CommandRunning) {
    self.config = config
    self.runner = runner
  }

  /// The body served at `url`, or nil when the request fails (for example a 404 before the first
  /// release).
  func fetch(_ url: String) throws -> String? {
    // No -S: a 404 before the first release is expected, and the callers report what matters.
    let result = try runner.run("curl", ["-fsL", "--max-time", "15", url])
    return result.succeeded ? result.output : nil
  }

  /// The release record: `appcast.xml`, or `latest.json` for an app without Sparkle.
  var recordURL: String { config.appcastURL ?? config.feedURL ?? "" }

  /// The version the release record serves, or nil before the first release.
  func servedVersion() throws -> String? {
    guard let text = try fetch(recordURL) else { return nil }
    return config.appcastURL != nil
      ? Appcast.servedShortVersion(in: text) : LatestJSON.decode(text)?.version
  }

  /// Refuses a version the release record already serves, or an older one. A version is never
  /// published twice with different bytes: the cask pins the hash and Sparkle pins the signature.
  public func checkNotServed(version: String) throws {
    guard let served = try servedVersion() else {
      Console.warn("\(recordURL) serves no release yet. Treating this as the first release.")
      return
    }
    let notNewer: Bool
    if let a = DottedVersion(version), let b = DottedVersion(served) {
      notNewer = a <= b
    } else {
      notNewer = version == served
    }
    if notNewer { throw PipelineError.alreadyServed(version: version, served: served) }
  }

  public func upload(
    zip: URL, latestJSON: URL?, appcast: URL?, version: String, bundleVersion: String
  ) throws {
    try rsync(zip, flags: "-avP", what: zip.lastPathComponent)

    if let latestJSON, let feedURL = config.feedURL {
      try rsync(latestJSON, flags: "-av", what: "latest.json")
      let served = try fetch(feedURL).flatMap { LatestJSON.decode($0)?.version }
      guard served == version else {
        throw PipelineError.servedMismatch(url: feedURL, served: served, expected: version)
      }
      Console.info("Verified \(feedURL) serves version \(version).")
    }

    if let appcast, let appcastURL = config.appcastURL {
      try rsync(appcast, flags: "-av", what: "appcast.xml")
      let served = try fetch(appcastURL).flatMap { Appcast.servedBundleVersion(in: $0) }
      guard served == bundleVersion else {
        throw PipelineError.servedMismatch(url: appcastURL, served: served, expected: bundleVersion)
      }
      Console.info("Verified \(appcastURL) serves version \(bundleVersion).")
    }

    uploadLatestCopy(zip, as: config.latestZipName, version: version)
  }

  /// A copy under a fixed name, so download links on websites never carry a version. rsync writes
  /// a temporary file and renames it, so the old copy is served until the new one is complete. A
  /// failure only warns: Sparkle and the cask do not use this file.
  public func uploadLatestCopy(_ file: URL, as name: String, version: String) {
    Console.step("Uploading \(name)")
    let target = config.uploadTarget + name
    guard
      let result = try? runner.run(
        "rsync", ["-a", "-e", Self.ssh, path(file), target], mode: .stream),
      result.succeeded
    else {
      Console.warn("\(name) upload failed. Website download links still point at the old file.")
      return
    }
    let url = config.downloadURLPrefix + name
    let localSize = (try? FileManager.default.attributesOfItem(atPath: path(file))[.size] as? Int)
      .flatMap { $0 }
    let head = try? runner.run("curl", ["-fsSI", "--max-time", "15", url])
    let servedSize = head.flatMap { Self.contentLength(in: $0.output) }
    if let localSize, servedSize == localSize {
      Console.info("Verified \(url) serves the \(version) file.")
    } else {
      Console.warn("\(url) serves \(servedSize.map(String.init) ?? "nothing") bytes, expected \(localSize.map(String.init) ?? "?").")
    }
  }

  /// Uploads the DMG and its version-less copy. Only warns on failure: the DMG is for website
  /// downloads, and Sparkle and the cask do not use it.
  public func uploadDMG(_ dmg: URL, version: String) {
    Console.step("Uploading \(dmg.lastPathComponent) to \(config.uploadTarget)")
    let result = try? runner.run(
      "rsync", ["-avP", "-e", Self.ssh, path(dmg), config.uploadTarget], mode: .stream)
    guard result?.succeeded == true else {
      Console.warn("\(dmg.lastPathComponent) upload failed. The ZIP, feeds and cask are not affected.")
      return
    }
    uploadLatestCopy(dmg, as: config.latestDMGName, version: version)
  }

  /// Sets version, sha256 and `depends_on macos` in the tap's cask and commits only that file.
  /// Returns false when no tap is configured or the tap has no cask for the app. Pushing the tap
  /// stays manual.
  @discardableResult
  public func bumpCask(version: String, sha256: String, macOS: String) throws -> Bool {
    guard let caskURL = config.caskPath, let tapDir = config.tapDir else {
      Console.info("No Homebrew tap configured, skipping the cask update.")
      return false
    }
    let caskPath = path(caskURL)
    guard let data = FileManager.default.contents(atPath: caskPath),
      let text = String(data: data, encoding: .utf8)
    else {
      Console.warn("Cask not found, skipping the cask update: \(caskPath)")
      return false
    }
    Console.step("Updating Homebrew cask \(caskURL.lastPathComponent)")
    let updated = try CaskEditor.update(text, version: version, sha256: sha256, macOS: macOS)
    try Data(updated.utf8).write(to: caskURL, options: .atomic)
    let relative = "Casks/\(caskURL.lastPathComponent)"
    let tap = path(tapDir)
    try runner.checked("git", ["-C", tap, "add", "--", relative])
    let commit = try runner.run(
      "git", ["-C", tap, "commit", "-m", "feat: \(config.caskToken) \(version)", "--", relative],
      mode: .stream)
    if !commit.succeeded { Console.warn("Cask commit failed in \(tap)") }
    return true
  }

  /// Pushes the tap after the cask commit. Only warns on failure: the release is out, and the push
  /// can be repeated by hand.
  public func pushTap() -> Bool {
    guard let tapDir = config.tapDir else { return false }
    Console.step("Pushing the tap")
    let result = try? runner.run("git", ["-C", path(tapDir), "push"], mode: .stream)
    guard result?.succeeded == true else {
      Console.warn("Tap push failed. Push it by hand: git -C \(path(tapDir)) push")
      return false
    }
    return true
  }

  /// Tags the released commit `v<version>` and pushes the tag. Skips an existing tag; only warns
  /// on failure.
  public func tagRelease(version: String) -> Bool {
    let repo = path(config.repoRoot)
    let tag = "v\(version)"
    let exists = try? runner.run(
      "git", ["-C", repo, "rev-parse", "-q", "--verify", "refs/tags/\(tag)"], mode: .silent)
    if exists?.succeeded == true {
      Console.warn("Tag \(tag) already exists, not tagging.")
      return false
    }
    Console.step("Tagging \(tag)")
    let created = try? runner.run(
      "git", ["-C", repo, "tag", "-a", tag, "-m", "\(config.appName) \(version)"])
    let pushed =
      created?.succeeded == true
      ? try? runner.run("git", ["-C", repo, "push", "origin", tag], mode: .stream) : nil
    guard pushed?.succeeded == true else {
      Console.warn("Tagging failed. Tag by hand: git tag \(tag) && git push origin \(tag)")
      return false
    }
    return true
  }

  /// The alias sets a RemoteCommand and asks for a terminal; neither suits rsync.
  static let ssh = "ssh -o RemoteCommand=none -o RequestTTY=no"

  private func rsync(_ file: URL, flags: String, what: String) throws {
    Console.step("Uploading \(what) to \(config.uploadTarget)")
    let result = try runner.run(
      "rsync", [flags, "-e", Self.ssh, path(file), config.uploadTarget], mode: .stream)
    guard result.succeeded else { throw PipelineError.uploadFailed(what) }
  }

  static func contentLength(in headers: String) -> Int? {
    // After redirects curl prints several header blocks; the last Content-Length is the file's.
    headers.split(whereSeparator: \.isNewline).reversed().lazy.compactMap { line -> Int? in
      let parts = line.split(separator: ":", maxSplits: 1)
      guard parts.count == 2, parts[0].lowercased() == "content-length" else { return nil }
      return Int(parts[1].trimmingCharacters(in: .whitespaces))
    }.first
  }

  private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}
