import Foundation

/// `latest.json`, the version file that installs from before Sparkle (UpdateNotice) still read.
/// For an app without Sparkle it is also the release record, with the ZIP's address and SHA-256.
public struct LatestJSON: Codable, Equatable, Sendable {
  public var version: String
  /// The first bullet of the version's changelog section.
  public var notes: String
  /// Without Sparkle only: the ZIP's address and SHA-256.
  public var url: String?
  public var sha256: String?

  public init(version: String, notes: String, url: String? = nil, sha256: String? = nil) {
    self.version = version
    self.notes = notes
    self.url = url
    self.sha256 = sha256
  }

  public static func decode(_ text: String) -> LatestJSON? {
    try? JSONDecoder().decode(LatestJSON.self, from: Data(text.utf8))
  }

  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
}

/// The two attributes `sign_update` prints for a ZIP: `sparkle:edSignature="..." length="..."`.
public struct SparkleSignature: Equatable, Sendable {
  public var edSignature: String
  public var length: Int

  public init(edSignature: String, length: Int) {
    self.edSignature = edSignature
    self.length = length
  }

  /// Parses the output of `sign_update <zip>`.
  public init(signUpdateOutput output: String) throws {
    let pattern = /sparkle:edSignature="([A-Za-z0-9+\/=]+)"\s+length="([0-9]+)"/
    guard let match = output.firstMatch(of: pattern), let length = Int(match.2) else {
      throw FeedError.badSignature(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    edSignature = String(match.1)
    self.length = length
  }
}

/// A one-item Sparkle `appcast.xml`, in the layout the release scripts wrote.
public struct Appcast: Equatable, Sendable {
  public var appName: String
  /// `CFBundleShortVersionString`, shown to the user.
  public var shortVersion: String
  /// `CFBundleVersion` of the built app. Sparkle compares `sparkle:version` against it, so it must
  /// be the exact value in the app: the build number in most apps, the marketing version in Posta.
  public var bundleVersion: String
  public var minimumSystemVersion: String
  public var notesHTML: String
  public var downloadURL: String
  public var signature: SparkleSignature
  public var date: Date
  /// The Sparkle channel, such as `beta`. Nil is the default channel every install sees.
  public var channel: String?

  public init(
    appName: String, shortVersion: String, bundleVersion: String, minimumSystemVersion: String,
    notesHTML: String, downloadURL: String, signature: SparkleSignature, date: Date,
    channel: String? = nil
  ) {
    self.channel = channel
    self.appName = appName
    self.shortVersion = shortVersion
    self.bundleVersion = bundleVersion
    self.minimumSystemVersion = minimumSystemVersion
    self.notesHTML = notesHTML
    self.downloadURL = downloadURL
    self.signature = signature
    self.date = date
  }

  /// RFC 822 date as `LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000"` printed it.
  static func pubDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss '+0000'"
    return formatter.string(from: date)
  }

  static func escape(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
  }

  /// The XML, checked to parse. Throws when the notes would break out of their CDATA section.
  /// `keeping` are items of other channels from the served appcast, as XML, placed after the new
  /// item, so a beta release keeps the stable item and the other way round.
  public func xml(keeping otherItems: [String] = []) throws -> String {
    guard !notesHTML.contains("]]>") else { throw FeedError.notesBreakCDATA }
    let e = Self.escape
    let channelLine =
      channel.map { "\n          <sparkle:channel>\(e($0))</sparkle:channel>" } ?? ""
    let kept = otherItems.map { "\n    " + $0 }.joined()
    let text = """
      <?xml version="1.0" encoding="utf-8"?>
      <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
        <channel>
          <title>\(e(appName))</title>
          <item>
            <title>Version \(e(shortVersion))</title>
            <pubDate>\(Self.pubDate(date))</pubDate>\(channelLine)
            <sparkle:version>\(e(bundleVersion))</sparkle:version>
            <sparkle:shortVersionString>\(e(shortVersion))</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>\(e(minimumSystemVersion))</sparkle:minimumSystemVersion>
            <description><![CDATA[\(notesHTML)]]></description>
            <enclosure url="\(e(downloadURL))" type="application/octet-stream" sparkle:edSignature="\(signature.edSignature)" length="\(signature.length)"/>
          </item>\(kept)
        </channel>
      </rss>

      """
    do {
      _ = try XMLDocument(xmlString: text)
    } catch {
      throw FeedError.invalidXML(error.localizedDescription)
    }
    return text
  }

  /// The `sparkle:version` of the first item in a served appcast, for the read-back check after
  /// the upload and for the guard against republishing a version.
  public static func servedBundleVersion(in xml: String) -> String? {
    firstValue(of: "version", in: xml)
  }

  /// The `sparkle:shortVersionString` of the first item, for the guard against republishing.
  public static func servedShortVersion(in xml: String) -> String? {
    firstValue(of: "shortVersionString", in: xml)
  }

  /// The first item of an appcast, local or served.
  public struct Item: Equatable, Sendable {
    public var shortVersion: String
    public var bundleVersion: String
    public var minimumSystemVersion: String?
    public var downloadURL: String?
    public var edSignature: String?
    public var length: Int?
    public var channel: String? = nil
  }

  /// Every item of an appcast with its XML, newest first as written.
  public static func items(in xml: String) -> [(item: Item, xml: String)] {
    guard let doc = try? XMLDocument(xmlString: xml),
      let nodes = try? doc.nodes(forXPath: "//*[local-name()='item']")
    else { return [] }
    return nodes.compactMap { node in
      guard let element = node as? XMLElement else { return nil }
      let text = element.xmlString
      // The fragment needs the namespace declaration to parse on its own.
      let wrapped = #"<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">"#
        + text + "</rss>"
      guard var item = firstItem(in: wrapped) else { return nil }
      item.channel = firstValue(of: "channel", inItem: element)
      return (item, text)
    }
  }

  /// The newest item of `channel` (nil: the default channel).
  public static func item(in xml: String, channel: String?) -> Item? {
    items(in: xml).first { $0.item.channel == channel }?.item
  }

  /// The items to keep next to a new release of `channel` with `bundleVersion`: every item of
  /// another channel, except a default-channel release drops beta items it supersedes (an equal
  /// or lower build number), so beta users move on to the release.
  public static func itemsToKeep(
    in xml: String, newChannel: String?, newBundleVersion: String
  ) -> [String] {
    items(in: xml).filter { entry in
      guard entry.item.channel != newChannel else { return false }
      if newChannel == nil, let old = Int(entry.item.bundleVersion), let new = Int(newBundleVersion) {
        return old > new
      }
      return true
    }.map(\.xml)
  }

  private static func firstValue(of localName: String, inItem element: XMLElement) -> String? {
    element.children?.first { $0.localName == localName }?.stringValue
  }

  public static func firstItem(in xml: String) -> Item? {
    guard let doc = try? XMLDocument(xmlString: xml),
      let short = firstValue(of: "shortVersionString", in: doc),
      let bundle = firstValue(of: "version", in: doc)
    else { return nil }
    let enclosure = (try? doc.nodes(forXPath: "//*[local-name()='enclosure']"))?.first as? XMLElement
    func attribute(_ name: String) -> String? {
      enclosure?.attributes?.first { $0.name == name || $0.localName == name }?.stringValue
    }
    return Item(
      shortVersion: short, bundleVersion: bundle,
      minimumSystemVersion: firstValue(of: "minimumSystemVersion", in: doc),
      downloadURL: attribute("url"), edSignature: attribute("sparkle:edSignature"),
      length: attribute("length").flatMap { Int($0) })
  }

  private static func firstValue(of localName: String, in doc: XMLDocument) -> String? {
    (try? doc.nodes(forXPath: "//*[local-name()='\(localName)']"))?.first?.stringValue
  }

  private static func firstValue(of localName: String, in xml: String) -> String? {
    guard let doc = try? XMLDocument(xmlString: xml),
      let node = try? doc.nodes(forXPath: "//*[local-name()='\(localName)']").first
    else { return nil }
    return node.stringValue
  }
}

public enum FeedError: Error, Equatable, CustomStringConvertible {
  case badSignature(String)
  case notesBreakCDATA
  case invalidXML(String)

  public var description: String {
    switch self {
    case .badSignature(let output): "sign_update gave no signature: \(output)"
    case .notesBreakCDATA: "The release notes contain `]]>`, which would break appcast.xml."
    case .invalidXML(let reason): "appcast.xml is not valid XML: \(reason)"
    }
  }
}
