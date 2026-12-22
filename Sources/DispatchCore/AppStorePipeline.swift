import Foundation

public struct AppStoreOptions: Sendable {
  public var allowDirty = false
  /// Upload the validated package to App Store Connect. False stops after validation.
  public var upload = true

  public init(allowDirty: Bool = false, upload: Bool = true) {
    self.allowDirty = allowDirty
    self.upload = upload
  }
}

/// What `dispatch appstore` leaves on disk.
public struct AppStoreOutput: Sendable {
  public var directory: URL
  public var package: URL
  public var bundle: BundleInfo
  public var bundleID: String
  public var uploaded: Bool
}

/// The Mac App Store lane: archive the store scheme, export an installer package signed with the
/// distribution identities and the app's Mac App Store profile, check it, validate it with App
/// Store Connect and upload it. Nothing of the direct release (notarization, ZIP, feeds, cask) runs.
///
/// The export signs manually: with automatic signing, `xcodebuild` asks for cloud signing, which an
/// App Manager API key may not use ("Cloud signing permission error").
public struct AppStorePipeline: Sendable {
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

  public func run(_ options: AppStoreOptions, now: Date = Date()) throws -> AppStoreOutput {
    guard let store = config.appStore else { throw PipelineError.appStoreNotConfigured }
    guard let key = config.appStoreKey else { throw PipelineError.appStoreKeyMissing }
    guard FileManager.default.fileExists(atPath: key.path) else {
      throw PipelineError.notFound(key.path)
    }
    if !options.allowDirty {
      let status = try runner.checked("git", ["status", "--short"], in: config.repoRoot)
      guard status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PipelineError.dirtyWorktree
      }
    }
    try checkIdentities(store)

    let info = try Preflight(config: config, runner: runner, environment: environment)
      .versionInfo(generateProject: true)
    let app = config.appName
    let fm = FileManager.default
    let directory = config.appStoreRoot.appending(
      path: ReleaseDirectory.timestamped(base: ReleaseDirectory.baseName(app: app, info: info), date: now))
    guard !fm.fileExists(atPath: path(directory)) else {
      throw PipelineError.releaseDirectoryExists(path(directory))
    }
    if let test = config.testCommand {
      Console.step("Running the tests: \(test)")
      try runner.checked("/bin/sh", ["-c", test], in: config.repoRoot, mode: .stream)
    }
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)

    let keyArguments = [
      "-authenticationKeyPath", key.path, "-authenticationKeyID", key.keyID,
      "-authenticationKeyIssuerID", key.issuer,
    ]
    let archive = directory.appending(path: "\(directory.lastPathComponent).xcarchive")
    Console.step("Archiving \(store.scheme) \(info.version) (\(info.buildNumber))")
    try runner.checked(
      "xcodebuild",
      [
        "-project", path(config.projectPath!), "-scheme", store.scheme,
        "-configuration", "Release", "-destination", "generic/platform=macOS",
        "-archivePath", path(archive), "-allowProvisioningUpdates",
      ] + keyArguments + ["archive"], in: config.repoRoot, mode: .stream)

    Console.step("Checking the archived app for the store")
    let archivedApp = try Self.archivedApp(in: archive, appName: app)
    let bundle = try BundleInfo(app: archivedApp)
    guard bundle.shortVersion == info.version else {
      throw PipelineError.versionMismatch(expected: info.version, inApp: bundle.shortVersion)
    }
    let bundleID = try Self.bundleID(of: archivedApp)
    let leftovers = Self.updaterLeftovers(in: archivedApp)
    guard leftovers.isEmpty else { throw PipelineError.updaterInStoreBuild(leftovers) }
    let entitlements = Data(
      try runner.checked("codesign", ["-d", "--entitlements", "-", "--xml", path(archivedApp)]).utf8)
    guard Sandbox.isEnabled(entitlements: entitlements) else {
      throw PipelineError.notSandboxed("The archived store app")
    }
    for exception in Self.temporaryExceptions(entitlements: entitlements) {
      Console.warn("\(exception) is a temporary exception; App Review asks why the app needs it.")
    }
    Console.info("\(bundleID) \(bundle.shortVersion) (\(bundle.bundleVersion)), sandboxed, no Sparkle")

    Console.step("Exporting the installer package with \(store.signingCertificate) and profile \(store.profile)")
    let exportOptions = directory.appending(path: "ExportOptions.plist")
    try Self.exportOptions(teamID: config.teamID, bundleID: bundleID, store: store).write(to: exportOptions)
    let export = directory.appending(path: "export")
    try runner.checked(
      "xcodebuild",
      [
        "-exportArchive", "-archivePath", path(archive), "-exportPath", path(export),
        "-exportOptionsPlist", path(exportOptions),
      ], in: config.repoRoot, mode: .stream)
    let package = export.appending(path: "\(app).pkg")
    guard fm.fileExists(atPath: path(package)) else { throw PipelineError.notFound(path(package)) }
    try verifyPackage(package, store: store, appName: app, directory: directory)

    let altoolAuth = [
      "-t", "macos", "--apiKey", key.keyID, "--apiIssuer", key.issuer, "--p8-file-path", key.path,
    ]
    Console.step("Validating with App Store Connect")
    try runner.checked(
      "xcrun", ["altool", "--validate-app", "-f", path(package)] + altoolAuth,
      mode: .streamWithoutInput)

    if options.upload {
      Console.step("Uploading to App Store Connect")
      try runner.checked(
        "xcrun", ["altool", "--upload-app", "-f", path(package)] + altoolAuth,
        mode: .streamWithoutInput)
    }

    let output = AppStoreOutput(
      directory: directory, package: package, bundle: bundle, bundleID: bundleID,
      uploaded: options.upload)
    printSummary(output)
    return output
  }

  // MARK: Steps

  /// Both distribution identities must be in the Keychain before a long archive.
  func checkIdentities(_ store: ResolvedConfig.AppStoreSettings) throws {
    let identities = try runner.checked("security", ["find-identity", "-v"])
    for name in [store.signingCertificate, store.installerCertificate]
    where !Self.hasIdentity(named: name, in: identities) {
      throw PipelineError.identityMissing(name)
    }
  }

  /// Checks the package's installer signature, then expands it and checks the app's signature.
  func verifyPackage(
    _ package: URL, store: ResolvedConfig.AppStoreSettings, appName: String, directory: URL
  ) throws {
    let signature = try runner.checked("pkgutil", ["--check-signature", path(package)])
    guard signature.contains(store.installerCertificate) else {
      throw PipelineError.wrongSigningIdentity(store.installerCertificate)
    }
    let fm = FileManager.default
    let expanded = directory.appending(path: "package-contents")
    try? fm.removeItem(at: expanded)
    // The expanded copy is an app bundle; remove it so Launch Services does not keep it.
    defer { try? fm.removeItem(at: expanded) }
    try runner.checked("pkgutil", ["--expand-full", path(package), path(expanded)])
    guard let app = Self.findApp(named: appName, under: expanded) else {
      throw PipelineError.notFound("\(appName).app in \(path(package))")
    }
    let details = try runner.checked("codesign", ["-dv", "--verbose=4", path(app)], mode: .captureMerged)
    guard details.contains("Authority=\(store.signingCertificate)") else {
      throw PipelineError.wrongSigningIdentity(store.signingCertificate)
    }
    Console.info("Package signed with \(store.installerCertificate), app with \(store.signingCertificate)")
  }

  func printSummary(_ output: AppStoreOutput) {
    Console.info("")
    Console.info("\(config.appName) \(output.bundle.shortVersion) (\(output.bundle.bundleVersion)) for the Mac App Store is signed and validated.")
    Console.info("Package: \(path(output.package))")
    if output.uploaded {
      Console.info("Uploaded. App Store Connect processes the build before it shows under TestFlight and can be submitted.")
    } else {
      Console.info("Nothing uploaded (--no-upload).")
    }
  }

  // MARK: Parts

  /// The export options for a manual-signing App Store Connect export to a local folder. A manual
  /// export needs a profile for every signed bundle, so embedded extensions get theirs from
  /// `extensionProfiles`; the app's own profile wins if a bundle ID is listed twice.
  static func exportOptions(
    teamID: String, bundleID: String, store: ResolvedConfig.AppStoreSettings
  ) throws -> Data {
    var profiles = store.extensionProfiles
    profiles[bundleID] = store.profile
    let options: [String: Any] = [
      "method": "app-store-connect",
      "destination": "export",
      "teamID": teamID,
      "signingStyle": "manual",
      "signingCertificate": store.signingCertificate,
      "installerSigningCertificate": store.installerCertificate,
      "provisioningProfiles": profiles,
    ]
    return try PropertyListSerialization.data(fromPropertyList: options, format: .xml, options: 0)
  }

  /// `security find-identity` lists identities as `"Name: Person (TEAM)"`; `name` is the part
  /// before the colon, or the whole quoted name.
  static func hasIdentity(named name: String, in output: String) -> Bool {
    output.contains("\"\(name):") || output.contains("\"\(name)\"")
  }

  /// What App Review rejects in a store build: Sparkle's framework and its `SU*` Info.plist keys.
  static func updaterLeftovers(in app: URL) -> [String] {
    var found: [String] = []
    let sparkle = app.appending(path: "Contents/Frameworks/Sparkle.framework")
    if FileManager.default.fileExists(atPath: sparkle.path(percentEncoded: false)) {
      found.append("Contents/Frameworks/Sparkle.framework")
    }
    let plist = (try? BundleInfo.dictionary(at: app.appending(path: "Contents/Info.plist"))) ?? [:]
    found += plist.keys.filter { $0.hasPrefix("SU") }.sorted().map { "Info.plist key \($0)" }
    return found
  }

  /// The `com.apple.security.temporary-exception.*` keys of a signature's entitlements.
  static func temporaryExceptions(entitlements: Data) -> [String] {
    guard
      let plist = try? PropertyListSerialization.propertyList(from: entitlements, format: nil)
        as? [String: Any]
    else { return [] }
    return plist.keys.filter { $0.hasPrefix("com.apple.security.temporary-exception.") }.sorted()
  }

  static func bundleID(of app: URL) throws -> String {
    let url = app.appending(path: "Contents/Info.plist")
    guard let id = try BundleInfo.dictionary(at: url)["CFBundleIdentifier"] as? String, !id.isEmpty
    else { throw PipelineError.missingPlistKey("CFBundleIdentifier", url.path(percentEncoded: false)) }
    return id
  }

  static func archivedApp(in archive: URL, appName: String) throws -> URL {
    let app = archive.appending(path: "Products/Applications/\(appName).app")
    guard FileManager.default.fileExists(atPath: app.path(percentEncoded: false)) else {
      throw PipelineError.notFound(app.path(percentEncoded: false))
    }
    return app
  }

  static func findApp(named appName: String, under folder: URL) -> URL? {
    guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    else { return nil }
    for case let url as URL in walker where url.lastPathComponent == "\(appName).app" {
      return url
    }
    return nil
  }

  private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}
