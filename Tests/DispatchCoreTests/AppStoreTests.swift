import Foundation
import Testing

@testable import DispatchCore

struct AppStoreTests {
  let root = URL(filePath: "/repos/Subspace", directoryHint: .isDirectory)

  func resolve(_ json: String, user: UserConfig = .fixture) throws -> ResolvedConfig {
    try ResolvedConfig(config: try AppConfig.decode(Data(json.utf8)), repoRoot: root, user: user)
  }

  @Test func storeSettingsGetDefaultCertificates() throws {
    let config = try resolve(
      #"{"app": "Subspace", "build": {"kind": "xcodegen"}, "appStore": {"scheme": "Subspace App Store", "profile": "Subspace Mac App Store"}}"#)
    #expect(
      config.appStore
        == ResolvedConfig.AppStoreSettings(
          scheme: "Subspace App Store", profile: "Subspace Mac App Store",
          signingCertificate: "Apple Distribution",
          installerCertificate: "3rd Party Mac Developer Installer"))
    #expect(config.appStoreRoot.path() == "/repos/Subspace/build/appstore")
  }

  @Test func noStoreBlockMeansNoStoreSettings() throws {
    #expect(try resolve(#"{"app": "Subspace", "build": {"kind": "xcodegen"}}"#).appStore == nil)
  }

  @Test func unknownStoreKeyIsRejected() {
    #expect(throws: ConfigError.unknownKey("appStore.profiles")) {
      try AppConfig.decode(Data(#"{"app": "A", "build": {"kind": "xcodegen"}, "appStore": {"scheme": "S", "profiles": "P"}}"#.utf8))
    }
  }

  @Test func storeNeedsAnXcodeBuild() {
    #expect(throws: ConfigError.appStoreNeedsXcodeBuild) {
      try resolve(
        #"{"app": "A", "build": {"kind": "script", "command": "make", "appPath": "A.app", "infoPlist": "Info.plist"}, "appStore": {"scheme": "S", "profile": "P"}}"#)
    }
  }

  @Test func storeKeyFallsBackToTheNotaryKey() throws {
    let json = #"{"app": "Subspace", "build": {"kind": "xcodegen"}}"#
    let notary = UserConfig.NotaryKey(path: "/keys/N.p8", keyID: "N", issuer: "I")
    let store = UserConfig.NotaryKey(path: "/keys/S.p8", keyID: "S", issuer: "I")
    var user = UserConfig.fixture
    #expect(try resolve(json, user: user).appStoreKey == nil)
    user.notaryKey = notary
    #expect(try resolve(json, user: user).appStoreKey == notary)
    user.appStoreKey = store
    #expect(try resolve(json, user: user).appStoreKey == store)
  }

  @Test func userConfigReadsTheStoreKeyAndExpandsItsPath() throws {
    let json = #"{"signingIdentity": "Developer ID Application: J (T)", "appStoreKey": {"path": "~/k/AuthKey_S.p8", "keyID": "S", "issuer": "I"}}"#
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-ask-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try Data(json.utf8).write(to: tmp)
    let user = try UserConfig.load(environment: [UserConfig.environmentKey: tmp.path()], home: "/Users/j")
    #expect(user.appStoreKey == UserConfig.NotaryKey(path: "/Users/j/k/AuthKey_S.p8", keyID: "S", issuer: "I"))
  }

  @Test func exportOptionsSignManuallyWithTheProfile() throws {
    let store = ResolvedConfig.AppStoreSettings(
      scheme: "S", profile: "Subspace Mac App Store", signingCertificate: "Apple Distribution",
      installerCertificate: "3rd Party Mac Developer Installer")
    let data = try AppStorePipeline.exportOptions(
      teamID: "ABCDE12345", bundleID: "com.example.subspace", store: store)
    let plist = try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(plist["method"] as? String == "app-store-connect")
    #expect(plist["destination"] as? String == "export")
    #expect(plist["signingStyle"] as? String == "manual")
    #expect(plist["teamID"] as? String == "ABCDE12345")
    #expect(plist["signingCertificate"] as? String == "Apple Distribution")
    #expect(plist["installerSigningCertificate"] as? String == "3rd Party Mac Developer Installer")
    #expect(
      plist["provisioningProfiles"] as? [String: String]
        == ["com.example.subspace": "Subspace Mac App Store"])
  }

  @Test func extensionProfilesAreReadAndExported() throws {
    let config = try resolve(
      #"{"app": "Cue", "build": {"kind": "xcodegen"}, "appStore": {"scheme": "Cue App Store", "profile": "Cue Mac App Store", "extensionProfiles": {"com.example.cue.widgets": "Cue Widgets Mac App Store", "com.example.cue": "Wrong"}}}"#)
    let store = try #require(config.appStore)
    let data = try AppStorePipeline.exportOptions(
      teamID: "ABCDE12345", bundleID: "com.example.cue", store: store)
    let plist = try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    // The app's own profile wins over an extension entry with its bundle ID.
    #expect(
      plist["provisioningProfiles"] as? [String: String]
        == [
          "com.example.cue": "Cue Mac App Store",
          "com.example.cue.widgets": "Cue Widgets Mac App Store",
        ])
  }

  @Test func findsIdentitiesByNamePrefix() {
    let output = """
        1) 0123 "Developer ID Application: Jane Appleseed (ABCDE12345)"
        2) 4567 "Apple Distribution: Jane Appleseed (ABCDE12345)"
         2 valid identities found
      """
    #expect(AppStorePipeline.hasIdentity(named: "Apple Distribution", in: output))
    #expect(AppStorePipeline.hasIdentity(named: "Apple Distribution: Jane Appleseed (ABCDE12345)", in: output))
    #expect(!AppStorePipeline.hasIdentity(named: "3rd Party Mac Developer Installer", in: output))
    #expect(!AppStorePipeline.hasIdentity(named: "Apple", in: output))
  }

  @Test func findsSparkleLeftoversInTheStoreApp() throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "dispatch-as-\(UUID().uuidString)/A.app")
    defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
    let contents = app.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    func writePlist(_ dict: [String: Any]) throws {
      try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
    }

    try writePlist(["CFBundleIdentifier": "com.example.a"])
    #expect(AppStorePipeline.updaterLeftovers(in: app).isEmpty)

    try writePlist(["CFBundleIdentifier": "com.example.a", "SUFeedURL": "https://x", "SUPublicEDKey": "k"])
    try FileManager.default.createDirectory(
      at: contents.appending(path: "Frameworks/Sparkle.framework"), withIntermediateDirectories: true)
    #expect(
      AppStorePipeline.updaterLeftovers(in: app)
        == ["Contents/Frameworks/Sparkle.framework", "Info.plist key SUFeedURL", "Info.plist key SUPublicEDKey"])
    #expect(try AppStorePipeline.bundleID(of: app) == "com.example.a")
  }

  @Test func listsTemporaryExceptions() throws {
    let entitlements = try PropertyListSerialization.data(
      fromPropertyList: [
        Sandbox.entitlement: true,
        "com.apple.security.temporary-exception.mach-lookup.global-name": ["x-spks"],
      ], format: .xml, options: 0)
    #expect(
      AppStorePipeline.temporaryExceptions(entitlements: entitlements)
        == ["com.apple.security.temporary-exception.mach-lookup.global-name"])
    #expect(AppStorePipeline.temporaryExceptions(entitlements: Data()).isEmpty)
  }
}
