import Foundation
import Testing

@testable import DispatchCore

struct ConfigTests {
  let root = URL(filePath: "/repos/Posta", directoryHint: .isDirectory)
  let user = UserConfig.fixture

  func decode(_ json: String) throws -> AppConfig {
    try AppConfig.decode(Data(json.utf8))
  }

  @Test func minimalConfigMatchesPostaReleaseScript() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, user: user)

    #expect(resolved.projectPath?.path() == "/repos/Posta/Posta.xcodeproj")
    #expect(resolved.scheme == "Posta")
    #expect(resolved.exportOptionsPath?.path() == "/repos/Posta/scripts/ExportOptions.plist")
    #expect(resolved.notaryProfile == "Posta-notary")
    #expect(resolved.teamID == "ABCDE12345")
    #expect(resolved.signingIdentity == "Developer ID Application: Jane Appleseed (ABCDE12345)")
    #expect(resolved.uploadTarget == "example.com:casks/posta/")
    #expect(resolved.feedURL == "https://casks.example.com/posta/latest.json")
    #expect(resolved.appcastURL == "https://casks.example.com/posta/appcast.xml")
    #expect(resolved.downloadURLPrefix == "https://casks.example.com/posta/")
    #expect(resolved.latestZipName == "Posta-latest.zip")
    #expect(resolved.caskPath?.path() == "/Users/test/homebrew-tap/Casks/posta.rb")
    #expect(resolved.makeDMG)
    #expect(resolved.requireSandbox)
  }

  @Test func sandboxCanBeTurnedOff() throws {
    let config = try decode(#"{"app": "Harbor", "build": {"kind": "xcodegen"}, "sandbox": false}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, user: user)
    #expect(!resolved.requireSandbox)
  }

  @Test func environmentOverridesConfig() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}, "notaryProfile": "X"}"#)
    let env = ["NOTARY_PROFILE": "Other-notary", "UPLOAD_TARGET": "host:dir/", "TAP_DIR": "../tap"]
    let resolved = try ResolvedConfig(config: config, repoRoot: root, environment: env, user: user)

    #expect(resolved.notaryProfile == "Other-notary")
    #expect(resolved.uploadTarget == "host:dir/")
    #expect(resolved.tapDir?.path() == "/repos/tap")
  }

  @Test func latestJSONCanBeTurnedOff() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}, "latestJSON": false}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, user: user)
    #expect(resolved.feedURL == nil)
  }

  @Test func scriptBuildNeedsCommandAppAndPlist() throws {
    let config = try decode(#"{"app": "VirtualRemote", "build": {"kind": "script", "command": "sh scripts/make-app.sh"}}"#)
    #expect(throws: ConfigError.scriptBuildNeeds("appPath")) {
      try ResolvedConfig(config: config, repoRoot: root, user: user)
    }
  }

  @Test func unknownKeyIsRejected() {
    #expect(throws: ConfigError.unknownKey("build.shceme")) {
      try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj", "shceme": "Posta"}}"#)
    }
  }

  @Test func schemaKeyIsAllowedAndWrittenByInit() throws {
    let config = try decode(#"{"$schema": "x", "app": "Posta", "build": {"kind": "xcodeproj"}}"#)
    let text = String(decoding: try Initializer.encode(config), as: UTF8.self)
    #expect(text.contains(#""$schema" : "\#(AppConfig.schemaURL)""#))
    #expect(try decode(text) == config)
  }

  @Test func missingKindIsReported() {
    #expect(throws: ConfigError.missingKey("build.kind")) {
      try decode(#"{"app": "Posta", "build": {}}"#)
    }
  }
}

struct NotaryAuthTests {
  let config = try! AppConfig.decode(Data(#"{"app": "Posta", "build": {"kind": "xcodeproj"}}"#.utf8))
  let root = URL(filePath: "/repos/Posta", directoryHint: .isDirectory)

  @Test func profileByDefaultAPIKeyWhenConfigured() throws {
    #expect(try ResolvedConfig(config: config, repoRoot: root, user: .fixture).notaryAuth == .profile("Posta-notary"))

    var user = UserConfig.fixture
    user.notaryKey = .init(path: "/keys/AuthKey_ABC.p8", keyID: "ABC", issuer: "iss")
    let fromConfig = try ResolvedConfig(config: config, repoRoot: root, user: user)
    #expect(fromConfig.notaryAuth == .apiKey(path: "/keys/AuthKey_ABC.p8", keyID: "ABC", issuer: "iss"))
    #expect(fromConfig.notaryAuth.arguments == ["--key", "/keys/AuthKey_ABC.p8", "--key-id", "ABC", "--issuer", "iss"])

    let env = ["NOTARY_KEY": "/ci/key.p8", "NOTARY_KEY_ID": "XYZ", "NOTARY_ISSUER": "ci", "SPARKLE_KEY_FILE": "/ci/ed"]
    let fromEnv = try ResolvedConfig(config: config, repoRoot: root, environment: env, user: user)
    #expect(fromEnv.notaryAuth == .apiKey(path: "/ci/key.p8", keyID: "XYZ", issuer: "ci"))
    #expect(fromEnv.sparkleKeyFile?.path() == "/ci/ed")
  }

  @Test func userConfigReadsTheKeysAndExpandsPaths() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "dispatch-key-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    try """
      {"signingIdentity": "Developer ID Application: Jane Appleseed (ABCDE12345)", "uploadHost": "h",
       "uploadRoot": "r", "publicBaseURL": "https://x", "sparkleKeyFile": "~/keys/ed",
       "notaryKey": {"path": "~/keys/AuthKey.p8", "keyID": "K", "issuer": "I"}}
      """.write(to: url, atomically: true, encoding: .utf8)
    let user = try UserConfig.load(
      environment: [UserConfig.environmentKey: url.path(percentEncoded: false)], home: "/Users/jane")
    #expect(user.notaryKey == .init(path: "/Users/jane/keys/AuthKey.p8", keyID: "K", issuer: "I"))
    #expect(user.sparkleKeyFile == "/Users/jane/keys/ed")

    try #"{"signingIdentity": "x (T)", "uploadHost": "h", "uploadRoot": "r", "publicBaseURL": "u", "notaryKey": {"path": "p", "keyId": "K", "issuer": "I"}}"#
      .write(to: url, atomically: true, encoding: .utf8)
    #expect(throws: ConfigError.inFile(url.path(percentEncoded: false), .unknownKey("notaryKey.keyId"))) {
      try UserConfig.load(environment: [UserConfig.environmentKey: url.path(percentEncoded: false)])
    }
  }
}

struct UserConfigTests {
  let config = try! AppConfig.decode(Data(#"{"app": "Posta", "build": {"kind": "xcodeproj"}}"#.utf8))
  let root = URL(filePath: "/repos/Posta", directoryHint: .isDirectory)

  func temporaryFile(_ json: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "dispatch-user-\(UUID().uuidString).json")
    try json.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  @Test func loadsFromDispatchConfigAndExpandsTheTap() throws {
    let url = try temporaryFile("""
      {"signingIdentity": "Developer ID Application: Jane Appleseed (ABCDE12345)",
       "uploadHost": "example.com", "uploadRoot": "casks/", "publicBaseURL": "https://casks.example.com/",
       "tapDir": "~/homebrew-tap"}
      """)
    defer { try? FileManager.default.removeItem(at: url) }
    let user = try UserConfig.load(
      environment: [UserConfig.environmentKey: url.path(percentEncoded: false)], home: "/Users/jane")
    #expect(user.tapDir == "/Users/jane/homebrew-tap")

    let resolved = try ResolvedConfig(config: config, repoRoot: root, user: user)
    #expect(resolved.uploadTarget == "example.com:casks/posta/")
    #expect(resolved.appcastURL == "https://casks.example.com/posta/appcast.xml")
  }

  @Test func defaultPathIsInDotConfig() {
    #expect(UserConfig.url(environment: [:], home: "/Users/jane").path()
      == "/Users/jane/.config/dispatch/config.json")
  }

  @Test func missingFilePointsToSetup() {
    let path = "/nonexistent/dispatch-\(UUID().uuidString).json"
    #expect(throws: ConfigError.userConfigMissing(path)) {
      try UserConfig.load(environment: [UserConfig.environmentKey: path])
    }
  }

  @Test func unknownKeyNamesTheFile() throws {
    let url = try temporaryFile(#"{"signingIdentity": "x (T)", "uploadHost": "h", "uploadRoot": "r", "publicBaseURL": "u", "tapdir": "t"}"#)
    defer { try? FileManager.default.removeItem(at: url) }
    let path = url.path(percentEncoded: false)
    #expect(throws: ConfigError.inFile(path, .unknownKey("tapdir"))) {
      try UserConfig.load(environment: [UserConfig.environmentKey: path])
    }
  }

  @Test func teamIDComesFromTheIdentity() throws {
    #expect(try UserConfig.fixture.resolvedTeamID() == "ABCDE12345")
    var explicit = UserConfig.fixture
    explicit.teamID = "OTHER12345"
    #expect(try explicit.resolvedTeamID() == "OTHER12345")
    var bare = UserConfig.fixture
    bare.signingIdentity = "Developer ID Application: Jane Appleseed"
    #expect(throws: ConfigError.noTeamID(bare.signingIdentity)) { try bare.resolvedTeamID() }
  }

  @Test func encodesWithoutEmptyKeys() throws {
    var noTap = UserConfig.fixture
    noTap.tapDir = nil
    let text = String(decoding: try noTap.encoded(), as: UTF8.self)
    #expect(!text.contains("tapDir") && !text.contains("teamID"))
    #expect(try UserConfig.decode(noTap.encoded()) == noTap)
  }

  @Test func findsDeveloperIDIdentities() {
    let output = """
        1) AAAA "Apple Development: Jane Appleseed (XYZ)"
        2) BBBB "Developer ID Application: Jane Appleseed (ABCDE12345)"
        3) CCCC "Developer ID Application: Jane Appleseed (ABCDE12345)"
           3 valid identities found
      """
    #expect(UserConfig.developerIDs(inFindIdentityOutput: output)
      == ["Developer ID Application: Jane Appleseed (ABCDE12345)"])
  }
}
