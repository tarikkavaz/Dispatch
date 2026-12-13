import Foundation

public struct ReleaseOptions: Sendable {
  public var allowDirty = false
  public var upload = true
  public var resume = false
  public var dmg = true
  /// Reveal the final ZIP in Finder at the end.
  public var reveal = true
  /// Push the tap after the cask commit.
  public var pushTap = false
  /// Tag the released commit `v<version>` and push the tag.
  public var tag = false
  /// A Sparkle channel such as `beta`: only installs that opt in see the release, and
  /// `latest.json`, the `-latest` copies and the cask stay on the default-channel release.
  public var channel: String?

  public init(
    allowDirty: Bool = false, upload: Bool = true, resume: Bool = false, dmg: Bool = true,
    reveal: Bool = true, pushTap: Bool = false, tag: Bool = false, channel: String? = nil
  ) {
    self.channel = channel
    self.allowDirty = allowDirty
    self.upload = upload
    self.resume = resume
    self.dmg = dmg
    self.reveal = reveal
    self.pushTap = pushTap
    self.tag = tag
  }
}

/// What a release leaves on disk.
public struct ReleaseOutput: Sendable {
  public var releaseDirectory: URL
  public var app: URL
  public var finalZip: URL
  public var uploadZip: URL
  public var sha256: String
  public var latestJSON: URL?
  public var appcast: URL?
  public var dmg: URL?
  public var bundle: BundleInfo
  public var uploaded: Bool
  public var caskUpdated: Bool
  public var tapPushed = false
  public var tagged = false
}

/// Build, verify, notarize, staple and package one release, write `latest.json` and the appcast,
/// upload them and bump the cask. The DMG (milestone 5) comes later.
public struct ReleasePipeline: Sendable {
  public let config: ResolvedConfig
  public let runner: any CommandRunning
  public let environment: [String: String]

  public init(
    config: ResolvedConfig, runner: any CommandRunning = SystemCommandRunner(),
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.config = config
    self.runner = runner
    self.environment = environment
  }

  public func run(_ options: ReleaseOptions, now: Date = Date()) throws -> ReleaseOutput {
    let makeDMG = options.dmg && config.makeDMG
    if options.channel != nil {
      guard config.appcastURL != nil else {
        throw PipelineError.channelUnsupported("channels are a Sparkle feature, and this app sets \"sparkle\": false")
      }
      guard config.githubRepo == nil else {
        throw PipelineError.channelUnsupported("GitHub's latest/download address only follows default-channel releases")
      }
    }
    if !options.resume && !options.allowDirty {
      let status = try runner.checked("git", ["status", "--short"], in: config.repoRoot)
      guard status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PipelineError.dirtyWorktree
      }
    }

    let preflight = try Preflight(config: config, runner: runner, environment: environment)
      .run(upload: options.upload, generateProject: !options.resume)
    let info = preflight.info
    let app = config.appName
    let publisher = Publisher(config: config, runner: runner)
    // Before the build, so a version that is already out fails in seconds, not after notarization.
    if options.upload { try publisher.checkNotServed(version: info.version, channel: options.channel) }

    let base = ReleaseDirectory.baseName(app: app, info: info)
    let releaseDir: URL
    if options.resume {
      let names =
        (try? FileManager.default.contentsOfDirectory(
          atPath: config.releasesRoot.path(percentEncoded: false))) ?? []
      guard let name = ReleaseDirectory.newest(in: names, base: base) else {
        throw PipelineError.nothingToResume(base)
      }
      releaseDir = config.releasesRoot.appending(path: name)
    } else {
      releaseDir = config.releasesRoot.appending(
        path: ReleaseDirectory.timestamped(base: base, date: now))
    }
    let name = releaseDir.lastPathComponent
    let archive = releaseDir.appending(path: "\(name).xcarchive")
    let export = releaseDir.appending(path: "export")
    let appURL = export.appending(path: "\(app).app")
    let fm = FileManager.default

    if options.resume {
      guard fm.fileExists(atPath: path(appURL)) else { throw PipelineError.notFound(path(appURL)) }
      Console.step("Resuming \(app) \(info.version) (\(info.buildNumber)) from \(name)")
    } else {
      guard !fm.fileExists(atPath: path(releaseDir)) else {
        throw PipelineError.releaseDirectoryExists(path(releaseDir))
      }
      if let test = config.testCommand {
        Console.step("Running the tests: \(test)")
        try runner.checked("/bin/sh", ["-c", test], in: config.repoRoot, mode: .stream)
      }
      try fm.createDirectory(at: releaseDir, withIntermediateDirectories: true)
      try build(info: info, archive: archive, export: export, appURL: appURL)
    }

    let bundle = try verify(appURL: appURL, info: info)
    try notarize(appURL: appURL, releaseDir: releaseDir, name: name)

    Console.step("Creating the final ZIP")
    let finalZip = releaseDir.appending(path: "\(name).zip")
    try? fm.removeItem(at: finalZip)
    try runner.checked("ditto", ["-c", "-k", "--keepParent", path(appURL), path(finalZip)])
    try runner.checked("unzip", ["-tq", path(finalZip)])
    let uploadZip = releaseDir.appending(path: "\(app)-\(info.version).zip")
    try? fm.removeItem(at: uploadZip)
    try fm.copyItem(at: finalZip, to: uploadZip)
    let sha = try FileDigest.sha256(of: uploadZip)

    // Items of other channels in the served appcast stay in the new one.
    let kept = config.appcastURL.flatMap { try? publisher.fetch($0) }.flatMap { $0 }.map {
      Appcast.itemsToKeep(in: $0, newChannel: options.channel, newBundleVersion: bundle.bundleVersion)
    } ?? []
    let feeds = try writeFeeds(
      info: info, bundle: bundle, uploadZip: uploadZip, sha256: sha, releaseDir: releaseDir,
      sparkleBin: preflight.sparkleBin, now: now, channel: options.channel, keeping: kept)

    // Before any upload, so a DMG that fails notarization stops the release with nothing published.
    let dmg = makeDMG ? try buildDMG(appURL: appURL, releaseDir: releaseDir, version: info.version) : nil

    var caskUpdated = false
    var tapPushed = false
    var tagged = false
    if options.upload {
      if config.githubRepo != nil {
        let notes = try Changelog(contentsOf: config.changelogPath).section(for: info.version)?
          .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try publisher.publishGitHubRelease(
          zip: uploadZip, latestJSON: feeds.latestJSON, appcast: feeds.appcast, dmg: dmg,
          version: info.version, bundleVersion: bundle.bundleVersion, notes: notes,
          releaseDir: releaseDir)
      } else {
        let stable = options.channel == nil
        try publisher.upload(
          zip: uploadZip, latestJSON: feeds.latestJSON, appcast: feeds.appcast,
          version: info.version, bundleVersion: bundle.bundleVersion, latestCopy: stable)
        if let dmg { publisher.uploadDMG(dmg, version: info.version, latestCopy: stable) }
      }
      if options.channel == nil {
        caskUpdated = try publisher.bumpCask(
          version: info.version, sha256: sha, macOS: preflight.macOSSymbol)
      } else {
        Console.info("\(options.channel!) release: the cask, latest.json and the -latest copies stay on the default-channel release.")
      }
      if options.pushTap && caskUpdated { tapPushed = publisher.pushTap() }
      if options.tag { tagged = publisher.tagRelease(version: info.version) }
    }

    cleanUpLaunchServices()
    let output = ReleaseOutput(
      releaseDirectory: releaseDir, app: appURL, finalZip: finalZip, uploadZip: uploadZip,
      sha256: sha, latestJSON: feeds.latestJSON, appcast: feeds.appcast, dmg: dmg, bundle: bundle,
      uploaded: options.upload, caskUpdated: caskUpdated, tapPushed: tapPushed, tagged: tagged)
    printSummary(output, info: info)
    if options.reveal { _ = try? runner.run("open", ["-R", path(finalZip)], mode: .silent) }
    return output
  }

  // MARK: Steps

  /// With an API key, `xcodebuild` signs in to the developer website with it, so automatic
  /// signing works on a CI runner that has no Apple account in Xcode.
  var provisioningArguments: [String] {
    guard case .apiKey(let key, let keyID, let issuer) = config.notaryAuth else {
      return ["-allowProvisioningUpdates"]
    }
    return [
      "-allowProvisioningUpdates", "-authenticationKeyPath", key, "-authenticationKeyID", keyID,
      "-authenticationKeyIssuerID", issuer,
    ]
  }

  func build(info: VersionInfo, archive: URL, export: URL, appURL: URL) throws {
    switch config.buildKind {
    case .xcodeproj, .xcodegen:
      Console.step("Archiving \(config.appName) \(info.version) (\(info.buildNumber))")
      try runner.checked(
        "xcodebuild",
        [
          "-project", path(config.projectPath!), "-scheme", config.scheme!,
          "-configuration", "Release", "-destination", "generic/platform=macOS",
          "-archivePath", path(archive),
        ] + provisioningArguments + ["archive"], in: config.repoRoot, mode: .stream)
      Console.step("Exporting and signing with Developer ID")
      try runner.checked(
        "xcodebuild",
        [
          "-exportArchive", "-archivePath", path(archive), "-exportPath", path(export),
          "-exportOptionsPlist", path(config.exportOptionsPath!),
        ] + provisioningArguments, in: config.repoRoot, mode: .stream)
    case .script:
      Console.step("Building \(config.appName) \(info.version) (\(info.buildNumber))")
      try runner.checked(
        "/bin/sh", ["-c", Self.scriptBuildCommand(config.buildCommand!, identity: config.signingIdentity)],
        in: config.repoRoot, mode: .stream)
      let built = config.builtAppPath!
      guard FileManager.default.fileExists(atPath: path(built)) else {
        throw PipelineError.notFound(path(built))
      }
      // Copy into the release folder, so --resume finds it after a later build replaced the original.
      try FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
      try runner.checked("ditto", [path(built), path(appURL)])
    }
  }

  /// The build script signs with `SIGN_IDENTITY` (VirtualRemote's `make-app.sh` signs ad hoc
  /// without it), so it is exported with the Developer ID identity unless the caller set one.
  static func scriptBuildCommand(_ command: String, identity: String) -> String {
    let quoted = "'" + identity.replacingOccurrences(of: "'", with: "'\\''") + "'"
    return "if [ -z \"${SIGN_IDENTITY:-}\" ]; then SIGN_IDENTITY=\(quoted); fi; export SIGN_IDENTITY; \(command)"
  }

  func verify(appURL: URL, info: VersionInfo) throws -> BundleInfo {
    Console.step("Verifying signature, hardened runtime, sandbox and architectures")
    guard FileManager.default.fileExists(atPath: path(appURL)) else {
      throw PipelineError.notFound(path(appURL))
    }
    let bundle = try BundleInfo(app: appURL)
    guard bundle.shortVersion == info.version else {
      throw PipelineError.versionMismatch(expected: info.version, inApp: bundle.shortVersion)
    }
    try runner.checked("codesign", ["--verify", "--deep", "--strict", "--verbose=2", path(appURL)], mode: .stream)
    let details = try runner.checked("codesign", ["-dv", "--verbose=4", path(appURL)], mode: .captureMerged)
    try Signing.check(details: details, identity: config.signingIdentity)
    if config.requireSandbox {
      let entitlements = try runner.checked(
        "codesign", ["-d", "--entitlements", "-", "--xml", path(appURL)])
      guard Sandbox.isEnabled(entitlements: Data(entitlements.utf8)) else {
        throw PipelineError.notSandboxed("The exported app")
      }
    }
    let executable = appURL.appending(path: "Contents/MacOS/\(bundle.executable)")
    let archs = try runner.checked("lipo", ["-archs", path(executable)])
    // The built app's own minimum wins; the build settings are the fallback.
    let target = bundle.minimumSystemVersion ?? info.minimumSystemVersion
    let required = Signing.requiredArchitectures(forDeploymentTarget: target)
    let missing = Signing.missingArchitectures(lipoOutput: archs, required: required)
    guard missing.isEmpty else { throw PipelineError.notUniversal(missing) }
    Console.info("Version \(bundle.shortVersion), CFBundleVersion \(bundle.bundleVersion), architectures: \(archs.trimmingCharacters(in: .whitespacesAndNewlines))")
    return bundle
  }

  func notarize(appURL: URL, releaseDir: URL, name: String) throws {
    Console.step("Submitting to Apple and waiting for notarization")
    let submission = releaseDir.appending(path: "\(name)-notarization.zip")
    try? FileManager.default.removeItem(at: submission)
    try runner.checked("ditto", ["-c", "-k", "--keepParent", path(appURL), path(submission)])
    try submitForNotarization(submission, releaseDir: releaseDir, label: "notarization")

    Console.step("Stapling and validating the notarization ticket")
    try runner.checked("xcrun", ["stapler", "staple", path(appURL)], mode: .stream)
    try runner.checked("xcrun", ["stapler", "validate", path(appURL)], mode: .stream)
    try runner.checked("spctl", ["--assess", "--type", "execute", "--verbose=2", path(appURL)], mode: .stream)
    try runner.checked("codesign", ["--verify", "--deep", "--strict", "--verbose=2", path(appURL)], mode: .stream)
  }

  /// A DMG for website downloads: the stapled app plus an `/Applications` link, signed, notarized
  /// and stapled itself, so Gatekeeper accepts it offline. Sparkle and the cask keep using the ZIP.
  /// The DMG's contents: the app, an `/Applications` link, and the configured background (in
  /// `.background/`). `dispatch dmg-layout` stages the same way, so a captured layout matches
  /// what releases ship. The layout (`.DS_Store`) is added by `createImage`, because
  /// `diskutil image create from <folder>` leaves `.DS_Store` files out.
  public static func stageDMG(
    app: URL, into staging: URL, config: ResolvedConfig, runner: any CommandRunning
  ) throws {
    let fm = FileManager.default
    func path(_ url: URL) -> String { url.path(percentEncoded: false) }
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    try runner.checked("ditto", [path(app), path(staging.appending(path: "\(config.appName).app"))])
    try fm.createSymbolicLink(
      at: staging.appending(path: "Applications"), withDestinationURL: URL(filePath: "/Applications"))
    if let background = config.dmgBackgroundPath {
      guard fm.fileExists(atPath: path(background)) else { throw PipelineError.notFound(path(background)) }
      let folder = staging.appending(path: ".background")
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try fm.copyItem(
        at: background,
        to: folder.appending(path: "background.\(background.pathExtension.isEmpty ? "png" : background.pathExtension)"))
    }
  }

  /// A compressed DMG of `staging`. With a layout, the image is made writable first, the
  /// `.DS_Store` copied onto the mounted volume, and the image then converted to UDZO; an
  /// image-to-image conversion keeps every file.
  static func createImage(
    staging: URL, dmg: URL, config: ResolvedConfig, runner: any CommandRunning
  ) throws {
    func path(_ url: URL) -> String { url.path(percentEncoded: false) }
    guard let layout = config.dmgLayoutPath else {
      try runner.checked(
        "diskutil",
        [
          "image", "create", "from", "--format", "UDZO", "--volumeName", config.appName,
          path(staging), path(dmg),
        ])
      return
    }
    let fm = FileManager.default
    guard fm.fileExists(atPath: path(layout)) else { throw PipelineError.notFound(path(layout)) }
    let work = dmg.deletingLastPathComponent().appending(path: "dmg-work")
    try? fm.removeItem(at: work)
    try fm.createDirectory(at: work.appending(path: "mount"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }
    let writable = work.appending(path: "writable.dmg")
    let mount = work.appending(path: "mount")
    try runner.checked(
      "diskutil",
      [
        "image", "create", "from", "--format", "UDRW", "--volumeName", config.appName,
        path(staging), path(writable),
      ])
    try runner.checked(
      "diskutil", ["image", "attach", "--nobrowse", "--mountPoint", path(mount), path(writable)])
    do {
      try runner.checked("ditto", [path(layout), path(mount.appending(path: ".DS_Store"))])
    } catch {
      _ = try? runner.run("diskutil", ["eject", path(mount)], mode: .silent)
      throw error
    }
    // Eject, not unmount: the conversion fails while the disk is still attached.
    try runner.checked("diskutil", ["eject", path(mount)])
    try runner.checked(
      "diskutil", ["image", "create", "from", "--format", "UDZO", path(writable), path(dmg)])
  }

  func buildDMG(appURL: URL, releaseDir: URL, version: String) throws -> URL {
    Console.step("Creating the DMG")
    let fm = FileManager.default
    let staging = releaseDir.appending(path: "dmg")
    let dmg = releaseDir.appending(path: "\(config.appName)-\(version).dmg")
    try? fm.removeItem(at: staging)
    try? fm.removeItem(at: dmg)
    try Self.stageDMG(app: appURL, into: staging, config: config, runner: runner)
    // `hdiutil create` is deprecated from macOS 27. The image is APFS, which every supported
    // macOS mounts.
    try Self.createImage(staging: staging, dmg: dmg, config: config, runner: runner)
    // The staged copy is an app bundle too; remove it before Launch Services sees it.
    try? fm.removeItem(at: staging)

    try runner.checked("codesign", ["--sign", config.signingIdentity, "--timestamp", path(dmg)])
    try submitForNotarization(dmg, releaseDir: releaseDir, label: "dmg-notarization")
    try runner.checked("xcrun", ["stapler", "staple", path(dmg)], mode: .stream)
    try runner.checked("xcrun", ["stapler", "validate", path(dmg)], mode: .stream)
    try runner.checked(
      "spctl",
      ["--assess", "--type", "open", "--context", "context:primary-signature", "--verbose=2", path(dmg)],
      mode: .stream)
    return dmg
  }

  /// Submits a ZIP or DMG, waits, and throws unless Apple accepted it. The JSON result is kept in
  /// `<label>-result.json`, the log of a rejected submission in `<label>-log.json`.
  func submitForNotarization(_ file: URL, releaseDir: URL, label: String) throws {
    let resultFile = releaseDir.appending(path: "\(label)-result.json")
    let submit = try runner.run(
      "xcrun",
      ["notarytool", "submit", path(file)] + config.notaryAuth.arguments + [
        "--wait", "--output-format", "json",
      ])
    try Data(submit.output.utf8).write(to: resultFile)
    Console.info(submit.output.trimmingCharacters(in: .whitespacesAndNewlines))
    let result = NotaryResult.parse(submit.output)
    guard submit.succeeded, result?.accepted == true else {
      if let id = result?.id {
        let log = releaseDir.appending(path: "\(label)-log.json")
        _ = try? runner.run(
          "xcrun", ["notarytool", "log", id] + config.notaryAuth.arguments + [path(log)],
          mode: .stream)
      }
      throw PipelineError.notarizationRejected(path(resultFile))
    }
  }

  func writeFeeds(
    info: VersionInfo, bundle: BundleInfo, uploadZip: URL, sha256: String, releaseDir: URL,
    sparkleBin: URL?, now: Date, channel: String? = nil, keeping: [String] = []
  ) throws -> (latestJSON: URL?, appcast: URL?) {
    Console.step(sparkleBin == nil ? "Writing latest.json" : "Writing latest.json and appcast.xml")
    let changelog = try Changelog(contentsOf: config.changelogPath)
    let downloadURL = config.downloadURL(for: uploadZip.lastPathComponent, version: info.version)
    var latestURL: URL?
    // latest.json describes the default-channel release only.
    if config.feedURL != nil && channel == nil {
      let url = releaseDir.appending(path: "latest.json")
      let notes = changelog.firstBullet(for: info.version) ?? ""
      // Without Sparkle, latest.json is the release record, so it pins the ZIP.
      let latest =
        sparkleBin == nil
        ? LatestJSON(version: info.version, notes: notes, url: downloadURL, sha256: sha256)
        : LatestJSON(version: info.version, notes: notes)
      try latest.encoded().write(to: url)
      latestURL = url
    }
    guard let sparkleBin else { return (latestURL, nil) }
    let keyArguments = config.sparkleKeyFile.map { ["--ed-key-file", path($0)] } ?? []
    let signOutput = try runner.checked(
      sparkleBin.appending(path: "sign_update").path(percentEncoded: false),
      keyArguments + [path(uploadZip)])
    let appcast = Appcast(
      appName: config.appName, shortVersion: bundle.shortVersion,
      bundleVersion: bundle.bundleVersion, minimumSystemVersion: info.minimumSystemVersion,
      notesHTML: try changelog.html(for: info.version),
      downloadURL: downloadURL,
      signature: try SparkleSignature(signUpdateOutput: signOutput), date: now, channel: channel)
    let appcastURL = releaseDir.appending(path: "appcast.xml")
    try Data(try appcast.xml(keeping: keeping).utf8).write(to: appcastURL)
    return (latestURL, appcastURL)
  }

  /// Every export registers its copy of the app with Launch Services, and Spotlight and
  /// notifications can then take the icon from an old copy. Keep only the installed app registered.
  func cleanUpLaunchServices() {
    let lsregister =
      "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    guard runner.isAvailable(lsregister) else { return }
    let appName = "\(config.appName).app"
    let fm = FileManager.default
    guard let walker = fm.enumerator(at: config.releasesRoot, includingPropertiesForKeys: nil)
    else { return }
    var copies: [URL] = []
    for case let url as URL in walker where url.lastPathComponent == appName {
      copies.append(url)
      walker.skipDescendants()
    }
    for copy in copies { _ = try? runner.run(lsregister, ["-u", path(copy)], mode: .silent) }
    let installed = "/Applications/\(appName)"
    if fm.fileExists(atPath: installed) {
      _ = try? runner.run(lsregister, ["-f", installed], mode: .silent)
    }
    Console.info("Unregistered \(copies.count) release copies of \(appName) from Launch Services.")
  }

  func printSummary(_ output: ReleaseOutput, info: VersionInfo) {
    Console.info("")
    Console.info("\(config.appName) \(info.version) (\(output.bundle.bundleVersion)) is signed, notarized, stapled and packaged.")
    Console.info("Upload ZIP: \(path(output.uploadZip))")
    if let latest = output.latestJSON { Console.info("latest.json: \(path(latest))") }
    if let appcast = output.appcast { Console.info("appcast.xml: \(path(appcast))") }
    if let dmg = output.dmg { Console.info("DMG: \(path(dmg))") }
    Console.info("SHA-256: \(output.sha256)")
    if output.uploaded {
      Console.info("Uploaded to \(config.uploadTarget)")
    } else {
      Console.info("Nothing uploaded and the cask left alone (--no-upload).")
    }
    if output.caskUpdated, let tapDir = config.tapDir {
      Console.info(
        output.tapPushed
          ? "Cask updated, committed and pushed."
          : "Cask updated and committed. Push the tap: git -C \(path(tapDir)) push")
    }
    if output.tagged { Console.info("Tagged v\(info.version) and pushed the tag.") }
  }

  private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}
