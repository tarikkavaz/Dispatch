import CryptoKit
import Foundation

/// Version numbers of the release, read before the build.
public struct VersionInfo: Equatable, Sendable {
  /// `MARKETING_VERSION` / `CFBundleShortVersionString`.
  public var version: String
  /// `CURRENT_PROJECT_VERSION` / `CFBundleVersion` as set in the project.
  public var buildNumber: String
  /// `MACOSX_DEPLOYMENT_TARGET` / `LSMinimumSystemVersion`.
  public var minimumSystemVersion: String

  public init(version: String, buildNumber: String, minimumSystemVersion: String) {
    self.version = version
    self.buildNumber = buildNumber
    self.minimumSystemVersion = minimumSystemVersion
  }

  /// Parses `xcodebuild -showBuildSettings`, taking the first value of each key.
  public static func parse(buildSettings output: String) throws -> VersionInfo {
    func value(_ key: String) -> String? { BuildSettings.value(key, in: output) }
    guard let version = value("MARKETING_VERSION"), !version.isEmpty else {
      throw PipelineError.missingBuildSetting("MARKETING_VERSION")
    }
    guard let build = value("CURRENT_PROJECT_VERSION"), !build.isEmpty else {
      throw PipelineError.missingBuildSetting("CURRENT_PROJECT_VERSION")
    }
    guard let target = value("MACOSX_DEPLOYMENT_TARGET"), !target.isEmpty else {
      throw PipelineError.missingBuildSetting("MACOSX_DEPLOYMENT_TARGET")
    }
    return VersionInfo(version: version, buildNumber: build, minimumSystemVersion: target)
  }

  /// Reads the version keys of an `Info.plist` (the `script` build style).
  public static func read(infoPlist url: URL) throws -> VersionInfo {
    let plist = try BundleInfo.dictionary(at: url)
    func value(_ key: String) throws -> String {
      guard let v = plist[key] as? String, !v.isEmpty else {
        throw PipelineError.missingPlistKey(key, url.path(percentEncoded: false))
      }
      return v
    }
    return VersionInfo(
      version: try value("CFBundleShortVersionString"), buildNumber: try value("CFBundleVersion"),
      minimumSystemVersion: try value("LSMinimumSystemVersion"))
  }
}

public enum BuildSettings {
  /// The first value of `key` in `xcodebuild -showBuildSettings` output.
  public static func value(_ key: String, in output: String) -> String? {
    for line in output.split(whereSeparator: \.isNewline) {
      let trimmed = line.drop(while: \.isWhitespace)
      if trimmed.hasPrefix(key + " = ") {
        return String(trimmed.dropFirst(key.count + 3)).trimmingCharacters(in: .whitespaces)
      }
    }
    return nil
  }
}

/// The App Sandbox entitlement, read from the build settings before a build and from the signed
/// app after it.
public enum Sandbox {
  public static let entitlement = "com.apple.security.app-sandbox"

  /// Whether an entitlements property list (XML or binary) turns the App Sandbox on.
  public static func isEnabled(entitlements data: Data) -> Bool {
    guard
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return false }
    return plist[entitlement] as? Bool == true
  }

  /// Before a build: `ENABLE_APP_SANDBOX = YES`, or the `CODE_SIGN_ENTITLEMENTS` file (relative to
  /// `SRCROOT`, else to `projectDirectory`) sets the entitlement. Posta sets it in the file and
  /// leaves `ENABLE_APP_SANDBOX` at `NO`.
  public static func isEnabled(buildSettings output: String, projectDirectory: URL) -> Bool {
    if BuildSettings.value("ENABLE_APP_SANDBOX", in: output) == "YES" { return true }
    guard let file = BuildSettings.value("CODE_SIGN_ENTITLEMENTS", in: output), !file.isEmpty
    else { return false }
    let root =
      BuildSettings.value("SRCROOT", in: output).map { URL(filePath: $0) } ?? projectDirectory
    let url = file.hasPrefix("/") ? URL(filePath: file) : root.appending(path: file)
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
      return false
    }
    return isEnabled(entitlements: data)
  }
}

/// `CFBundleExecutable` in the app's source Info.plist. macOS runs an app without it (it falls
/// back to the bundle name), but the release reads it after the export and stops there.
public enum BundleExecutable {
  /// Whether the property list at `url` lacks a non-empty `CFBundleExecutable`. An unreadable file
  /// is not reported here; the build reports it.
  public static func isMissing(in url: URL) -> Bool {
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return false }
    return (plist["CFBundleExecutable"] as? String)?.isEmpty ?? true
  }

  /// The hand-written Info.plist named by `INFOPLIST_FILE` (relative to `SRCROOT`, else to
  /// `projectDirectory`) when it lacks the key. Nil when Xcode generates the Info.plist
  /// (`GENERATE_INFOPLIST_FILE = YES`, which adds the key) or there is none.
  public static func missingFile(buildSettings output: String, projectDirectory: URL) -> URL? {
    if BuildSettings.value("GENERATE_INFOPLIST_FILE", in: output) == "YES" { return nil }
    guard let file = BuildSettings.value("INFOPLIST_FILE", in: output), !file.isEmpty else {
      return nil
    }
    let root =
      BuildSettings.value("SRCROOT", in: output).map { URL(filePath: $0) } ?? projectDirectory
    let url = file.hasPrefix("/") ? URL(filePath: file) : root.appending(path: file)
    return isMissing(in: url) ? url : nil
  }
}

/// The keys Dispatch needs from a built app's `Contents/Info.plist`.
public struct BundleInfo: Equatable, Sendable {
  public var shortVersion: String
  public var bundleVersion: String
  public var executable: String
  /// `LSMinimumSystemVersion`, which Xcode fills from `MACOSX_DEPLOYMENT_TARGET`.
  public var minimumSystemVersion: String?

  public init(
    shortVersion: String, bundleVersion: String, executable: String,
    minimumSystemVersion: String? = nil
  ) {
    self.shortVersion = shortVersion
    self.bundleVersion = bundleVersion
    self.executable = executable
    self.minimumSystemVersion = minimumSystemVersion
  }

  public init(app: URL) throws {
    let url = app.appending(path: "Contents/Info.plist")
    let plist = try Self.dictionary(at: url)
    func value(_ key: String) throws -> String {
      guard let v = plist[key] as? String, !v.isEmpty else {
        throw PipelineError.missingPlistKey(key, url.path(percentEncoded: false))
      }
      return v
    }
    shortVersion = try value("CFBundleShortVersionString")
    bundleVersion = try value("CFBundleVersion")
    executable = try value("CFBundleExecutable")
    minimumSystemVersion = (plist["LSMinimumSystemVersion"] as? String).flatMap {
      $0.isEmpty ? nil : $0
    }
  }

  static func dictionary(at url: URL) throws -> [String: Any] {
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)),
      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { throw PipelineError.notFound(url.path(percentEncoded: false)) }
    return plist
  }
}

public enum Signing {
  /// Checks `codesign -dv --verbose=4` output for the expected authority and the hardened runtime.
  public static func check(details: String, identity: String) throws {
    guard details.contains("Authority=\(identity)") else {
      throw PipelineError.wrongSigningIdentity(identity)
    }
    guard details.contains(/flags=.*\(runtime\)/) else { throw PipelineError.noHardenedRuntime }
  }

  /// The architectures a release must contain for a deployment target. macOS 27 and later run
  /// only on Apple silicon, so their builds are arm64-only; older targets must be universal.
  /// An unparsable target falls back to universal, the stricter check.
  public static func requiredArchitectures(forDeploymentTarget target: String) -> [String] {
    let major = target.split(separator: ".").first.flatMap { Int($0) }
    guard let major, major >= 27 else { return ["arm64", "x86_64"] }
    return ["arm64"]
  }

  /// The architectures from `required` that `lipo -archs` output lacks.
  public static func missingArchitectures(
    lipoOutput: String, required: [String] = ["arm64", "x86_64"]
  ) -> [String] {
    let present = Set(lipoOutput.split(whereSeparator: \.isWhitespace).map(String.init))
    return required.filter { !present.contains($0) }
  }
}

/// The JSON `notarytool submit --wait --output-format json` prints.
public struct NotaryResult: Decodable, Equatable, Sendable {
  public var id: String?
  public var status: String?
  public var message: String?

  public var accepted: Bool { status == "Accepted" }

  public static func parse(_ output: String) -> NotaryResult? {
    // notarytool prints progress lines before the JSON when --wait is set; take the last object.
    guard let start = output.range(of: "{", options: .backwards),
      let data = output[start.lowerBound...].data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(NotaryResult.self, from: data)
  }
}

public enum ReleaseDirectory {
  /// `<App>-<version>-<build>`, the prefix every release folder of that build starts with.
  public static func baseName(app: String, info: VersionInfo) -> String {
    "\(app)-\(info.version)-\(info.buildNumber)"
  }

  public static func timestamped(base: String, date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "\(base)-\(formatter.string(from: date))"
  }

  /// The newest folder to resume: named exactly `base`, or `base-` followed by a timestamp.
  public static func newest(in names: [String], base: String) -> String? {
    names.filter { name in
      name == base
        || (name.hasPrefix(base + "-") && name.dropFirst(base.count + 1).first?.isNumber == true)
    }.sorted().last
  }
}

public enum FileDigest {
  public static func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

public enum PipelineError: Error, Equatable, CustomStringConvertible {
  case commandFailed(String, Int32, String)
  case toolMissing(String)
  case notFound(String)
  case missingBuildSetting(String)
  case missingPlistKey(String, String)
  case identityMissing(String)
  case notaryProfileInvalid(String)
  case notaryKeyInvalid(String)
  case sparkleToolsNotFound
  case sparkleKeyMissing
  case dirtyWorktree
  case noMacOSSymbol(String)
  case tapProblem(String)
  case wrongSigningIdentity(String)
  case noHardenedRuntime
  case notSandboxed(String)
  case githubReleasePublished(String)
  case channelUnsupported(String)
  case githubUnavailable(String)
  case noBundleExecutable(String)
  case notUniversal([String])
  case versionMismatch(expected: String, inApp: String)
  case notarizationRejected(String)
  case releaseDirectoryExists(String)
  case nothingToResume(String)
  case alreadyServed(version: String, served: String)
  case uploadFailed(String)
  case servedMismatch(url: String, served: String?, expected: String)
  case appcastDoesNotMatchZip(String)
  case otherBytesServed(String)
  case appStoreNotConfigured
  case appStoreKeyMissing
  case updaterInStoreBuild([String])

  public var description: String {
    switch self {
    case .commandFailed(let command, let status, let output):
      let tail = output.split(whereSeparator: \.isNewline).suffix(15).joined(separator: "\n")
      return "`\(command)` failed with status \(status)." + (tail.isEmpty ? "" : "\n\(tail)")
    case .toolMissing(let tool): return "Required command not found: \(tool)"
    case .notFound(let path): return "Not found: \(path)"
    case .missingBuildSetting(let key): return "Could not determine \(key) from the build settings."
    case .missingPlistKey(let key, let path): return "\(path) has no \(key)."
    case .identityMissing(let identity): return "Signing identity is unavailable: \(identity)"
    case .notaryKeyInvalid(let keyID):
      return "notarytool rejected the App Store Connect API key \(keyID). Check the .p8 file, key ID and issuer ID, and that the key has the Developer role."
    case .notaryProfileInvalid(let profile):
      return "Keychain profile '\(profile)' is missing or invalid. Run: dispatch setup-notary <apple-id>"
    case .sparkleToolsNotFound:
      return "Sparkle tools not found. Build the project once in Xcode or set SPARKLE_BIN."
    case .sparkleKeyMissing:
      return "No Sparkle signing key in the Keychain. Restore it from your backup: generate_keys -f <file>."
    case .dirtyWorktree:
      return "The Git worktree has changes. Commit them first or pass --allow-dirty deliberately."
    case .noMacOSSymbol(let target):
      return "No Homebrew macOS symbol for deployment target '\(target)'. Add it to Homebrew.macOSSymbol."
    case .tapProblem(let reason): return "Tap: \(reason)"
    case .wrongSigningIdentity(let identity):
      return "The exported app is not signed with the expected identity: \(identity)"
    case .noHardenedRuntime: return "The exported app is not signed with the hardened runtime."
    case .noBundleExecutable(let path):
      return "\(path) has no CFBundleExecutable. Add it with the value $(EXECUTABLE_NAME) (the executable's name for a script build); the release reads it after the export."
    case .channelUnsupported(let reason):
      return "--channel is not available for this app: \(reason)."
    case .githubReleasePublished(let tag):
      return "The GitHub release \(tag) is already published. Raise the version: a published version never gets new bytes."
    case .githubUnavailable(let repo):
      return "gh cannot reach \(repo). Sign in with `gh auth login` and check the repository name in dispatch.json."
    case .notSandboxed(let what):
      return "\(what) does not turn on the App Sandbox (\(Sandbox.entitlement)). Add it to the app's entitlements, or set \"sandbox\": false in \(AppConfig.fileName) for an app that is unsandboxed by decision."
    case .notUniversal(let missing):
      return "The exported app lacks required architectures. Missing: \(missing.joined(separator: ", "))"
    case .versionMismatch(let expected, let inApp):
      return "The built app is version \(inApp), the build settings say \(expected)."
    case .notarizationRejected(let resultPath):
      return "Notarization was not accepted. Result: \(resultPath)"
    case .releaseDirectoryExists(let path): return "Release directory already exists: \(path)"
    case .nothingToResume(let base): return "No release found to resume for \(base)."
    case .alreadyServed(let version, let served):
      return "The appcast already serves \(served), so \(version) cannot be released. Raise the version: a published version never gets new bytes. If an earlier run of this version stopped after uploading, finish it with `dispatch publish`."
    case .uploadFailed(let what):
      return "\(what) upload failed. Cask not updated. Fix access, then finish with `dispatch publish`."
    case .appcastDoesNotMatchZip(let zip):
      return "The appcast in the release folder does not describe \(zip) (length differs). Build the release again."
    case .otherBytesServed(let version):
      return "The appcast serves \(version) with a different signature: other bytes of this version are already out. Raise the version and release again."
    case .appStoreNotConfigured:
      return "\(AppConfig.fileName) has no \"appStore\" block. Add {\"scheme\": \"<store scheme>\", \"profile\": \"<Mac App Store profile name>\"}."
    case .appStoreKeyMissing:
      return "No App Store Connect API key. Add appStoreKey {\"path\", \"keyID\", \"issuer\"} to the user config (App Manager role or higher)."
    case .updaterInStoreBuild(let found):
      return "The store build still contains Sparkle, which App Review rejects (guideline 2.4.5): \(found.joined(separator: ", ")). Leave the Sparkle package out of the store scheme's target and remove the SU* keys."
    case .servedMismatch(let url, let served, let expected):
      return "\(url) serves version '\(served ?? "nothing")', expected \(expected). Cask not updated."
    }
  }
}
