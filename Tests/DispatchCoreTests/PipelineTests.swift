import Foundation
import Testing

@testable import DispatchCore

struct PipelinePartsTests {
  @Test func parsesBuildSettings() throws {
    let output = """
      Build settings for action build and target Posta:
          CURRENT_PROJECT_VERSION = 1
          MACOSX_DEPLOYMENT_TARGET = 14.0
          MARKETING_VERSION = 0.4.10
          MARKETING_VERSION_EXTRA = nope
      """
    #expect(
      try VersionInfo.parse(buildSettings: output)
        == VersionInfo(version: "0.4.10", buildNumber: "1", minimumSystemVersion: "14.0"))
    #expect(throws: PipelineError.missingBuildSetting("MARKETING_VERSION")) {
      try VersionInfo.parse(buildSettings: "    CURRENT_PROJECT_VERSION = 1")
    }
  }

  @Test func readsTheSandboxEntitlement() throws {
    func plist(_ dict: [String: Any]) throws -> Data {
      try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }
    #expect(Sandbox.isEnabled(entitlements: try plist([Sandbox.entitlement: true])))
    #expect(!Sandbox.isEnabled(entitlements: try plist([Sandbox.entitlement: false])))
    #expect(!Sandbox.isEnabled(entitlements: try plist(["com.apple.security.network.client": true])))
    #expect(!Sandbox.isEnabled(entitlements: Data()))
  }

  @Test func readsTheSandboxFromBuildSettings() throws {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-sb-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(at: tmp.appending(path: "Posta"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(
      fromPropertyList: [Sandbox.entitlement: true], format: .xml, options: 0
    ).write(to: tmp.appending(path: "Posta/Posta.entitlements"))
    let root = tmp.path(percentEncoded: false)

    // Posta: the entitlements file turns it on, ENABLE_APP_SANDBOX stays NO.
    let fromFile = "    CODE_SIGN_ENTITLEMENTS = Posta/Posta.entitlements\n    ENABLE_APP_SANDBOX = NO\n    SRCROOT = \(root)\n"
    #expect(Sandbox.isEnabled(buildSettings: fromFile, projectDirectory: URL(filePath: "/nowhere")))
    #expect(Sandbox.isEnabled(buildSettings: "    ENABLE_APP_SANDBOX = YES\n", projectDirectory: tmp))
    #expect(!Sandbox.isEnabled(buildSettings: "    ENABLE_APP_SANDBOX = NO\n", projectDirectory: tmp))
    #expect(!Sandbox.isEnabled(
      buildSettings: "    CODE_SIGN_ENTITLEMENTS = Missing.entitlements\n", projectDirectory: tmp))
  }

  @Test func findsAMissingBundleExecutable() throws {
    let tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-exe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tmp) }
    try FileManager.default.createDirectory(at: tmp.appending(path: "App"), withIntermediateDirectories: true)
    func write(_ dict: [String: Any], _ name: String) throws {
      try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        .write(to: tmp.appending(path: "App/\(name)"))
    }
    try write(["CFBundleExecutable": "$(EXECUTABLE_NAME)"], "Good.plist")
    try write(["CFBundleName": "App"], "Bad.plist")
    let root = tmp.path(percentEncoded: false)
    func settings(_ file: String, generate: String = "NO") -> String {
      "    GENERATE_INFOPLIST_FILE = \(generate)\n    INFOPLIST_FILE = App/\(file)\n    SRCROOT = \(root)\n"
    }
    let elsewhere = URL(filePath: "/nowhere")
    #expect(BundleExecutable.missingFile(buildSettings: settings("Good.plist"), projectDirectory: elsewhere) == nil)
    #expect(
      BundleExecutable.missingFile(buildSettings: settings("Bad.plist"), projectDirectory: elsewhere)?
        .lastPathComponent == "Bad.plist")
    // Xcode adds the key to a generated Info.plist.
    #expect(
      BundleExecutable.missingFile(
        buildSettings: settings("Bad.plist", generate: "YES"), projectDirectory: elsewhere) == nil)
    #expect(BundleExecutable.missingFile(buildSettings: "", projectDirectory: tmp) == nil)
  }

  @Test func checksSigningDetails() throws {
    let identity = "Developer ID Application: Test (TEAM)"
    let good = """
      CodeDirectory v=20500 size=1234 flags=0x10000(runtime) hashes=30+7 location=embedded
      Authority=Developer ID Application: Test (TEAM)
      Authority=Developer ID Certification Authority
      """
    try Signing.check(details: good, identity: identity)
    #expect(throws: PipelineError.noHardenedRuntime) {
      try Signing.check(details: good.replacingOccurrences(of: "(runtime)", with: "(none)"), identity: identity)
    }
    #expect(throws: PipelineError.wrongSigningIdentity("Other")) {
      try Signing.check(details: good, identity: "Other")
    }
  }

  @Test func findsMissingArchitectures() {
    #expect(Signing.missingArchitectures(lipoOutput: "x86_64 arm64\n").isEmpty)
    #expect(Signing.missingArchitectures(lipoOutput: "arm64\n") == ["x86_64"])
    #expect(Signing.missingArchitectures(lipoOutput: "arm64\n", required: ["arm64"]).isEmpty)
    #expect(Signing.missingArchitectures(lipoOutput: "x86_64\n", required: ["arm64"]) == ["arm64"])
  }

  @Test func requiresX86OnlyBelowMacOS27() {
    let universal = ["arm64", "x86_64"]
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "14.0") == universal)
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "26.4") == universal)
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "27.0") == ["arm64"])
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "27") == ["arm64"])
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "28.1") == ["arm64"])
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "") == universal)
    #expect(Signing.requiredArchitectures(forDeploymentTarget: "garbage") == universal)
  }

  @Test func readsMinimumSystemVersionFromBuiltApp() throws {
    let app = FileManager.default.temporaryDirectory
      .appending(path: "dispatch-test-\(UUID().uuidString)/Test.app")
    defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
    let contents = app.appending(path: "Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var plist: [String: Any] = [
      "CFBundleShortVersionString": "1.0", "CFBundleVersion": "7", "CFBundleExecutable": "Test",
    ]
    let url = contents.appending(path: "Info.plist")
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    #expect(try BundleInfo(app: app).minimumSystemVersion == nil)
    plist["LSMinimumSystemVersion"] = "27.0"
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    #expect(try BundleInfo(app: app).minimumSystemVersion == "27.0")
  }

  @Test func parsesNotaryResult() {
    let output = """
      Conducting pre-submission checks for Posta.zip and initiating connection to the Apple notary service...
      {"id":"abc-123","status":"Accepted","message":"Processing complete"}
      """
    let result = NotaryResult.parse(output)
    #expect(result?.id == "abc-123")
    #expect(result?.accepted == true)
    #expect(NotaryResult.parse(#"{"id":"x","status":"Invalid"}"#)?.accepted == false)
    #expect(NotaryResult.parse("no json") == nil)
  }

  @Test func picksTheNewestReleaseToResume() {
    let names = [
      "Posta-0.4.10-1-20261208-110000", "Posta-0.4.10-1-20261208-120000",
      "Posta-0.4.10-12-20261208-130000", "Posta-0.4.1-1-20261208-140000", ".DS_Store",
    ]
    #expect(ReleaseDirectory.newest(in: names, base: "Posta-0.4.10-1") == "Posta-0.4.10-1-20261208-120000")
    #expect(ReleaseDirectory.newest(in: names, base: "Posta-0.5.0-1") == nil)
  }

  @Test func timestampedName() {
    let date = Date(timeIntervalSince1970: 0)
    let name = ReleaseDirectory.timestamped(base: "A-1-2", date: date)
    #expect(name.wholeMatch(of: /A-1-2-\d{8}-\d{6}/) != nil)
  }

  @Test func scriptBuildGetsTheSigningIdentity() throws {
    let command = ReleasePipeline.scriptBuildCommand("sh make.sh", identity: "Developer ID Application: O'Brien (T)")
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    // Replace the build with printing the identity the script would see.
    process.arguments = ["-c", command.replacingOccurrences(of: "sh make.sh", with: "printf %s \"$SIGN_IDENTITY\"")]
    process.environment = [:]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    #expect(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      == "Developer ID Application: O'Brien (T)")
    #expect(command.hasSuffix("; sh make.sh"))
  }

  @Test func hashesFiles() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "dispatch-sha-\(UUID().uuidString)")
    try Data("abc".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try FileDigest.sha256(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }
}

/// Answers each tool with a canned result and records what ran.
final class FakeRunner: CommandRunning, @unchecked Sendable {
  var responses: [String: CommandResult] = [:]
  var missingTools: Set<String> = []
  /// Consulted first; return nil to fall back to `responses`.
  var handler: (([String]) -> CommandResult?)?
  private(set) var calls: [[String]] = []

  func run(_ tool: String, _ arguments: [String], in directory: URL?, mode: OutputMode) throws
    -> CommandResult
  {
    calls.append([tool] + arguments)
    if let result = handler?([tool] + arguments) { return result }
    let key = ([URL(filePath: tool).lastPathComponent] + arguments.prefix(1)).joined(separator: " ")
    return responses[key] ?? responses[URL(filePath: tool).lastPathComponent] ?? CommandResult(status: 0)
  }

  func isAvailable(_ tool: String) -> Bool { !missingTools.contains(tool) }
}

struct PreflightTests {
  let tmp: URL
  let config: ResolvedConfig
  let identity = UserConfig.fixture.signingIdentity

  init() throws {
    tmp = FileManager.default.temporaryDirectory.appending(path: "dispatch-\(UUID().uuidString)")
    let repo = tmp.appending(path: "repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try "## [1.2.0] - 2026-12-08\n\n- First.\n".write(
      to: repo.appending(path: "CHANGELOG.md"), atomically: true, encoding: .utf8)
    let plist: [String: Any] = [
      "CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "52", "LSMinimumSystemVersion": "14.0",
      "CFBundleExecutable": "Demo",
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: repo.appending(path: "Info.plist"))
    let tap = tmp.appending(path: "tap")
    try FileManager.default.createDirectory(at: tap, withIntermediateDirectories: true)
    let app = AppConfig(
      app: "Demo",
      build: .init(kind: .script, command: "true", appPath: "build/Demo.app", infoPlist: "Info.plist"))
    config = try ResolvedConfig(
      config: app, repoRoot: repo, environment: ["TAP_DIR": tap.path(percentEncoded: false)],
      user: .fixture)
  }

  func runner() -> FakeRunner {
    let runner = FakeRunner()
    runner.responses["security find-identity"] = CommandResult(status: 0, output: "1) ABC \"\(identity)\"\n")
    runner.responses["git -C"] = CommandResult(
      status: 0, output: config.tapDir!.resolvingSymlinksInPath().path(percentEncoded: false) + "\n")
    return runner
  }

  @Test func passesWithEverythingInPlace() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let result = try Preflight(config: config, runner: runner(), environment: ["SPARKLE_BIN": "/sparkle"])
      .run(upload: true, generateProject: false)
    #expect(result.info == VersionInfo(version: "1.2.0", buildNumber: "52", minimumSystemVersion: "14.0"))
    #expect(result.macOSSymbol == ":sonoma")
    #expect(result.sparkleBin?.path() == "/sparkle")
  }

  @Test func apiKeyAndSparkleKeyFileAreChecked() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let keyFile = tmp.appending(path: "AuthKey.p8")
    var user = UserConfig.fixture
    user.notaryKey = .init(path: keyFile.path(percentEncoded: false), keyID: "K", issuer: "I")
    user.sparkleKeyFile = tmp.appending(path: "ed-key").path(percentEncoded: false)
    let app = AppConfig(
      app: "Demo", build: .init(kind: .script, command: "true", appPath: "build/Demo.app", infoPlist: "Info.plist"))
    let resolved = try ResolvedConfig(
      config: app, repoRoot: config.repoRoot,
      environment: ["TAP_DIR": config.tapDir!.path(percentEncoded: false)], user: user)
    let env = ["SPARKLE_BIN": "/sparkle"]

    #expect(throws: PipelineError.notFound(keyFile.path(percentEncoded: false))) {
      try Preflight(config: resolved, runner: runner(), environment: env).run(upload: true, generateProject: false)
    }
    try Data("k".utf8).write(to: keyFile)
    #expect(throws: PipelineError.notFound(user.sparkleKeyFile!)) {
      try Preflight(config: resolved, runner: runner(), environment: env).run(upload: true, generateProject: false)
    }
    try Data("e".utf8).write(to: URL(filePath: user.sparkleKeyFile!))
    let fake = runner()
    _ = try Preflight(config: resolved, runner: fake, environment: env).run(upload: true, generateProject: false)
    let history = try #require(fake.calls.first { $0.contains("history") })
    #expect(history.contains("--key") && history.contains("K") && !history.contains("--keychain-profile"))
    #expect(!fake.calls.contains { $0.first?.hasSuffix("generate_keys") == true })

    let rejected = runner()
    rejected.responses["xcrun notarytool"] = CommandResult(status: 1)
    #expect(throws: PipelineError.notaryKeyInvalid("K")) {
      try Preflight(config: resolved, runner: rejected, environment: env).run(upload: true, generateProject: false)
    }
  }

  @Test func xcodebuildSignsInWithTheAPIKey() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let app = AppConfig(app: "Demo", build: .init(kind: .xcodeproj))
    let profile = try ResolvedConfig(config: app, repoRoot: config.repoRoot, user: .fixture)
    #expect(ReleasePipeline(config: profile, runner: FakeRunner()).provisioningArguments == ["-allowProvisioningUpdates"])
    var user = UserConfig.fixture
    user.notaryKey = .init(path: "/k.p8", keyID: "K", issuer: "I")
    let key = try ResolvedConfig(config: app, repoRoot: config.repoRoot, user: user)
    #expect(ReleasePipeline(config: key, runner: FakeRunner()).provisioningArguments == [
      "-allowProvisioningUpdates", "-authenticationKeyPath", "/k.p8", "-authenticationKeyID", "K",
      "-authenticationKeyIssuerID", "I",
    ])
  }

  @Test func withoutSparkleNoToolsOrKeyAreNeeded() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let app = AppConfig(
      app: "Demo", build: .init(kind: .script, command: "true", appPath: "build/Demo.app", infoPlist: "Info.plist"),
      sparkle: false)
    let resolved = try ResolvedConfig(
      config: app, repoRoot: config.repoRoot,
      environment: ["TAP_DIR": config.tapDir!.path(percentEncoded: false)], user: .fixture)
    #expect(resolved.appcastURL == nil)
    let fake = runner()
    fake.missingTools = ["/nowhere/sign_update"]
    let result = try Preflight(config: resolved, runner: fake, environment: ["SPARKLE_BIN": "/nowhere"])
      .run(upload: true, generateProject: false)
    #expect(result.sparkleBin == nil)
    #expect(!fake.calls.contains { $0.first?.hasSuffix("generate_keys") == true })
  }

  @Test func reportsEachMissingPrerequisite() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let env = ["SPARKLE_BIN": "/sparkle"]

    let noRsync = runner()
    noRsync.missingTools = ["rsync"]
    #expect(throws: PipelineError.toolMissing("rsync")) {
      try Preflight(config: config, runner: noRsync, environment: env).run(upload: true, generateProject: false)
    }

    let noIdentity = runner()
    noIdentity.responses["security find-identity"] = CommandResult(status: 0, output: "0 valid identities found\n")
    #expect(throws: PipelineError.identityMissing(identity)) {
      try Preflight(config: config, runner: noIdentity, environment: env).run(upload: true, generateProject: false)
    }

    let noProfile = runner()
    noProfile.responses["xcrun notarytool"] = CommandResult(status: 1)
    #expect(throws: PipelineError.notaryProfileInvalid("Demo-notary")) {
      try Preflight(config: config, runner: noProfile, environment: env).run(upload: true, generateProject: false)
    }

    let noKey = runner()
    noKey.responses["generate_keys -p"] = CommandResult(status: 1)
    #expect(throws: PipelineError.sparkleKeyMissing) {
      try Preflight(config: config, runner: noKey, environment: env).run(upload: true, generateProject: false)
    }

    let nestedTap = runner()
    nestedTap.responses["git -C"] = CommandResult(status: 0, output: "/somewhere/else\n")
    #expect(throws: PipelineError.self) {
      try Preflight(config: config, runner: nestedTap, environment: env).run(upload: true, generateProject: false)
    }
  }

  @Test func tapUnderPrivateTmpIsAccepted() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let fake = runner()
    // git prints the /private form of a path that resolvingSymlinksInPath shortens.
    let resolved = config.tapDir!.resolvingSymlinksInPath().path(percentEncoded: false)
    let gitForm = resolved.hasPrefix("/private") ? resolved : "/private" + resolved
    fake.responses["git -C"] = CommandResult(status: 0, output: gitForm + "\n")
    if FileManager.default.fileExists(atPath: gitForm) {
      try Preflight(config: config, runner: fake, environment: [:]).checkTap()
    }
  }

  @Test func scriptBuildChecksTheSandboxAfterTheBuild() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let result = try Preflight(config: config, runner: runner(), environment: ["SPARKLE_BIN": "/sparkle"])
      .run(upload: true, generateProject: false)
    #expect(result.sandbox == .afterBuild)
  }

  @Test func scriptBuildWithoutExecutableFails() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    let plist: [String: Any] = [
      "CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "52", "LSMinimumSystemVersion": "14.0",
    ]
    let url = config.infoPlistPath!
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    #expect(throws: PipelineError.noBundleExecutable(url.path(percentEncoded: false))) {
      try Preflight(config: config, runner: runner(), environment: ["SPARKLE_BIN": "/sparkle"])
        .run(upload: true, generateProject: false)
    }
  }

  @Test func noTapSkipsTheTapCheck() throws {
    defer { try? FileManager.default.removeItem(at: tmp) }
    var noTap = UserConfig.fixture
    noTap.tapDir = nil
    let resolved = try ResolvedConfig(
      config: AppConfig(
        app: "Demo",
        build: .init(kind: .script, command: "true", appPath: "build/Demo.app", infoPlist: "Info.plist")),
      repoRoot: config.repoRoot, user: noTap)
    #expect(resolved.tapDir == nil && resolved.caskPath == nil)
    let fake = runner()
    fake.responses["git -C"] = CommandResult(status: 1)
    _ = try Preflight(config: resolved, runner: fake, environment: ["SPARKLE_BIN": "/sparkle"])
      .run(upload: true, generateProject: false)
    #expect(!fake.calls.contains { $0.first == "git" })
  }

  @Test func sparkleBinForScriptBuildsIsSwiftPMArtifacts() {
    let bin = Preflight.sparkleBin(config: config, environment: [:])
    #expect(bin?.path().hasSuffix("repo/.build/artifacts/sparkle/Sparkle/bin") == true)
  }
}
