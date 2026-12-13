import Foundation

/// A new Homebrew cask for an app the tap does not have yet. `version` and `sha256` start as
/// placeholders; the first `dispatch release` fills them in and commits the file.
public struct CaskTemplate: Equatable, Sendable {
  public var token: String
  public var appName: String
  public var version: String
  /// The ZIP's address with Homebrew's `#{version}`.
  public var urlTemplate: String
  public var description: String
  public var homepage: String
  public var bundleID: String
  public var macOS: String
  public var autoUpdates: Bool
  public var sandboxed: Bool

  public init(
    token: String, appName: String, version: String, urlTemplate: String,
    description: String, homepage: String, bundleID: String, macOS: String, autoUpdates: Bool,
    sandboxed: Bool
  ) {
    self.token = token
    self.appName = appName
    self.version = version
    self.urlTemplate = urlTemplate
    self.description = description
    self.homepage = homepage
    self.bundleID = bundleID
    self.macOS = macOS
    self.autoUpdates = autoUpdates
    self.sandboxed = sandboxed
  }

  public func render() -> String {
    func q(_ s: String) -> String {
      s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
    var zap = [
      "~/Library/Application Support/\(bundleID)",
      "~/Library/Caches/\(bundleID)",
      "~/Library/HTTPStorages/\(bundleID)",
      "~/Library/Preferences/\(bundleID).plist",
    ]
    if sandboxed { zap.append("~/Library/Containers/\(bundleID)") }
    let zapLines = zap.sorted().map { "    \"\(q($0))\"," }.joined(separator: "\n")
    return """
      cask "\(token)" do
        version "\(q(version))"
        sha256 "\(String(repeating: "0", count: 64))"

        url "\(q(urlTemplate))"
        name "\(q(appName))"
        desc "\(q(description))"
        homepage "\(q(homepage))"

      \(autoUpdates ? "  auto_updates true\n" : "")  depends_on macos: \(macOS)

        app "\(q(appName)).app"

        zap trash: [
      \(zapLines)
        ]
      end

      """
  }
}

/// `dispatch cask`: writes a new cask into the tap from the project's settings.
public struct CaskCreator: Sendable {
  public let config: ResolvedConfig
  public let runner: any CommandRunning

  public init(config: ResolvedConfig, runner: any CommandRunning = SystemCommandRunner()) {
    self.config = config
    self.runner = runner
  }

  public func template(description: String, homepage: String?) throws -> CaskTemplate {
    let preflight = Preflight(config: config, runner: runner)
    let settings = try preflight.buildSettings(generateProject: false)
    let info =
      try settings.map(VersionInfo.parse(buildSettings:))
      ?? VersionInfo.read(infoPlist: config.infoPlistPath!)
    let bundleID: String?
    if let settings {
      bundleID = BuildSettings.value("PRODUCT_BUNDLE_IDENTIFIER", in: settings)
    } else {
      bundleID = (try? BundleInfo.dictionary(at: config.infoPlistPath!))?["CFBundleIdentifier"] as? String
    }
    guard let bundleID, !bundleID.isEmpty, !bundleID.contains("$(") else {
      throw CaskError.noBundleID
    }
    guard let macOS = Homebrew.macOSSymbol(forDeploymentTarget: info.minimumSystemVersion) else {
      throw PipelineError.noMacOSSymbol(info.minimumSystemVersion)
    }
    return CaskTemplate(
      token: config.caskToken, appName: config.appName, version: info.version,
      urlTemplate: config.caskURLTemplate, description: description,
      homepage: homepage ?? config.githubRepo.map { "https://github.com/\($0)" } ?? config.downloadURLPrefix, bundleID: bundleID, macOS: macOS,
      autoUpdates: config.appcastURL != nil, sandboxed: config.requireSandbox)
  }

  /// Writes the cask and returns its path. Refuses to replace an existing one unless `force`.
  public func write(_ template: CaskTemplate, force: Bool) throws -> URL {
    guard let caskPath = config.caskPath else { throw CaskError.noTap }
    let path = caskPath.path(percentEncoded: false)
    if FileManager.default.fileExists(atPath: path) && !force { throw CaskError.exists(path) }
    try FileManager.default.createDirectory(
      at: caskPath.deletingLastPathComponent(), withIntermediateDirectories: true)
    try template.render().write(to: caskPath, atomically: true, encoding: .utf8)
    return caskPath
  }
}
