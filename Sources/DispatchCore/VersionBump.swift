import Foundation

/// Raises the marketing version and the build number where the project keeps them, and adds the
/// new version's heading to the changelog.
public enum VersionBump {
  public enum Part: String, CaseIterable, Sendable {
    case major, minor, patch, build
  }

  /// The next marketing version. `major`, `minor` and `patch` raise the first, second or third
  /// component and zero the ones after it; `build` keeps the version.
  public static func next(_ version: String, _ part: Part) throws -> String {
    var parts = try version.split(separator: ".").map { component -> Int in
      guard let n = Int(component) else { throw BumpError.notNumeric(version) }
      return n
    }
    guard !parts.isEmpty else { throw BumpError.notNumeric(version) }
    let index: Int
    switch part {
    case .build: return version
    case .major: index = 0
    case .minor: index = 1
    case .patch: index = 2
    }
    while parts.count <= index { parts.append(0) }
    parts[index] += 1
    for i in (index + 1)..<parts.count { parts[i] = 0 }
    return parts.map(String.init).joined(separator: ".")
  }

  /// The next build number: the current one plus one.
  public static func nextBuild(_ build: String) throws -> String {
    guard let n = Int(build) else { throw BumpError.buildNotNumeric(build) }
    return String(n + 1)
  }

  /// Replaces `key = old;` (`project.pbxproj`) or `key: old` and `key: "old"` (`project.yml`)
  /// with the new value, keeping the quoting. Returns the new text and the number of changes.
  public static func replaceSetting(
    _ key: String, from old: String, to new: String, in text: String
  ) -> (text: String, count: Int) {
    let escapedOld = NSRegularExpression.escapedPattern(for: old)
    let pattern = "(\\b\(key)\\s*[:=]\\s*\"?)\(escapedOld)(\"?\\s*;?)\\s*$"
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else {
      return (text, 0)
    }
    let range = NSRange(text.startIndex..., in: text)
    let count = regex.numberOfMatches(in: text, range: range)
    let template = "$1\(NSRegularExpression.escapedTemplate(for: new))$2"
    return (regex.stringByReplacingMatches(in: text, range: range, withTemplate: template), count)
  }

  /// Adds `## [version] - date` to a changelog. Entries under `## [Unreleased]` move into the new
  /// section; otherwise the heading goes above the newest one, without bullets, so `check` keeps
  /// failing until the notes are written.
  public static func addChangelogSection(_ text: String, version: String, date: String) -> String {
    let heading = "## [\(version)] - \(date)"
    var lines = text.components(separatedBy: "\n")
    if let unreleased = lines.firstIndex(where: { $0.hasPrefix("## [Unreleased]") }) {
      lines.insert(contentsOf: ["", heading], at: unreleased + 1)
      return lines.joined(separator: "\n")
    }
    if let first = lines.firstIndex(where: { $0.hasPrefix("## [") }) {
      lines.insert(contentsOf: [heading, "", ""], at: first)
      return lines.joined(separator: "\n")
    }
    let body = text.hasSuffix("\n") || text.isEmpty ? text : text + "\n"
    return body + "\n" + heading + "\n\n"
  }
}

/// `dispatch bump`: edits the project's version and build number and the changelog. It commits
/// nothing, so the change can be reviewed first.
public struct VersionBumper: Sendable {
  public struct Result: Equatable, Sendable {
    public var oldVersion: String
    public var version: String
    public var oldBuild: String
    public var build: String
    /// Files that were changed.
    public var edited: [String]
    /// Other tracked files that still contain the old version, to check by hand.
    public var otherMentions: [String]
  }

  public let config: ResolvedConfig
  public let runner: any CommandRunning

  public init(config: ResolvedConfig, runner: any CommandRunning = SystemCommandRunner()) {
    self.config = config
    self.runner = runner
  }

  public func run(
    part: VersionBump.Part, version: String? = nil, build: String? = nil, date: Date = Date()
  ) throws -> Result {
    let preflight = Preflight(config: config, runner: runner)
    let current = try preflight.versionInfo(generateProject: config.buildKind == .xcodegen)
    let newVersion = try version ?? VersionBump.next(current.version, part)
    let newBuild = try build ?? VersionBump.nextBuild(current.buildNumber)

    let changelog = try Changelog(contentsOf: config.changelogPath)
    guard changelog.section(for: newVersion) == nil else {
      throw BumpError.sectionExists(newVersion)
    }

    var edited: [URL] = []
    switch config.buildKind {
    case .script:
      let plist = config.infoPlistPath!
      for (key, value) in [("CFBundleShortVersionString", newVersion), ("CFBundleVersion", newBuild)] {
        try runner.checked("plutil", ["-replace", key, "-string", value, path(plist)])
      }
      edited.append(plist)
    case .xcodeproj, .xcodegen:
      let project = config.projectPath!
      let file =
        config.buildKind == .xcodegen
        ? project.deletingLastPathComponent().appending(path: "project.yml")
        : project.appending(path: "project.pbxproj")
      var text = try String(contentsOf: file, encoding: .utf8)
      let marketing = VersionBump.replaceSetting(
        "MARKETING_VERSION", from: current.version, to: newVersion, in: text)
      guard marketing.count > 0 else {
        throw BumpError.settingNotFound(
          key: "MARKETING_VERSION", value: current.version, file: path(file))
      }
      text = marketing.text
      let buildNumber = VersionBump.replaceSetting(
        "CURRENT_PROJECT_VERSION", from: current.buildNumber, to: newBuild, in: text)
      if buildNumber.count == 0 {
        Console.warn("\(path(file)) has no CURRENT_PROJECT_VERSION set to \(current.buildNumber). Raise the build number by hand.")
      }
      try buildNumber.text.write(to: file, atomically: true, encoding: .utf8)
      edited.append(file)
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let updated = VersionBump.addChangelogSection(
      changelog.markdown, version: newVersion, date: formatter.string(from: date))
    try updated.write(to: config.changelogPath, atomically: true, encoding: .utf8)
    edited.append(config.changelogPath)

    if config.buildKind == .xcodegen, let project = config.projectPath {
      try runner.checked(
        "xcodegen", ["generate"], in: project.deletingLastPathComponent(), mode: .stream)
    }

    let relative = edited.map { relativePath($0) }
    let grep = try runner.run(
      "git", ["-C", path(config.repoRoot), "grep", "-l", "-F", current.version])
    let others = grep.output.split(whereSeparator: \.isNewline).map(String.init)
      .filter { !relative.contains($0) }
    return Result(
      oldVersion: current.version, version: newVersion, oldBuild: current.buildNumber,
      build: newBuild, edited: relative, otherMentions: others)
  }

  private func relativePath(_ url: URL) -> String {
    let full = path(url)
    let root = path(config.repoRoot).trimmingSuffix("/") + "/"
    return full.hasPrefix(root) ? String(full.dropFirst(root.count)) : full
  }

  private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}

public enum BumpError: Error, Equatable, CustomStringConvertible {
  case notNumeric(String)
  case buildNotNumeric(String)
  case settingNotFound(key: String, value: String, file: String)
  case sectionExists(String)

  public var description: String {
    switch self {
    case .notNumeric(let v): "Version \(v) is not dotted numbers. Pass --version with the new one."
    case .buildNotNumeric(let b): "Build number \(b) is not a number. Pass --build with the new one."
    case .settingNotFound(let key, let value, let file):
      "\(file) has no \(key) set to \(value). Raise the version by hand there."
    case .sectionExists(let v): "CHANGELOG.md already has a section for \(v)."
    }
  }
}
