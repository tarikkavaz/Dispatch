import Foundation

/// The checks `dispatch check` runs and every release runs first: tools, signing identity, notary
/// profile, Sparkle tools and key, version, changelog, Homebrew symbol and tap.
public struct Preflight: Sendable {
  public struct Result: Sendable {
    /// Nil for an app without Sparkle.
    public var sparkleBin: URL?
    public var info: VersionInfo
    public var macOSSymbol: String
    public var sandbox: SandboxCheck
  }

  public enum SandboxCheck: Sendable, Equatable {
    /// `"sandbox": false` in `dispatch.json`.
    case notRequired
    /// The build settings turn it on. The release checks the signed app again.
    case inBuildSettings
    /// A `script` build has no build settings to read, so only the signed app is checked.
    case afterBuild
  }

  public let config: ResolvedConfig
  public let runner: any CommandRunning
  public let environment: [String: String]

  public init(
    config: ResolvedConfig, runner: any CommandRunning,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.config = config
    self.runner = runner
    self.environment = environment
  }

  public func requiredTools(upload: Bool) -> [String] {
    var tools = ["codesign", "ditto", "git", "lipo", "open", "security", "spctl", "unzip", "xcrun"]
    switch config.buildKind {
    case .xcodeproj: tools.append("xcodebuild")
    case .xcodegen: tools += ["xcodebuild", "xcodegen"]
    case .script: break
    }
    if upload { tools += config.githubRepo == nil ? ["curl", "rsync"] : ["curl", "gh"] }
    if config.makeDMG { tools.append("diskutil") }
    return tools
  }

  /// Runs every check. `generateProject` runs `xcodegen generate` before reading the version; when
  /// false, it still runs for an `xcodegen` app whose project does not exist yet.
  public func run(upload: Bool, generateProject: Bool) throws -> Result {
    for tool in requiredTools(upload: upload) where !runner.isAvailable(tool) {
      throw PipelineError.toolMissing(tool)
    }
    if config.makeDMG {
      for file in [config.dmgBackgroundPath, config.dmgLayoutPath].compactMap({ $0 })
      where !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
        throw PipelineError.notFound(file.path(percentEncoded: false))
      }
    }
    if upload, let repo = config.githubRepo {
      let view = try runner.run("gh", ["repo", "view", repo, "--json", "name"], mode: .silent)
      guard view.succeeded else { throw PipelineError.githubUnavailable(repo) }
    }

    let identities = try runner.checked("security", ["find-identity", "-v", "-p", "codesigning"])
    guard identities.contains(config.signingIdentity) else {
      throw PipelineError.identityMissing(config.signingIdentity)
    }

    if case .apiKey(let path, _, _) = config.notaryAuth,
      !FileManager.default.fileExists(atPath: path)
    {
      throw PipelineError.notFound(path)
    }
    let history = try runner.run(
      "xcrun", ["notarytool", "history"] + config.notaryAuth.arguments + ["--output-format", "json"],
      mode: .silent)
    guard history.succeeded else {
      switch config.notaryAuth {
      case .profile(let name): throw PipelineError.notaryProfileInvalid(name)
      case .apiKey(_, let keyID, _): throw PipelineError.notaryKeyInvalid(keyID)
      }
    }

    var sparkleBin: URL?
    if config.appcastURL != nil {
      guard let bin = Self.sparkleBin(config: config, environment: environment),
        runner.isAvailable(bin.appending(path: "sign_update").path(percentEncoded: false))
      else { throw PipelineError.sparkleToolsNotFound }
      if let keyFile = config.sparkleKeyFile {
        guard FileManager.default.fileExists(atPath: keyFile.path(percentEncoded: false)) else {
          throw PipelineError.notFound(keyFile.path(percentEncoded: false))
        }
      } else {
        let key = try runner.run(
          bin.appending(path: "generate_keys").path(percentEncoded: false), ["-p"], mode: .silent)
        guard key.succeeded else { throw PipelineError.sparkleKeyMissing }
      }
      sparkleBin = bin
    }

    let settings = try buildSettings(generateProject: generateProject)
    let info =
      try settings.map(VersionInfo.parse(buildSettings:))
      ?? VersionInfo.read(infoPlist: config.infoPlistPath!)
    let sandbox = try checkSandbox(buildSettings: settings)
    try checkBundleExecutable(buildSettings: settings)
    _ = try Changelog(contentsOf: config.changelogPath).html(for: info.version)
    guard let symbol = Homebrew.macOSSymbol(forDeploymentTarget: info.minimumSystemVersion) else {
      throw PipelineError.noMacOSSymbol(info.minimumSystemVersion)
    }
    try checkTap()
    return Result(sparkleBin: sparkleBin, info: info, macOSSymbol: symbol, sandbox: sandbox)
  }

  public func versionInfo(generateProject: Bool) throws -> VersionInfo {
    if let settings = try buildSettings(generateProject: generateProject) {
      return try VersionInfo.parse(buildSettings: settings)
    }
    return try VersionInfo.read(infoPlist: config.infoPlistPath!)
  }

  /// Fails when the app must be sandboxed and its build settings do not turn the sandbox on.
  public func checkSandbox(buildSettings settings: String?) throws -> SandboxCheck {
    guard config.requireSandbox else { return .notRequired }
    guard let settings, let project = config.projectPath else { return .afterBuild }
    guard Sandbox.isEnabled(buildSettings: settings, projectDirectory: project.deletingLastPathComponent())
    else { throw PipelineError.notSandboxed("The \(config.scheme ?? config.appName) target") }
    return .inBuildSettings
  }

  /// Fails when the app's hand-written Info.plist lacks `CFBundleExecutable`.
  public func checkBundleExecutable(buildSettings settings: String?) throws {
    if let settings, let project = config.projectPath {
      if let file = BundleExecutable.missingFile(
        buildSettings: settings, projectDirectory: project.deletingLastPathComponent())
      {
        throw PipelineError.noBundleExecutable(file.path(percentEncoded: false))
      }
    } else if let plist = config.infoPlistPath, BundleExecutable.isMissing(in: plist) {
      throw PipelineError.noBundleExecutable(plist.path(percentEncoded: false))
    }
  }

  /// `xcodebuild -showBuildSettings` of the app target, or nil for a `script` build.
  public func buildSettings(generateProject: Bool) throws -> String? {
    switch config.buildKind {
    case .script:
      return nil
    case .xcodeproj, .xcodegen:
      let project = config.projectPath!
      let projectExists = FileManager.default.fileExists(atPath: project.path(percentEncoded: false))
      if config.buildKind == .xcodegen && (generateProject || !projectExists) {
        Console.step("Generating \(project.lastPathComponent) from project.yml")
        // In the project's folder, where project.yml lives (a subfolder in Correctify).
        try runner.checked(
          "xcodegen", ["generate"], in: project.deletingLastPathComponent(), mode: .stream)
      }
      guard FileManager.default.fileExists(atPath: project.path(percentEncoded: false)) else {
        throw PipelineError.notFound(project.path(percentEncoded: false))
      }
      return try runner.checked(
        "xcodebuild",
        [
          "-project", project.path(percentEncoded: false), "-target", config.scheme!,
          "-configuration", "Release", "-showBuildSettings",
        ])
    }
  }

  /// The tap must be the top level of its own Git repository, so a mistyped path or an enclosing
  /// repository is never mistaken for it.
  public func checkTap() throws {
    guard let tapDir = config.tapDir else { return }
    let tap = tapDir.resolvingSymlinksInPath().path(percentEncoded: false)
      .trimmingSuffix("/")
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: tap, isDirectory: &isDirectory),
      isDirectory.boolValue
    else { throw PipelineError.tapProblem("directory not found: \(tap)") }
    let result = try runner.run("git", ["-C", tap, "rev-parse", "--show-toplevel"])
    let top = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard result.succeeded else { throw PipelineError.tapProblem("not a Git repository: \(tap)") }
    // Normalise git's answer the same way: resolvingSymlinksInPath turns /private/tmp into /tmp,
    // while git prints the /private form.
    let normalisedTop = URL(filePath: top).resolvingSymlinksInPath().path(percentEncoded: false)
      .trimmingSuffix("/")
    guard normalisedTop == tap else {
      throw PipelineError.tapProblem("\(tap) is inside the Git repository \(top), not its top level")
    }
  }

  /// `SPARKLE_BIN`, else the Sparkle package of the newest DerivedData folder of the project
  /// (named after the `.xcodeproj`, which is `Native` for NativeKeys), else SwiftPM's `.build`.
  public static func sparkleBin(
    config: ResolvedConfig, environment: [String: String], home: String = NSHomeDirectory()
  ) -> URL? {
    if let path = environment["SPARKLE_BIN"], !path.isEmpty { return URL(filePath: path) }
    let suffix = "SourcePackages/artifacts/sparkle/Sparkle/bin"
    switch config.buildKind {
    case .script:
      return config.repoRoot.appending(path: ".build/artifacts/sparkle/Sparkle/bin")
    case .xcodeproj, .xcodegen:
      let name = config.projectPath!.deletingPathExtension().lastPathComponent
      let derived = URL(filePath: home).appending(path: "Library/Developer/Xcode/DerivedData")
      let fm = FileManager.default
      let entries =
        (try? fm.contentsOfDirectory(
          at: derived, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
      return entries
        .filter { $0.lastPathComponent.hasPrefix(name + "-") }
        .map { $0.appending(path: suffix) }
        .filter { fm.fileExists(atPath: $0.path(percentEncoded: false)) }
        .max { modified($0) < modified($1) }
    }
  }

  private static func modified(_ url: URL) -> Date {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
      ?? .distantPast
  }
}

extension String {
  func trimmingSuffix(_ suffix: String) -> String {
    hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
  }
}
