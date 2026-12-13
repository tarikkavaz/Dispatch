import Foundation

/// Values an app's existing `scripts/release.sh` hard-codes. `dispatch init` carries them over so
/// the first release through Dispatch uses the same scheme, notary profile, cask and folder.
public struct ReleaseScriptHints: Equatable, Sendable {
  public var appName: String?
  public var scheme: String?
  public var projectName: String?
  public var notaryProfile: String?
  public var caskToken: String?
  public var feedFolder: String?
  public var appPath: String?
  public var buildCommand: String?
  public var infoPlist: String?
  public var testCommand: String?

  public init() {}

  public static func parse(_ script: String) -> ReleaseScriptHints {
    func first(_ regex: Regex<(Substring, Substring)>) -> String? {
      script.firstMatch(of: regex.anchorsMatchLineEndings()).map { String($0.1) }
    }
    var hints = ReleaseScriptHints()
    hints.appName = first(/APP_NAME="([^"$]+)"/)
    hints.scheme = first(/SCHEME="([^"$]+)"/)
    hints.projectName = first(/PROJECT_PATH="[^"]*?([^"\/]+\.xcodeproj)"/)
    hints.notaryProfile = first(/NOTARY_PROFILE:-([^}"]+)\}/)
    hints.caskToken = first(/Casks\/([A-Za-z0-9_-]+)\.rb/)
    hints.feedFolder = first(/UPLOAD_TARGET:-[^:}"]+:([^}"]+)\}/)
      .flatMap { $0.split(separator: "/").last.map(String.init) }
    hints.appPath = first(/^APP=(\S+\.app)\s*$/)
    hints.infoPlist = first(/PlistBuddy -c '[^']*' ([^\s)"]+)/)
    let lines = script.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    hints.buildCommand = lines
      .first { !$0.hasPrefix("#") && $0.contains("make-app.sh") && !$0.contains("echo") }
    hints.testCommand = lines.first { $0 == "swift test" || $0.hasPrefix("swift test ") }
    return hints
  }
}

/// Works out a starting `dispatch.json` from the repository: its release script, if any, and
/// its project files. Only values that differ from Dispatch's defaults are written.
public enum Initializer {
  public struct Result: Sendable {
    public var config: AppConfig
    public var notes: [String]
  }

  public static func detect(repoRoot: URL) throws -> Result {
    let fm = FileManager.default
    func exists(_ relative: String) -> Bool {
      fm.fileExists(atPath: repoRoot.appending(path: relative).path(percentEncoded: false))
    }
    func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : "\(dir)/\(name)" }
    var notes: [String] = []

    // The release script sits in scripts/ next to the project, at the root or one folder down.
    let subfolders =
      ((try? fm.contentsOfDirectory(atPath: repoRoot.path(percentEncoded: false))) ?? [])
      .filter { !$0.hasPrefix(".") }.sorted()
    let projectDir = ([""] + subfolders).first { exists(join($0, "scripts/release.sh")) }
    var hints = ReleaseScriptHints()
    if let projectDir {
      let script = join(projectDir, "scripts/release.sh")
      let text = (try? String(contentsOf: repoRoot.appending(path: script), encoding: .utf8)) ?? ""
      hints = ReleaseScriptHints.parse(text)
      notes.append("Values taken from \(script). Delete it once the app has shipped through Dispatch.")
    } else {
      notes.append("No scripts/release.sh found. Detected from the project files only.")
    }
    let dir = projectDir ?? ""
    let projects = ((try? fm.contentsOfDirectory(
      atPath: repoRoot.appending(path: dir).path(percentEncoded: false))) ?? [])
      .filter { $0.hasSuffix(".xcodeproj") }.sorted()

    let kind: AppConfig.BuildKind
    if hints.buildCommand != nil || (projects.isEmpty && exists(join(dir, "Package.swift"))) {
      kind = .script
    } else if exists(join(dir, "project.yml")) {
      kind = .xcodegen
    } else if !projects.isEmpty {
      kind = .xcodeproj
    } else {
      throw InitError.cannotDetect(repoRoot.path(percentEncoded: false))
    }

    let projectName = hints.projectName ?? projects.first
    let app =
      hints.appName ?? hints.appPath.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }
      ?? hints.scheme ?? projectName.map { String($0.dropLast(".xcodeproj".count)) }
      ?? repoRoot.lastPathComponent

    var build = AppConfig.Build(kind: kind)
    switch kind {
    case .xcodeproj, .xcodegen:
      let project = join(dir, projectName ?? "\(app).xcodeproj")
      if project != "\(app).xcodeproj" { build.project = project }
      if let scheme = hints.scheme, scheme != app { build.scheme = scheme }
      let exportOptions = join(dir, "scripts/ExportOptions.plist")
      if exportOptions != "scripts/ExportOptions.plist" { build.exportOptions = exportOptions }
      if !exists(exportOptions) {
        notes.append("\(exportOptions) does not exist yet. Create it before releasing (see \"Export options\" in the Dispatch README).")
      }
    case .script:
      build.command = hints.buildCommand ?? "sh scripts/make-app.sh"
      build.appPath = hints.appPath ?? "build/\(app).app"
      build.infoPlist = hints.infoPlist ?? "Resources/Info.plist"
      if hints.buildCommand == nil {
        notes.append("Guessed build.command, build.appPath and build.infoPlist. Check them.")
      }
    }

    var config = AppConfig(app: app, build: build)
    if let token = hints.caskToken, token != app.lowercased() { config.cask = token }
    if let folder = hints.feedFolder, folder != app.lowercased() { config.feedFolder = folder }
    if let profile = hints.notaryProfile, profile != "\(app)-notary" { config.notaryProfile = profile }
    config.test = hints.testCommand
    if !exists("CHANGELOG.md") {
      if exists(join(dir, "CHANGELOG.md")) {
        config.changelog = join(dir, "CHANGELOG.md")
      } else {
        notes.append("No CHANGELOG.md. A release needs a `## [<version>]` section with bullets.")
      }
    }
    return Result(config: config, notes: notes)
  }

  /// `dispatch.json` as written to disk: two-space JSON, keys sorted, newline at the end.
  public static func encode(_ config: AppConfig) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(config) + Data("\n".utf8)
  }
}

public enum InitError: Error, Equatable, CustomStringConvertible {
  case cannotDetect(String)
  case exists(String)

  public var description: String {
    switch self {
    case .cannotDetect(let path):
      "No Xcode project, project.yml or Package.swift found in \(path). Write dispatch.json by hand (see the README)."
    case .exists(let path): "\(path) already exists. Pass --force to overwrite it, or --print to compare."
    }
  }
}
