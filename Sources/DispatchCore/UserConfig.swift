import Foundation

/// The values every app of one developer shares: signing identity, upload server and Homebrew tap.
/// They live in `~/.config/dispatch/config.json` (or `$DISPATCH_CONFIG`), never in an app
/// repository. `dispatch setup` writes the file; `config.example.json` shows every key.
public struct UserConfig: Codable, Equatable, Sendable {
  /// `Developer ID Application: Name (TEAMID)`, as `security find-identity` lists it.
  public var signingIdentity: String
  /// Default: the team ID in parentheses at the end of `signingIdentity`.
  public var teamID: String?
  /// The SSH host or `~/.ssh/config` alias rsync uploads to.
  public var uploadHost: String
  /// The folder on the upload host that holds one folder per app.
  public var uploadRoot: String
  /// The public address of `uploadRoot`.
  public var publicBaseURL: String
  /// The Homebrew tap checkout whose `Casks/<cask>.rb` a release bumps. `~` is expanded.
  /// Default: none, and releases leave Homebrew alone.
  public var tapDir: String?

  public init(
    signingIdentity: String, teamID: String? = nil, uploadHost: String, uploadRoot: String,
    publicBaseURL: String, tapDir: String? = nil
  ) {
    self.signingIdentity = signingIdentity
    self.teamID = teamID
    self.uploadHost = uploadHost
    self.uploadRoot = uploadRoot
    self.publicBaseURL = publicBaseURL
    self.tapDir = tapDir
  }

  public static let schemaURL =
    "https://raw.githubusercontent.com/tarikkavaz/Dispatch/master/schema/config.schema.json"

  static let keys: Set<String> = [
    "$schema", "signingIdentity", "teamID", "uploadHost", "uploadRoot", "publicBaseURL", "tapDir",
  ]

  public static let environmentKey = "DISPATCH_CONFIG"

  public static func url(environment: [String: String], home: String = NSHomeDirectory()) -> URL {
    if let path = environment[environmentKey], !path.isEmpty {
      return URL(filePath: expandingTilde(path, home: home))
    }
    return URL(filePath: home).appending(path: ".config/dispatch/config.json")
  }

  public static func decode(_ data: Data) throws -> UserConfig {
    try StrictJSON.decode(data, allowed: keys)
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
