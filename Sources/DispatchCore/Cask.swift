import Foundation

/// Edits the three release lines of a Homebrew cask in the tap and leaves everything else as it is.
public enum CaskEditor {
  /// Returns the cask text with `version`, `sha256` and `depends_on macos:` set. Throws when any of
  /// the three lines is missing, so a cask is never committed half updated.
  public static func update(
    _ cask: String, version: String, sha256: String, macOS: String
  ) throws -> String {
    guard sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw CaskError.badSHA256(sha256) }
    guard version.wholeMatch(of: /[0-9A-Za-z.\-]+/) != nil else {
      throw CaskError.badVersion(version)
    }
    var found = (version: false, sha256: false, macOS: false)
    let versionLine = /^(\s*version )"[^"]*"/
    let shaLine = /^(\s*sha256 )"[^"]*"/
    let macOSLine = /^(\s*depends_on macos: ).*/

    let lines = cask.split(separator: "\n", omittingEmptySubsequences: false).map { line in
      var line = String(line)
      if let m = line.firstMatch(of: versionLine) {
        line.replaceSubrange(m.range, with: "\(m.1)\"\(version)\"")
        found.version = true
      } else if let m = line.firstMatch(of: shaLine) {
        line.replaceSubrange(m.range, with: "\(m.1)\"\(sha256)\"")
        found.sha256 = true
      } else if let m = line.firstMatch(of: macOSLine) {
        line.replaceSubrange(m.range, with: "\(m.1)\(macOS)")
        found.macOS = true
      }
      return line
    }
    if !found.version { throw CaskError.missingLine("version") }
    if !found.sha256 { throw CaskError.missingLine("sha256") }
    if !found.macOS { throw CaskError.missingLine("depends_on macos") }
    return lines.joined(separator: "\n")
  }
}

public enum CaskError: Error, Equatable, CustomStringConvertible {
  case badSHA256(String)
  case badVersion(String)
  case missingLine(String)
  case noTap
  case exists(String)
  case noBundleID

  public var description: String {
    switch self {
    case .badSHA256(let value): "Not a lower-case SHA-256: \(value)"
    case .badVersion(let value): "Not a usable cask version: \(value)"
    case .missingLine(let key): "The cask has no `\(key)` line. It was left unchanged."
    case .noTap: "No Homebrew tap in the user config. Set tapDir with `dispatch setup --force`, or use --print."
    case .exists(let path): "\(path) already exists. Pass --force to replace it."
    case .noBundleID: "Could not read the app's bundle identifier from the build settings or Info.plist."
    }
  }
}
