import Foundation

/// The values every app of one developer shares: signing identity, upload server and Homebrew tap.
/// They live in `~/.config/dispatch/config.json` (or `$DISPATCH_CONFIG`), never in an app
/// repository. `dispatch setup` writes the file; `config.example.json` shows every key.
public struct UserConfig: Codable, Equatable, Sendable {
  /// `Developer ID Application: Name (TEAMID)`, as `security find-identity` lists it.
  public var signingIdentity: String
  /// Default: the team ID in parentheses at the end of `signingIdentity`.
  public var teamID: String?
  /// The SSH host or `~/.ssh/config` alias rsync uploads to. The three server keys are needed by
  /// every app that does not publish to GitHub Releases.
  public var uploadHost: String?
  /// The folder on the upload host that holds one folder per app.
  public var uploadRoot: String?
  /// The public address of `uploadRoot`.
  public var publicBaseURL: String?
  /// The Homebrew tap checkout whose `Casks/<cask>.rb` a release bumps. `~` is expanded.
  /// Default: none, and releases leave Homebrew alone.
  public var tapDir: String?
  /// An App Store Connect API key for `notarytool`, instead of each app's Keychain profile. For
  /// CI, where no Keychain profile exists. Default: none.
  public var notaryKey: NotaryKey?
  /// The Sparkle EdDSA private key as a file (`generate_keys -x` exports it), instead of the login
  /// Keychain. `~` is expanded. Default: none.
  public var sparkleKeyFile: String?
  /// The App Store Connect API key `dispatch appstore` archives, validates and uploads with. It
  /// needs the App Manager role or higher. Default: `notaryKey`.
  public var appStoreKey: NotaryKey?

  public struct NotaryKey: Codable, Equatable, Sendable {
    /// The `.p8` file. `~` is expanded.
    public var path: String
    public var keyID: String
    public var issuer: String

    public init(path: String, keyID: String, issuer: String) {
      self.path = path
      self.keyID = keyID
      self.issuer = issuer
    }
  }

  public init(
    signingIdentity: String, teamID: String? = nil, uploadHost: String? = nil,
    uploadRoot: String? = nil, publicBaseURL: String? = nil, tapDir: String? = nil, notaryKey: NotaryKey? = nil,
    sparkleKeyFile: String? = nil, appStoreKey: NotaryKey? = nil
  ) {
    self.appStoreKey = appStoreKey
    self.signingIdentity = signingIdentity
    self.teamID = teamID
    self.uploadHost = uploadHost
    self.uploadRoot = uploadRoot
    self.publicBaseURL = publicBaseURL
    self.tapDir = tapDir
    self.notaryKey = notaryKey
    self.sparkleKeyFile = sparkleKeyFile
  }

  public static let schemaURL =
    "https://raw.githubusercontent.com/tarikkavaz/Dispatch/master/schema/config.schema.json"

  static let keys: Set<String> = [
    "$schema", "signingIdentity", "teamID", "uploadHost", "uploadRoot", "publicBaseURL", "tapDir",
    "notaryKey", "sparkleKeyFile", "appStoreKey",
  ]
  static let notaryKeyKeys: Set<String> = ["path", "keyID", "issuer"]

  public static let environmentKey = "DISPATCH_CONFIG"

  public static func url(environment: [String: String], home: String = NSHomeDirectory()) -> URL {
    if let path = environment[environmentKey], !path.isEmpty {
      return URL(filePath: expandingTilde(path, home: home))
    }
    return URL(filePath: home).appending(path: ".config/dispatch/config.json")
  }

  public static func decode(_ data: Data) throws -> UserConfig {
    try StrictJSON.decode(
      data, allowed: keys, nested: ["notaryKey": notaryKeyKeys, "appStoreKey": notaryKeyKeys])
  }

  public static func load(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    home: String = NSHomeDirectory()
  ) throws -> UserConfig {
    let url = url(environment: environment, home: home)
    let path = url.path(percentEncoded: false)
    guard let data = FileManager.default.contents(atPath: path) else {
      throw ConfigError.userConfigMissing(path)
    }
    var config = try ConfigError.in(path) { try decode(data) }
    config.tapDir = config.tapDir.map { expandingTilde($0, home: home) }
    config.sparkleKeyFile = config.sparkleKeyFile.map { expandingTilde($0, home: home) }
    if let key = config.notaryKey {
      config.notaryKey?.path = expandingTilde(key.path, home: home)
    }
    if let key = config.appStoreKey {
      config.appStoreKey?.path = expandingTilde(key.path, home: home)
    }
    return config
  }

  public func encoded() throws -> Data {
    try StrictJSON.encode(self, schema: Self.schemaURL)
  }

  /// `teamID`, else the last parenthesised part of the signing identity.
  public func resolvedTeamID() throws -> String {
    if let teamID, !teamID.isEmpty { return teamID }
    guard let match = signingIdentity.firstMatch(of: /\(([A-Z0-9]+)\)\s*$/) else {
      throw ConfigError.noTeamID(signingIdentity)
    }
    return String(match.1)
  }

  static func expandingTilde(_ path: String, home: String) -> String {
    if path == "~" { return home }
    if path.hasPrefix("~/") { return home + path.dropFirst() }
    return path
  }

  /// The Developer ID Application identities in `security find-identity -v -p codesigning` output.
  public static func developerIDs(inFindIdentityOutput output: String) -> [String] {
    var seen: [String] = []
    for match in output.matches(of: /"(Developer ID Application: [^"]+)"/) {
      let name = String(match.1)
      if !seen.contains(name) { seen.append(name) }
    }
    return seen
  }
}
