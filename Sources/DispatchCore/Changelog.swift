import Foundation

/// Reads one version's section of a `CHANGELOG.md` written as `## [<version>] - <date>` headings
/// with `- ` bullets. Ported from the awk in the release scripts, output kept byte for byte.
public struct Changelog: Sendable {
  public let markdown: String

  public init(markdown: String) {
    self.markdown = markdown
  }

  public init(contentsOf url: URL) throws {
    guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)),
      let text = String(data: data, encoding: .utf8)
    else { throw ChangelogError.unreadable(url.path(percentEncoded: false)) }
    markdown = text
  }

  /// The lines between `## [<version>]` and the next `## [` heading, or nil when the version has
  /// no section.
  public func section(for version: String) -> [Substring]? {
    let lines = markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    guard let start = lines.firstIndex(where: { $0.hasPrefix("## [\(version)]") }) else {
      return nil
    }
    let body = lines[(start + 1)...]
    let end = body.firstIndex(where: { $0.hasPrefix("## [") }) ?? body.endIndex
    return Array(body[..<end])
  }

  /// The first bullet of the version's section, without the `- `. It is the one-line note in
  /// `latest.json`.
  public func firstBullet(for version: String) -> String? {
    section(for: version)?.first(where: { $0.hasPrefix("- ") }).map { String($0.dropFirst(2)) }
  }

  /// The version's section as HTML, which Sparkle shows in its update window: `### ` headings
  /// become `<h4>`, bullets become a `<ul>`, indented lines continue the bullet above, backticks
  /// become `<code>`. Throws when the section is missing or has no bullets, so a release cannot go
  /// out without a changelog.
  public func html(for version: String) throws -> String {
    guard let lines = section(for: version) else { throw ChangelogError.noSection(version) }
    var out: [String] = []
    var openItem: String?
    var inList = false
    var bullets = 0

    func closeItem() {
      if let item = openItem { out.append(item + "</li>") }
      openItem = nil
    }
    func closeList() {
      closeItem()
      if inList { out.append("</ul>") }
      inList = false
    }

    for line in lines {
      if line.hasPrefix("### ") {
        closeList()
        out.append("<h4>" + Self.inline(line.dropFirst(4)) + "</h4>")
      } else if line.hasPrefix("- ") {
        if !inList {
          out.append("<ul>")
          inList = true
        }
        closeItem()
        openItem = "<li>" + Self.inline(line.dropFirst(2))
        bullets += 1
      } else if openItem != nil, let first = line.first, first.isWhitespace,
        line.contains(where: { !$0.isWhitespace })
      {
        openItem! += " " + Self.inline(line.drop(while: \.isWhitespace))
      }
    }
    closeList()
    guard bullets > 0 else { throw ChangelogError.noBullets(version) }
    return out.joined(separator: "\n")
  }

  /// Escapes `&`, `<` and `>`, then turns backtick spans into `<code>`. An unclosed backtick is
  /// closed at the end of the line.
  static func inline<S: StringProtocol>(_ text: S) -> String {
    let escaped = text
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
    let parts = escaped.split(separator: "`", omittingEmptySubsequences: false)
    var out = String(parts[0])
    for (offset, part) in parts.dropFirst().enumerated() {
      out += (offset % 2 == 0 ? "<code>" : "</code>") + part
    }
    if parts.count % 2 == 0 { out += "</code>" }
    return out
  }
}

public enum ChangelogError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case noSection(String)
  case noBullets(String)

  public var description: String {
    switch self {
    case .unreadable(let path): "Cannot read the changelog at \(path)."
    case .noSection(let v):
      "CHANGELOG.md has no `## [\(v)]` section. Write it before releasing: it is the text Sparkle shows in the update window."
    case .noBullets(let v):
      "The CHANGELOG.md section for \(v) has no bullet points. Sparkle shows them in the update window."
    }
  }
}
