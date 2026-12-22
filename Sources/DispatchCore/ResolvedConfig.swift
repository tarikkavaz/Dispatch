import Foundation

/// How `notarytool` authenticates.
public enum NotaryAuth: Equatable, Sendable {
  /// A Keychain profile that `dispatch setup-notary` stored.
  case profile(String)
  /// An App Store Connect API key: the `.p8` file, its key ID and the issuer ID.
  case apiKey(path: String, keyID: String, issuer: String)

  /// The `notarytool` options for this authentication.
  public var arguments: [String] {
    switch self {
    case .profile(let name): ["--keychain-profile", name]
    case .apiKey(let path, let keyID, let issuer): ["--key", path, "--key-id", keyID, "--issuer", issuer]
    }
  }

  public var summary: String {
    switch self {
    case .profile(let name): "Keychain profile \(name)"
    case .apiKey(let path, let keyID, _): "API key \(keyID) (\(path))"
    }
  }
}

/// `dispatch.json` and the user config, with every default filled in and absolute paths. Environment variables with the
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
  /// The API key when one is configured, else the Keychain profile.
  public var notaryAuth: NotaryAuth
  /// The Sparkle private key file, when the key is not in the Keychain.
  public var sparkleKeyFile: URL?

  /// `owner/repo` when the app publishes to GitHub Releases instead of the rsync server.
  public var githubRepo: String?
  /// The rsync destination, or a description of the GitHub repository.
  public var uploadTarget: String
  /// The address versioned files are served under, for the rsync server. GitHub Releases use
  /// `downloadURL(for:version:)`, which puts the version in the path.
  public var downloadURLPrefix: String
  public var feedURL: String?
  /// Nil for an app without Sparkle (`"sparkle": false`); `latest.json` is then the release record.
  public var appcastURL: String?
  public var latestZipName: String
  public var latestDMGName: String

  public var makeDMG: Bool
  public var dmgBackgroundPath: URL?
  public var dmgLayoutPath: URL?
  public var requireSandbox: Bool
  public var testCommand: String?
  /// Nil when neither the user config nor `TAP_DIR` names a tap: releases leave Homebrew alone.
  public var tapDir: URL?
  public var caskToken: String
  public var caskPath: URL?

  /// The Mac App Store settings with defaults, when `dispatch.json` has `appStore`.
  public var appStore: AppStoreSettings?
  /// The API key `dispatch appstore` uses: `appStoreKey`, else `notaryKey`.
  public var appStoreKey: UserConfig.NotaryKey?
  /// Where `dispatch appstore` keeps its builds, apart from `releasesRoot`, so `--resume`,
  /// `publish` and `dmg-layout` never pick up a store build.
  public var appStoreRoot: URL

  public struct AppStoreSettings: Equatable, Sendable {
    public var scheme: String
    public var profile: String
    public var signingCertificate: String
    public var installerCertificate: String
    /// Extension bundle ID to Mac App Store profile name; the export signs each extension with it.
    public var extensionProfiles: [String: String] = [:]

    public static let defaultSigningCertificate = "Apple Distribution"
    public static let defaultInstallerCertificate = "3rd Party Mac Developer Installer"
  }

  public static let environmentKeys = [
    "NOTARY_PROFILE", "NOTARY_KEY", "NOTARY_KEY_ID", "NOTARY_ISSUER", "SPARKLE_KEY_FILE",
    "UPLOAD_TARGET", "FEED_URL", "APPCAST_URL", "DOWNLOAD_URL_PREFIX", "TAP_DIR",
  ]

  public init(
    config: AppConfig, repoRoot: URL, environment: [String: String] = [:], user: UserConfig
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

    teamID = try user.resolvedTeamID()
    signingIdentity = user.signingIdentity
    notaryProfile = env("NOTARY_PROFILE") ?? config.notaryProfile ?? "\(app)-notary"
    if let key = env("NOTARY_KEY"), let keyID = env("NOTARY_KEY_ID"), let issuer = env("NOTARY_ISSUER") {
      notaryAuth = .apiKey(path: key, keyID: keyID, issuer: issuer)
    } else if let key = user.notaryKey {
      notaryAuth = .apiKey(path: key.path, keyID: key.keyID, issuer: key.issuer)
    } else {
      notaryAuth = .profile(notaryProfile)
    }
    sparkleKeyFile = (env("SPARKLE_KEY_FILE") ?? user.sparkleKeyFile).map { URL(filePath: $0) }

    let folder = config.feedFolder ?? app.lowercased()
    let publicFolder: String
    if let repo = config.github {
      guard repo.wholeMatch(of: /[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+/) != nil else {
        throw ConfigError.invalidValue("github", "expected owner/repo, got \(repo)")
      }
      githubRepo = repo
      uploadTarget = "GitHub Releases of \(repo)"
      publicFolder = "https://github.com/\(repo)/releases/latest/download/"
      downloadURLPrefix = "https://github.com/\(repo)/releases/download/"
    } else {
      guard let host = user.uploadHost, let uploadRoot = user.uploadRoot,
        let publicBase = user.publicBaseURL
      else { throw ConfigError.noUploadServer }
      let base = publicBase.trimmingSuffix("/")
      let root = uploadRoot.trimmingSuffix("/")
      githubRepo = nil
      publicFolder = "\(base)/\(folder)/"
      uploadTarget =
        env("UPLOAD_TARGET") ?? "\(host):\(root.isEmpty ? "" : root + "/")\(folder)/"
      downloadURLPrefix = env("DOWNLOAD_URL_PREFIX") ?? publicFolder
    }
    feedURL = (config.latestJSON ?? true) ? (env("FEED_URL") ?? publicFolder + "latest.json") : nil
    let sparkle = config.sparkle ?? true
    guard sparkle || feedURL != nil else { throw ConfigError.noReleaseRecord }
    appcastURL = sparkle ? (env("APPCAST_URL") ?? publicFolder + "appcast.xml") : nil
    latestZipName = "\(app)-latest.zip"
    latestDMGName = "\(app)-latest.dmg"

    makeDMG = config.dmg ?? true
    dmgBackgroundPath = config.dmgBackground.map(path)
    dmgLayoutPath = config.dmgLayout.map(path)
    requireSandbox = config.sandbox ?? true
    testCommand = config.test.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    let tap = env("TAP_DIR") ?? user.tapDir.flatMap { $0.isEmpty ? nil : $0 }
    tapDir = tap.map { URL(filePath: $0, relativeTo: repoRoot).standardizedFileURL }
    caskToken = config.cask ?? app.lowercased()
    caskPath = tapDir?.appending(path: "Casks/\(caskToken).rb")

    appStoreRoot = path("build/appstore")
    appStoreKey = user.appStoreKey ?? user.notaryKey
    if let store = config.appStore {
      guard build.kind != .script else { throw ConfigError.appStoreNeedsXcodeBuild }
      appStore = AppStoreSettings(
        scheme: store.scheme, profile: store.profile,
        signingCertificate: store.signingCertificate ?? AppStoreSettings.defaultSigningCertificate,
        installerCertificate: store.installerCertificate
          ?? AppStoreSettings.defaultInstallerCertificate,
        extensionProfiles: store.extensionProfiles ?? [:])
    } else {
      appStore = nil
    }
  }

  /// Where a versioned file of `version` is downloaded from.
  public func downloadURL(for name: String, version: String) -> String {
    githubRepo == nil ? downloadURLPrefix + name : downloadURLPrefix + "v\(version)/\(name)"
  }

  /// Where the newest copy of a file is served: the server folder, or GitHub's
  /// `releases/latest/download`, which redirects to the newest published release.
  public func latestURL(for name: String) -> String {
    githubRepo.map { "https://github.com/\($0)/releases/latest/download/\(name)" }
      ?? downloadURLPrefix + name
  }

  /// The cask's `url` line, with Homebrew's `#{version}`.
  public var caskURLTemplate: String {
    let zip = "\(appName)-#{version}.zip"
    return githubRepo == nil ? downloadURLPrefix + zip : downloadURLPrefix + "v#{version}/\(zip)"
  }
}
