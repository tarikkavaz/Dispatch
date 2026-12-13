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
  /// Folder on casks.example.com. Default: the app name in lower case.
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

  public init(
    app: String, build: Build, cask: String? = nil, feedFolder: String? = nil,
    notaryProfile: String? = nil, changelog: String? = nil, dmg: Bool? = nil,
    latestJSON: Bool? = nil, test: String? = nil, sandbox: Bool? = nil
  ) {
    self.test = test
    self.sandbox = sandbox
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

  static let topLevelKeys: Set<String> = [
    "app", "build", "cask", "feedFolder", "notaryProfile", "changelog", "dmg", "latestJSON", "test",
    "sandbox",
  ]
  static let buildKeys: Set<String> = [
    "kind", "project", "scheme", "exportOptions", "command", "appPath", "infoPlist",
  ]

  /// Decodes `dispatch.json`. Unknown keys are an error, because Codable would otherwise ignore a
  /// misspelt key and silently fall back to a default.
  public static func decode(_ data: Data) throws -> AppConfig {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ConfigError.invalidJSON(error.localizedDescription)
    }
    guard let root = object as? [String: Any] else { throw ConfigError.notAnObject }
    try checkKeys(root, allowed: topLevelKeys, at: "")
    if let build = root["build"] as? [String: Any] {
      try checkKeys(build, allowed: buildKeys, at: "build.")
    }
    do {
      return try JSONDecoder().decode(AppConfig.self, from: data)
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

  public static func load(repoRoot: URL) throws -> AppConfig {
    let url = repoRoot.appending(path: fileName)
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
      throw ConfigError.notFound(url.path(percentEncoded: false))
    }
    return try decode(data)
  }

  private static func checkKeys(_ dict: [String: Any], allowed: Set<String>, at prefix: String)
    throws
  {
    let unknown = Set(dict.keys).subtracting(allowed).sorted()
    if let first = unknown.first { throw ConfigError.unknownKey(prefix + first) }
  }
}

public enum ConfigError: Error, Equatable, CustomStringConvertible {
  case notFound(String)
  case invalidJSON(String)
  case notAnObject
  case unknownKey(String)
  case missingKey(String)
  case invalidValue(String, String)
  case emptyAppName
  case scriptBuildNeeds(String)

  public var description: String {
    switch self {
    case .notFound(let path): "No \(AppConfig.fileName) at \(path). Run `dispatch init` first."
    case .invalidJSON(let reason): "\(AppConfig.fileName) is not valid JSON: \(reason)"
    case .notAnObject: "\(AppConfig.fileName) must hold a JSON object."
    case .unknownKey(let key): "Unknown key in \(AppConfig.fileName): \(key)"
    case .missingKey(let key): "Missing key in \(AppConfig.fileName): \(key)"
    case .invalidValue(let key, let reason): "Invalid value for \(key): \(reason)"
    case .emptyAppName: "`app` in \(AppConfig.fileName) is empty."
    case .scriptBuildNeeds(let key): "A `script` build needs build.\(key) in \(AppConfig.fileName)."
    }
  }
}
