import Foundation
import Testing

@testable import DispatchCore

struct ChangelogTests {
  let changelog = Changelog(
    markdown: """
      # Changelog

      ## [0.4.10] - 2026-12-08

      - Select search results & read `aloud`.
      - A bullet that goes on
        on the next line.

      ### Fixes
      - Fixed <angle> brackets and an `unclosed span

      ## [0.4.1] - 2026-11-01

      - Older.

      ## [0.3.0] - 2026-10-01

      No bullets here.
      """)

  @Test func htmlMatchesTheAwkOutput() throws {
    let html = try changelog.html(for: "0.4.10")
    #expect(
      html == """
        <ul>
        <li>Select search results &amp; read <code>aloud</code>.</li>
        <li>A bullet that goes on on the next line.</li>
        </ul>
        <h4>Fixes</h4>
        <ul>
        <li>Fixed &lt;angle&gt; brackets and an <code>unclosed span</code></li>
        </ul>
        """)
  }

  @Test func versionPrefixDoesNotMatchALongerVersion() throws {
    #expect(try changelog.html(for: "0.4.1") == "<ul>\n<li>Older.</li>\n</ul>")
  }

  @Test func firstBullet() {
    #expect(changelog.firstBullet(for: "0.4.10") == "Select search results & read `aloud`.")
    #expect(changelog.firstBullet(for: "9.9.9") == nil)
  }

  @Test func missingSectionOrBulletsThrows() {
    #expect(throws: ChangelogError.noSection("9.9.9")) { try changelog.html(for: "9.9.9") }
    #expect(throws: ChangelogError.noBullets("0.3.0")) { try changelog.html(for: "0.3.0") }
  }
}

struct FeedTests {
  let signature = SparkleSignature(edSignature: "abc+/=", length: 11_184_940)

  @Test func latestJSON() throws {
    let data = try LatestJSON(version: "0.4.10", notes: "Fix \"quotes\" and a/b").encoded()
    #expect(String(decoding: data, as: UTF8.self) == #"{"notes":"Fix \"quotes\" and a/b","version":"0.4.10"}"#)
  }

  @Test func parsesSignUpdateOutput() throws {
    let parsed = try SparkleSignature(
      signUpdateOutput: "sparkle:edSignature=\"abc+/=\" length=\"11184940\"\n")
    #expect(parsed == signature)
    #expect(throws: FeedError.badSignature("nope")) { try SparkleSignature(signUpdateOutput: "nope\n") }
  }

  @Test func appcastMatchesTheLiveLayout() throws {
    let appcast = Appcast(
      appName: "Posta", shortVersion: "0.4.10", bundleVersion: "0.4.10",
      minimumSystemVersion: "14.0", notesHTML: "<ul>\n<li>One.</li>\n</ul>",
      downloadURL: "https://casks.example.com/posta/Posta-0.4.10.zip", signature: signature,
      date: Date(timeIntervalSince1970: 1_796_729_225))  // Tue, 08 Dec 2026 11:27:05 UTC
    let xml = try appcast.xml()
    #expect(
      xml == """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <title>Posta</title>
            <item>
              <title>Version 0.4.10</title>
              <pubDate>Tue, 08 Dec 2026 11:27:05 +0000</pubDate>
              <sparkle:version>0.4.10</sparkle:version>
              <sparkle:shortVersionString>0.4.10</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
              <description><![CDATA[<ul>
        <li>One.</li>
        </ul>]]></description>
              <enclosure url="https://casks.example.com/posta/Posta-0.4.10.zip" type="application/octet-stream" sparkle:edSignature="abc+/=" length="11184940"/>
            </item>
          </channel>
        </rss>

        """)
    #expect(Appcast.servedBundleVersion(in: xml) == "0.4.10")
  }

  @Test func bundleVersionCanDifferFromShortVersion() throws {
    let xml = try Appcast(
      appName: "Cue", shortVersion: "1.2.0", bundleVersion: "52", minimumSystemVersion: "15.0",
      notesHTML: "<ul>\n<li>x</li>\n</ul>", downloadURL: "https://x/Cue-1.2.0.zip",
      signature: signature, date: Date()
    ).xml()
    #expect(xml.contains("<sparkle:version>52</sparkle:version>"))
    #expect(xml.contains("<sparkle:shortVersionString>1.2.0</sparkle:shortVersionString>"))
    #expect(Appcast.servedBundleVersion(in: xml) == "52")
  }

  func appcast(_ version: String, build: String, channel: String?, keeping: [String] = []) throws -> String {
    try Appcast(
      appName: "Demo", shortVersion: version, bundleVersion: build, minimumSystemVersion: "14.0",
      notesHTML: "<ul>\n<li>x</li>\n</ul>", downloadURL: "https://x/Demo-\(version).zip",
      signature: signature, date: Date(timeIntervalSince1970: 0), channel: channel
    ).xml(keeping: keeping)
  }

  @Test func channelsLiveSideBySide() throws {
    let stable = try appcast("1.2.0", build: "50", channel: nil)
    #expect(!stable.contains("sparkle:channel"))

    // A beta keeps the stable item after it.
    let beta = try appcast(
      "1.3.0", build: "52", channel: "beta",
      keeping: Appcast.itemsToKeep(in: stable, newChannel: "beta", newBundleVersion: "52"))
    #expect(beta.contains("<sparkle:channel>beta</sparkle:channel>"))
    let items = Appcast.items(in: beta)
    #expect(items.map(\.item.shortVersion) == ["1.3.0", "1.2.0"])
    #expect(items.map(\.item.channel) == ["beta", nil])
    #expect(Appcast.item(in: beta, channel: nil)?.shortVersion == "1.2.0")
    #expect(Appcast.item(in: beta, channel: "beta")?.bundleVersion == "52")
    #expect(Appcast.servedBundleVersion(in: beta) == "52")  // read-back sees the new item first

    // A newer beta replaces the old one and still keeps the stable item.
    let beta2 = try appcast(
      "1.3.0", build: "53", channel: "beta",
      keeping: Appcast.itemsToKeep(in: beta, newChannel: "beta", newBundleVersion: "53"))
    #expect(Appcast.items(in: beta2).map(\.item.bundleVersion) == ["53", "50"])

    // A stable release keeps a newer beta, and drops one it supersedes.
    #expect(Appcast.itemsToKeep(in: beta2, newChannel: nil, newBundleVersion: "51").count == 1)
    #expect(Appcast.itemsToKeep(in: beta2, newChannel: nil, newBundleVersion: "54").isEmpty)
    let release = try appcast(
      "1.3.0", build: "54", channel: nil,
      keeping: Appcast.itemsToKeep(in: beta2, newChannel: nil, newBundleVersion: "54"))
    #expect(Appcast.items(in: release).count == 1)
  }

  @Test func notesCannotBreakCDATA() {
    let appcast = Appcast(
      appName: "A", shortVersion: "1", bundleVersion: "1", minimumSystemVersion: "14.0",
      notesHTML: "]]>", downloadURL: "u", signature: signature, date: Date())
    #expect(throws: FeedError.notesBreakCDATA) { try appcast.xml() }
  }
}

struct CaskTemplateTests {
  @Test func rendersACaskThatTheEditorCanUpdate() throws {
    let template = CaskTemplate(
      token: "demo", appName: "Demo", version: "1.0.0", urlTemplate: "https://dl.example.com/demo/Demo-#{version}.zip",
      description: "Says \"hi\"", homepage: "https://example.com/", bundleID: "com.example.demo",
      macOS: ":sonoma", autoUpdates: true, sandboxed: true)
    let text = template.render()
    #expect(text.hasPrefix("cask \"demo\" do\n  version \"1.0.0\"\n"))
    #expect(text.contains(#"url "https://dl.example.com/demo/Demo-#{version}.zip""#))
    #expect(text.contains(#"desc "Says \"hi\"""#))
    #expect(text.contains("  auto_updates true\n  depends_on macos: :sonoma\n"))
    #expect(text.contains(#""~/Library/Containers/com.example.demo","#))
    let updated = try CaskEditor.update(
      text, version: "1.0.1", sha256: String(repeating: "a", count: 64), macOS: ":sequoia")
    #expect(updated.contains("version \"1.0.1\"") && updated.contains("depends_on macos: :sequoia"))

    var plain = template
    plain.autoUpdates = false
    plain.sandboxed = false
    let other = plain.render()
    #expect(!other.contains("auto_updates") && !other.contains("Containers"))
    #expect(other.contains("\n\n  depends_on macos: :sonoma\n"))
  }
}

struct CaskTests {
  let sha = String(repeating: "a", count: 64)
  let cask = """
    cask "posta" do
      version "0.4.9"
      sha256 "\(String(repeating: "0", count: 64))"

      url "https://casks.example.com/posta/Posta-#{version}.zip"
      depends_on macos: :sonoma
      auto_updates true
    end

    """

  @Test func updatesTheThreeLinesOnly() throws {
    let updated = try CaskEditor.update(cask, version: "0.4.10", sha256: sha, macOS: ":sequoia")
    #expect(
      updated == """
        cask "posta" do
          version "0.4.10"
          sha256 "\(sha)"

          url "https://casks.example.com/posta/Posta-#{version}.zip"
          depends_on macos: :sequoia
          auto_updates true
        end

        """)
  }

  @Test func missingLineThrows() {
    let noMacOS = cask.replacingOccurrences(of: "  depends_on macos: :sonoma\n", with: "")
    #expect(throws: CaskError.missingLine("depends_on macos")) {
      try CaskEditor.update(noMacOS, version: "1.0", sha256: sha, macOS: ":sonoma")
    }
  }

  @Test func rejectsBadInput() {
    #expect(throws: CaskError.badSHA256("XYZ")) {
      try CaskEditor.update(cask, version: "1.0", sha256: "XYZ", macOS: ":sonoma")
    }
    #expect(throws: CaskError.badVersion("1.0\"; evil")) {
      try CaskEditor.update(cask, version: "1.0\"; evil", sha256: sha, macOS: ":sonoma")
    }
  }
}

struct VersioningTests {
  @Test func comparesNumerically() throws {
    let v = { (s: String) in try #require(DottedVersion(s)) }
    #expect(try v("0.4.10") > v("0.4.9"))
    #expect(try v("0.1.5.44") > v("0.1.5.9"))
    #expect(try v("1.2") == v("1.2.0"))
    #expect(try v("52") > v("51"))
    #expect(DottedVersion("1.2a") == nil)
    #expect(DottedVersion("") == nil)
  }

  @Test func homebrewSymbols() {
    #expect(Homebrew.macOSSymbol(forDeploymentTarget: "14.0") == ":sonoma")
    #expect(Homebrew.macOSSymbol(forDeploymentTarget: "27.0") == ":golden_gate")
    #expect(Homebrew.macOSSymbol(forDeploymentTarget: "11.0") == nil)
  }
}
