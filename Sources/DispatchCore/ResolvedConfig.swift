import Foundation

/// Values shared by every app. They match what the release scripts hard-coded.
public struct Defaults: Equatable, Sendable {
  public var teamID: String
  public var signingIdentity: String
  /// The SSH host or `~/.ssh/config` alias rsync uploads to.
  public var uploadHost: String
  /// Folder on the server that holds one folder per app.
  public var uploadRoot: String
  /// Public address of `uploadRoot`.
  public var publicBaseURL: String
  public var tapDir: String

  public init(
    teamID: String, signingIdentity: String, uploadHost: String, uploadRoot: String,
    publicBaseURL: String, tapDir: String
  ) {
    self.teamID = teamID
    self.signingIdentity = signingIdentity
    self.uploadHost = uploadHost
    self.uploadRoot = uploadRoot
    self.publicBaseURL = publicBaseURL
    self.tapDir = tapDir
  }

  public static func standard(home: String = NSHomeDirectory()) -> Defaults {
    let teamID = "ABCDE12345"
    return Defaults(
      teamID: teamID,
      signingIdentity: "Developer ID Application: Jane Appleseed (\(teamID))",
      uploadHost: "example.com",
      uploadRoot: "casks",
      publicBaseURL: "https://casks.example.com",
      tapDir: home + "/homebrew-tap"
    )
  }
}

/// `dispatch.json` with every default filled in and absolute paths. Environment variables with the
/// names the release scripts used still override the matching values.
public struct ResolvedConfig: Equatable, Sendable {
  public var repoRoot: URL
  public var appName: String
  public var buildKind: AppConfig.BuildKind
  public var projectPath: URL?
  public var scheme: String?
  public var exportOptionsPath: URL?
  public var buildCommand: String?
  public var builtAppPath: URL?
  public var infoPlistPath: URL?
  public var changelogPath: URL
  public var releasesRoot: URL

  public var teamID: String
  public var signingIdentity: String
  public var notaryProfile: String

  public var uploadTarget: String
  public var downloadURLPrefix: String
  public var feedURL: String?
  public var appcastURL: String
  public var latestZipName: String
  public var latestDMGName: String

  public var makeDMG: Bool
  public var requireSandbox: Bool
  public var testCommand: String?
  public var tapDir: URL
  public var caskToken: String
  public var caskPath: URL

  public static let environmentKeys = [
    "NOTARY_PROFILE", "UPLOAD_TARGET", "FEED_URL", "APPCAST_URL", "DOWNLOAD_URL_PREFIX", "TAP_DIR",
  ]

  public init(
    config: AppConfig, repoRoot: URL, environment: [String: String] = [:],
    defaults: Defaults = .standard()
  ) throws {
    let app = config.app.trimmingCharacters(in: .whitespaces)
    guard !app.isEmpty else { throw ConfigError.emptyAppName }
    let build = config.build
    func path(_ relative: String) -> URL { repoRoot.appending(path: relative) }
    func env(_ key: String) -> String? {
      guard let value = environment[key], !value.isEmpty else { return nil }
      return value
    }

    self.repoRoot = repoRoot
    appName = app
    buildKind = build.kind
    changelogPath = path(config.changelog ?? "CHANGELOG.md")
    releasesRoot = path("build/releases")

    switch build.kind {
    case .xcodeproj, .xcodegen:
      projectPath = path(build.project ?? "\(app).xcodeproj")
      scheme = build.scheme ?? app
      exportOptionsPath = path(build.exportOptions ?? "scripts/ExportOptions.plist")
      buildCommand = nil
      builtAppPath = nil
      infoPlistPath = nil
    case .script:
      guard let command = build.command else { throw ConfigError.scriptBuildNeeds("command") }
      guard let appPath = build.appPath else { throw ConfigError.scriptBuildNeeds("appPath") }
      guard let infoPlist = build.infoPlist else {
        throw ConfigError.scriptBuildNeeds("infoPlist")
      }
      projectPath = nil
      scheme = nil
      exportOptionsPath = nil
      buildCommand = command
      builtAppPath = path(appPath)
      infoPlistPath = path(infoPlist)
    }

    teamID = defaults.teamID
    signingIdentity = defaults.signingIdentity
    notaryProfile = env("NOTARY_PROFILE") ?? config.notaryProfile ?? "\(app)-notary"

    let folder = config.feedFolder ?? app.lowercased()
    let publicFolder = "\(defaults.publicBaseURL)/\(folder)/"
    uploadTarget = env("UPLOAD_TARGET") ?? "\(defaults.uploadHost):\(defaults.uploadRoot)/\(folder)/"
    downloadURLPrefix = env("DOWNLOAD_URL_PREFIX") ?? publicFolder
    feedURL = (config.latestJSON ?? true) ? (env("FEED_URL") ?? publicFolder + "latest.json") : nil
    appcastURL = env("APPCAST_URL") ?? publicFolder + "appcast.xml"
    latestZipName = "\(app)-latest.zip"
    latestDMGName = "\(app)-latest.dmg"

    makeDMG = config.dmg ?? true
    requireSandbox = config.sandbox ?? true
    testCommand = config.test.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    let tap = env("TAP_DIR") ?? defaults.tapDir
    tapDir = URL(filePath: tap, relativeTo: repoRoot).standardizedFileURL
    caskToken = config.cask ?? app.lowercased()
    caskPath = tapDir.appending(path: "Casks/\(caskToken).rb")
  }
}
