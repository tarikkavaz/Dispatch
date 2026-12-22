import Foundation

/// The contents of `dispatch.json` in an app repository. Only `app` and `build.kind` are required;
/// everything else falls back to the defaults the release scripts used.
public struct AppConfig: Codable, Equatable, Sendable {
  public enum BuildKind: String, Codable, Sendable {
    /// A committed Xcode project, archived and exported with `xcodebuild`.
    case xcodeproj
    /// An XcodeGen `project.yml`. The generated project is archived like `xcodeproj`.
    case xcodegen
    /// The app's own build command produces the `.app` (VirtualRemote's `make-app.sh`).
    case script
  }

  public struct Build: Codable, Equatable, Sendable {
    public var kind: BuildKind
    /// Path of the `.xcodeproj`. Default: `<app>.xcodeproj`.
    public var project: String?
    /// Default: the app name.
    public var scheme: String?
    /// Default: `scripts/ExportOptions.plist`.
    public var exportOptions: String?
    /// `script` only: the build command, run with `/bin/sh -c` from the repository root.
    public var command: String?
    /// `script` only: the built `.app`.
    public var appPath: String?
    /// `script` only: the `Info.plist` that holds the version and the minimum system version.
    public var infoPlist: String?

    public init(
      kind: BuildKind, project: String? = nil, scheme: String? = nil, exportOptions: String? = nil,
      command: String? = nil, appPath: String? = nil, infoPlist: String? = nil
    ) {
      self.kind = kind
      self.project = project
      self.scheme = scheme
      self.exportOptions = exportOptions
      self.command = command
      self.appPath = appPath
      self.infoPlist = infoPlist
    }
  }

  /// The app name, as in `Posta.app`.
  public var app: String
  public var build: Build
  /// Homebrew cask token. Default: the app name in lower case.
  public var cask: String?
  /// Folder under the user config's `uploadRoot` and `publicBaseURL`. Default: the app name in
  /// lower case.
  public var feedFolder: String?
  /// Default: `<app>-notary`.
  public var notaryProfile: String?
  /// Default: `CHANGELOG.md`.
  public var changelog: String?
  /// Build a signed, notarized DMG next to the ZIP. Default: true.
  public var dmg: Bool?
  /// Write and upload `latest.json` for installs from before Sparkle. Default: true.
  public var latestJSON: Bool?
  /// A command run with `/bin/sh -c` from the repository root before the build, such as
  /// `swift test`. The release stops when it fails. Default: none.
  public var test: String?
  /// The app must turn on the App Sandbox (`com.apple.security.app-sandbox`); `check` and
  /// `release` fail without it. False only for an app that is unsandboxed by decision. Default: true.
  public var sandbox: Bool?
  /// Sign the ZIP for Sparkle and publish `appcast.xml`. False for an app without Sparkle:
  /// `latest.json`, with the ZIP's SHA-256, is then the release record. Default: true.
  public var sparkle: Bool?
  /// `owner/repo`: publish to that repository's GitHub Releases instead of the rsync server.
  /// Default: none.
  public var github: String?
  /// DMG window background image, copied to `.background/` in the DMG. Default: none.
  public var dmgBackground: String?
  /// The DMG window's Finder layout (`.DS_Store`), captured once with `dispatch dmg-layout`.
  /// Default: none, a plain window.
  public var dmgLayout: String?
  /// The Mac App Store build that `dispatch appstore` archives, exports and uploads. Default:
  /// none, and the app is not released to the store.
  public var appStore: AppStore?

  /// The Mac App Store variant of the app: its own scheme (no Sparkle) and a manual-signing export.
  public struct AppStore: Codable, Equatable, Sendable {
    /// The scheme that builds the store variant, such as `Subspace App Store`.
    public var scheme: String
    /// The name of the Mac App Store provisioning profile for the app's bundle ID.
    public var profile: String
    /// Default: `Apple Distribution`.
    public var signingCertificate: String?
    /// The Mac Installer Distribution identity, which the Keychain lists as
    /// `3rd Party Mac Developer Installer`. Default: that name.
    public var installerCertificate: String?
    /// The Mac App Store profile of each embedded extension (a widget, for example), by bundle ID,
    /// such as `{"com.example.app.widgets": "App Widgets Mac App Store"}`. Default: none.
    public var extensionProfiles: [String: String]?

    public init(
      scheme: String, profile: String, signingCertificate: String? = nil,
      installerCertificate: String? = nil, extensionProfiles: [String: String]? = nil
    ) {
      self.scheme = scheme
      self.profile = profile
      self.signingCertificate = signingCertificate
      self.installerCertificate = installerCertificate
      self.extensionProfiles = extensionProfiles
    }
  }

  public init(
    app: String, build: Build, cask: String? = nil, feedFolder: String? = nil,
    notaryProfile: String? = nil, changelog: String? = nil, dmg: Bool? = nil,
    latestJSON: Bool? = nil, test: String? = nil, sandbox: Bool? = nil, sparkle: Bool? = nil,
    github: String? = nil, dmgBackground: String? = nil, dmgLayout: String? = nil,
    appStore: AppStore? = nil
  ) {
    self.appStore = appStore
    self.github = github
    self.dmgBackground = dmgBackground
    self.dmgLayout = dmgLayout
    self.test = test
    self.sandbox = sandbox
    self.sparkle = sparkle
    self.app = app
    self.build = build
    self.cask = cask
    self.feedFolder = feedFolder
    self.notaryProfile = notaryProfile
    self.changelog = changelog
    self.dmg = dmg
    self.latestJSON = latestJSON
  }

  public static let fileName = "dispatch.json"

  /// The JSON schema `dispatch init` references, for editor completion and validation.
  public static let schemaURL =
    "https://raw.githubusercontent.com/tarikkavaz/Dispatch/master/schema/dispatch.schema.json"

  static let topLevelKeys: Set<String> = [
    "$schema", "app", "build", "cask", "feedFolder", "notaryProfile", "changelog", "dmg", "latestJSON", "test",
    "sandbox", "sparkle", "github", "dmgBackground", "dmgLayout", "appStore",
  ]
  static let buildKeys: Set<String> = [
    "kind", "project", "scheme", "exportOptions", "command", "appPath", "infoPlist",
  ]
  static let appStoreKeys: Set<String> = [
    "scheme", "profile", "signingCertificate", "installerCertificate", "extensionProfiles",
  ]

  /// Decodes `dispatch.json`. Unknown keys are an error, because Codable would otherwise ignore a
  /// misspelt key and silently fall back to a default.
  public static func decode(_ data: Data) throws -> AppConfig {
    try StrictJSON.decode(
      data, allowed: topLevelKeys, nested: ["build": buildKeys, "appStore": appStoreKeys])
  }

  public static func load(repoRoot: URL) throws -> AppConfig {
    let url = repoRoot.appending(path: fileName)
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
      throw ConfigError.notFound(url.path(percentEncoded: false))
    }
    return try ConfigError.in(url.path(percentEncoded: false)) { try decode(data) }
  }
}

/// JSON decoding that rejects unknown keys and names the key path of every error.
enum StrictJSON {
  /// Encodes `value` with sorted keys and `"$schema": schema` first.
  static func encode<T: Encodable>(_ value: T, schema: String) throws -> Data {
    let data = try JSONEncoder().encode(value)
    guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw ConfigError.notAnObject
    }
    object["$schema"] = schema
    return try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
      + Data("\n".utf8)
  }

  static func decode<T: Decodable>(
    _ data: Data, allowed: Set<String>, nested: [String: Set<String>] = [:]
  ) throws -> T {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ConfigError.invalidJSON(error.localizedDescription)
    }
    guard let root = object as? [String: Any] else { throw ConfigError.notAnObject }
    try checkKeys(root, allowed: allowed, at: "")
    for (key, keys) in nested {
      if let child = root[key] as? [String: Any] { try checkKeys(child, allowed: keys, at: key + ".") }
    }
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch let DecodingError.keyNotFound(key, context) {
      let path = (context.codingPath + [key]).map(\.stringValue).joined(separator: ".")
      throw ConfigError.missingKey(path)
    } catch let DecodingError.dataCorrupted(context) {
      let path = context.codingPath.map(\.stringValue).joined(separator: ".")
      throw ConfigError.invalidValue(path, context.debugDescription)
    } catch let DecodingError.typeMismatch(_, context) {
      let path = context.codingPath.map(\.stringValue).joined(separator: ".")
      throw ConfigError.invalidValue(path, context.debugDescription)
    }
  }

  private static func checkKeys(_ dict: [String: Any], allowed: Set<String>, at prefix: String)
    throws
  {
    let unknown = Set(dict.keys).subtracting(allowed).sorted()
    if let first = unknown.first { throw ConfigError.unknownKey(prefix + first) }
  }
}

public indirect enum ConfigError: Error, Equatable, CustomStringConvertible {
  case notFound(String)
  case invalidJSON(String)
  case notAnObject
  case unknownKey(String)
  case missingKey(String)
  case invalidValue(String, String)
  case emptyAppName
  case scriptBuildNeeds(String)
  /// No user config at the path. `dispatch setup` writes one.
  case userConfigMissing(String)
  case noTeamID(String)
  case noReleaseRecord
  case noUploadServer
  case appStoreNeedsXcodeBuild
  /// An error in the file at the path.
  case inFile(String, ConfigError)

  /// Runs `body` and names `path` in any `ConfigError` it throws.
  public static func `in`<T>(_ path: String, _ body: () throws -> T) throws -> T {
    do { return try body() } catch let error as ConfigError { throw ConfigError.inFile(path, error) }
  }

  public var description: String {
    switch self {
    case .notFound(let path): "No \(AppConfig.fileName) at \(path). Run `dispatch init` first."
    case .invalidJSON(let reason): "Not valid JSON: \(reason)"
    case .notAnObject: "The file must hold a JSON object."
    case .unknownKey(let key): "Unknown key: \(key)"
    case .missingKey(let key): "Missing key: \(key)"
    case .invalidValue(let key, let reason): "Invalid value for \(key): \(reason)"
    case .emptyAppName: "`app` in \(AppConfig.fileName) is empty."
    case .scriptBuildNeeds(let key): "A `script` build needs build.\(key) in \(AppConfig.fileName)."
    case .userConfigMissing(let path):
      "No user config at \(path). Run `dispatch setup` to write it (DISPATCH_CONFIG sets another path)."
    case .noTeamID(let identity):
      "Cannot read a team ID from \"\(identity)\". Set teamID in the user config."
    case .noReleaseRecord:
      "\"sparkle\": false needs latest.json: without an appcast it records the served release. Remove \"latestJSON\": false."
    case .noUploadServer:
      "The user config has no upload server (uploadHost, uploadRoot, publicBaseURL). Add them with `dispatch setup --force`, or publish to GitHub Releases with \"github\": \"owner/repo\" in dispatch.json."
    case .appStoreNeedsXcodeBuild:
      "\"appStore\" needs an Xcode build (build.kind xcodeproj or xcodegen): the store package is exported from an archive."
    case .inFile(let path, let error): "\(path): \(error.description)"
    }
  }
}
