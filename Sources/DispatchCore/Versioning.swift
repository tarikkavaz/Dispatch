import Foundation

/// A version made of dot-separated numbers (`0.4.10`, `0.1.5.44`, `52`). Missing parts count as
/// zero, so `1.2` equals `1.2.0`.
public struct DottedVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
  public let parts: [Int]
  public let description: String

  public init?(_ text: String) {
    guard text.wholeMatch(of: /[0-9]+(\.[0-9]+)*/) != nil else { return nil }
    let parts = text.split(separator: ".").compactMap { Int($0) }
    guard parts.count == text.split(separator: ".").count else { return nil }
    self.parts = parts
    description = text
  }

  private func padded(to count: Int) -> [Int] {
    parts + Array(repeating: 0, count: max(0, count - parts.count))
  }

  public static func < (a: DottedVersion, b: DottedVersion) -> Bool {
    let n = max(a.parts.count, b.parts.count)
    return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
  }

  public static func == (a: DottedVersion, b: DottedVersion) -> Bool {
    let n = max(a.parts.count, b.parts.count)
    return a.padded(to: n) == b.padded(to: n)
  }

  public func hash(into hasher: inout Hasher) {
    var trimmed = parts
    while trimmed.last == 0 { trimmed.removeLast() }
    hasher.combine(trimmed)
  }
}

public enum Homebrew {
  /// Homebrew's symbol for a macOS deployment target, for the cask's `depends_on macos:` line
  /// (`:sonoma` means Sonoma or newer). Nil for a major version not listed here.
  public static func macOSSymbol(forDeploymentTarget target: String) -> String? {
    let major = target.split(separator: ".").first.flatMap { Int($0) }
    return switch major {
    case 12: ":monterey"
    case 13: ":ventura"
    case 14: ":sonoma"
    case 15: ":sequoia"
    case 26: ":tahoe"
    case 27: ":golden_gate"
    default: nil
    }
  }
}
