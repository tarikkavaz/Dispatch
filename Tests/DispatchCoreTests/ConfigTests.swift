import Foundation
import Testing

@testable import DispatchCore

struct ConfigTests {
  let root = URL(filePath: "/repos/Posta", directoryHint: .isDirectory)
  let defaults = Defaults.standard(home: "/Users/test")

  func decode(_ json: String) throws -> AppConfig {
    try AppConfig.decode(Data(json.utf8))
  }

  @Test func minimalConfigMatchesPostaReleaseScript() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, defaults: defaults)

    #expect(resolved.projectPath?.path() == "/repos/Posta/Posta.xcodeproj")
    #expect(resolved.scheme == "Posta")
    #expect(resolved.exportOptionsPath?.path() == "/repos/Posta/scripts/ExportOptions.plist")
    #expect(resolved.notaryProfile == "Posta-notary")
    #expect(resolved.uploadTarget == "example.com:casks/posta/")
    #expect(resolved.feedURL == "https://casks.example.com/posta/latest.json")
    #expect(resolved.appcastURL == "https://casks.example.com/posta/appcast.xml")
    #expect(resolved.downloadURLPrefix == "https://casks.example.com/posta/")
    #expect(resolved.latestZipName == "Posta-latest.zip")
    #expect(resolved.caskPath.path() == "/Users/test/homebrew-tap/Casks/posta.rb")
    #expect(resolved.makeDMG)
    #expect(resolved.requireSandbox)
  }

  @Test func sandboxCanBeTurnedOff() throws {
    let config = try decode(#"{"app": "Harbor", "build": {"kind": "xcodegen"}, "sandbox": false}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, defaults: defaults)
    #expect(!resolved.requireSandbox)
  }

  @Test func environmentOverridesConfig() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}, "notaryProfile": "X"}"#)
    let env = ["NOTARY_PROFILE": "Other-notary", "UPLOAD_TARGET": "host:dir/", "TAP_DIR": "../tap"]
    let resolved = try ResolvedConfig(config: config, repoRoot: root, environment: env, defaults: defaults)

    #expect(resolved.notaryProfile == "Other-notary")
    #expect(resolved.uploadTarget == "host:dir/")
    #expect(resolved.tapDir.path() == "/repos/tap")
  }

  @Test func latestJSONCanBeTurnedOff() throws {
    let config = try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj"}, "latestJSON": false}"#)
    let resolved = try ResolvedConfig(config: config, repoRoot: root, defaults: defaults)
    #expect(resolved.feedURL == nil)
  }

  @Test func scriptBuildNeedsCommandAppAndPlist() throws {
    let config = try decode(#"{"app": "VirtualRemote", "build": {"kind": "script", "command": "sh scripts/make-app.sh"}}"#)
    #expect(throws: ConfigError.scriptBuildNeeds("appPath")) {
      try ResolvedConfig(config: config, repoRoot: root, defaults: defaults)
    }
  }

  @Test func unknownKeyIsRejected() {
    #expect(throws: ConfigError.unknownKey("build.shceme")) {
      try decode(#"{"app": "Posta", "build": {"kind": "xcodeproj", "shceme": "Posta"}}"#)
    }
  }

  @Test func missingKindIsReported() {
    #expect(throws: ConfigError.missingKey("build.kind")) {
      try decode(#"{"app": "Posta", "build": {}}"#)
    }
  }
}
