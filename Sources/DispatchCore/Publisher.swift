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

  /// The version the release record serves for `channel`, or nil before the first release.
  func servedVersion(channel: String? = nil) throws -> String? {
    guard let text = try fetch(recordURL) else { return nil }
    return config.appcastURL != nil
      ? Appcast.item(in: text, channel: channel)?.shortVersion : LatestJSON.decode(text)?.version
  }

  /// Refuses a version the release record already serves in the same channel, or an older one. A
  /// version is never published twice with different bytes: the cask pins the hash and Sparkle
  /// pins the signature.
  public func checkNotServed(version: String, channel: String? = nil) throws {
    guard let served = try servedVersion(channel: channel) else {
      Console.warn("\(recordURL) serves no \(channel.map { "\($0) " } ?? "")release yet. Treating this as the first one.")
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
    zip: URL, latestJSON: URL?, appcast: URL?, version: String, bundleVersion: String,
    latestCopy: Bool = true
  ) throws {
    try rsync(zip, flags: "-avP", what: zip.lastPathComponent)

    if let latestJSON, config.feedURL != nil {
      try rsync(latestJSON, flags: "-av", what: "latest.json")
      try verifyLatestJSON(version: version)
    }

    if let appcast, config.appcastURL != nil {
      try rsync(appcast, flags: "-av", what: "appcast.xml")
      try verifyAppcast(bundleVersion: bundleVersion)
    }

    if latestCopy { uploadLatestCopy(zip, as: config.latestZipName, version: version) }
  }

  func verifyLatestJSON(version: String, attempts: Int = 1, delay: TimeInterval = 0) throws {
    guard let feedURL = config.feedURL else { return }
    try verify(feedURL, expected: version, attempts: attempts, delay: delay) {
      LatestJSON.decode($0)?.version
    }
  }

  func verifyAppcast(bundleVersion: String, attempts: Int = 1, delay: TimeInterval = 0) throws {
    guard let appcastURL = config.appcastURL else { return }
    try verify(appcastURL, expected: bundleVersion, attempts: attempts, delay: delay) {
      Appcast.servedBundleVersion(in: $0)
    }
  }

  /// Reads `url` back until it serves `expected`, up to `attempts` times.
  private func verify(
    _ url: String, expected: String, attempts: Int, delay: TimeInterval,
    read: (String) -> String?
  ) throws {
    var served: String?
    for attempt in 1...max(attempts, 1) {
      served = try fetch(url).flatMap(read)
      if served == expected { break }
      if attempt < attempts { Thread.sleep(forTimeInterval: delay) }
    }
    guard served == expected else {
      throw PipelineError.servedMismatch(url: url, served: served, expected: expected)
    }
    Console.info("Verified \(url) serves version \(expected).")
  }

  /// GitHub Releases: the files go into a draft release `v<version>`, which is published only when
  /// all of them are there, so the `releases/latest/download` addresses never point at a release
  /// with missing files. Then the feeds are read back, with retries while GitHub's redirect
  /// catches up.
  public func publishGitHubRelease(
    zip: URL, latestJSON: URL?, appcast: URL?, dmg: URL?, version: String,
    bundleVersion: String, notes: String, releaseDir: URL, retryDelay: TimeInterval = 5
  ) throws {
    guard let repo = config.githubRepo else { return }
    let tag = "v\(version)"
    let view = try runner.run(
      "gh", ["release", "view", tag, "--repo", repo, "--json", "isDraft", "--jq", ".isDraft"])
    if view.succeeded {
      guard view.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
        throw PipelineError.githubReleasePublished(tag)
      }
      Console.info("Continuing the draft release \(tag).")
    } else {
      Console.step("Creating the draft release \(tag) in \(repo)")
      let notesFile = releaseDir.appending(path: "release-notes.md")
      try Data(notes.utf8).write(to: notesFile)
      let head = try runner.checked("git", ["-C", path(config.repoRoot), "rev-parse", "HEAD"])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      try runner.checked(
        "gh",
        [
          "release", "create", tag, "--repo", repo, "--draft", "--title",
          "\(config.appName) \(version)", "--notes-file", path(notesFile), "--target", head,
        ], mode: .stream)
    }

    // The version-less copies need their own file names.
    let copies = releaseDir.appending(path: "github")
    try? FileManager.default.removeItem(at: copies)
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
    var files = [zip]
    for (file, name) in [(zip, config.latestZipName), (dmg, config.latestDMGName)] {
      guard let file else { continue }
      let copy = copies.appending(path: name)
      try FileManager.default.copyItem(at: file, to: copy)
      files.append(copy)
    }
    files += [dmg, latestJSON, appcast].compactMap { $0 }
    Console.step("Uploading \(files.count) files to \(tag)")
    let upload = try runner.run(
      "gh", ["release", "upload", tag, "--repo", repo, "--clobber"] + files.map(path), mode: .stream)
    guard upload.succeeded else { throw PipelineError.uploadFailed("GitHub release \(tag)") }

    Console.step("Publishing \(tag)")
    try runner.checked(
      "gh", ["release", "edit", tag, "--repo", repo, "--draft=false", "--latest"], mode: .stream)
    try verifyLatestJSON(version: version, attempts: 6, delay: retryDelay)
    try verifyAppcast(bundleVersion: bundleVersion, attempts: 6, delay: retryDelay)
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
    let url = config.latestURL(for: name)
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
  public func uploadDMG(_ dmg: URL, version: String, latestCopy: Bool = true) {
    Console.step("Uploading \(dmg.lastPathComponent) to \(config.uploadTarget)")
    let result = try? runner.run(
      "rsync", ["-avP", "-e", Self.ssh, path(dmg), config.uploadTarget], mode: .stream)
    guard result?.succeeded == true else {
      Console.warn("\(dmg.lastPathComponent) upload failed. The ZIP, feeds and cask are not affected.")
      return
    }
    if latestCopy { uploadLatestCopy(dmg, as: config.latestDMGName, version: version) }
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
