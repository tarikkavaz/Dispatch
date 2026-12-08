import Foundation
import Testing

@testable import DispatchCore

struct InitializerTests {
  @Test func parsesXcodeScriptHints() {
    let hints = ReleaseScriptHints.parse(
      """
      readonly PROJECT_PATH="$PROJECT_ROOT/Native.xcodeproj"
      readonly SCHEME="Native"
      readonly APP_NAME="NativeKeys"
      readonly NOTARY_PROFILE="${NOTARY_PROFILE:-Native-notary}"
      readonly CASK_PATH="${TAP_ROOT:-$TAP_DIR}/Casks/nativekeys.rb"
      readonly UPLOAD_TARGET="${UPLOAD_TARGET:-example.com:casks/nativekeys/}"
      if [[ "$resume" != true ]]; then
        swift test
      fi
      """)
    #expect(hints.testCommand == "swift test")
    #expect(hints.appName == "NativeKeys")
    #expect(hints.scheme == "Native")
    #expect(hints.projectName == "Native.xcodeproj")
    #expect(hints.notaryProfile == "Native-notary")
    #expect(hints.caskToken == "nativekeys")
    #expect(hints.feedFolder == "nativekeys")
    #expect(hints.buildCommand == nil)
  }

  @Test func parsesScriptBuildHints() {
    let hints = ReleaseScriptHints.parse(
      """
      PROFILE="${NOTARY_PROFILE:-VirtualRemote-notary}"
      APP=build/VirtualRemote.app
      VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
      # sh scripts/make-app.sh is called below
      UNIVERSAL=1 HARDENED=1 sh scripts/make-app.sh
      """)
    #expect(hints.appPath == "build/VirtualRemote.app")
    #expect(hints.infoPlist == "Resources/Info.plist")
    #expect(hints.buildCommand == "UNIVERSAL=1 HARDENED=1 sh scripts/make-app.sh")
  }

  /// Creates `files` (relative paths; a trailing `/` makes a folder) in a fresh repo folder.
  func repo(_ name: String, _ files: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "dispatch-init-\(UUID().uuidString)/\(name)")
    for (path, content) in files {
      let url = root.appending(path: path)
      if path.hasSuffix("/") {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      } else {
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
      }
    }
    return root
  }

  @Test func plainXcodeProjectNeedsOnlyAppAndKind() throws {
    let root = try repo("Posta", [
      "Posta.xcodeproj/": "", "scripts/ExportOptions.plist": "", "CHANGELOG.md": "",
      "scripts/release.sh": #"readonly SCHEME="Posta"\#nreadonly CASK_PATH="$TAP_DIR/Casks/posta.rb""#,
    ])
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let result = try Initializer.detect(repoRoot: root)
    #expect(result.config == AppConfig(app: "Posta", build: .init(kind: .xcodeproj)))
  }

  @Test func xcodegenInASubfolder() throws {
    let root = try repo("Correctify", [
      "Correctify/project.yml": "", "Correctify/Correctify.xcodeproj/": "",
      "Correctify/scripts/ExportOptions.plist": "", "CHANGELOG.md": "",
      "Correctify/scripts/release.sh": #"readonly SCHEME="Correctify""#,
    ])
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let config = try Initializer.detect(repoRoot: root).config
    #expect(config.build.kind == .xcodegen)
    #expect(config.build.project == "Correctify/Correctify.xcodeproj")
    #expect(config.build.exportOptions == "Correctify/scripts/ExportOptions.plist")
    #expect(config.changelog == nil)
  }

  @Test func newAppWithoutReleaseScriptGetsNotes() throws {
    let root = try repo("Harbor", ["Harbor.xcodeproj/": ""])
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    let result = try Initializer.detect(repoRoot: root)
    #expect(result.config == AppConfig(app: "Harbor", build: .init(kind: .xcodeproj)))
    #expect(result.notes.contains { $0.contains("No scripts/release.sh") })
    #expect(result.notes.contains { $0.contains("ExportOptions.plist does not exist") })
    #expect(result.notes.contains { $0.contains("No CHANGELOG.md") })
  }

  @Test func emptyFolderCannotBeDetected() throws {
    let root = try repo("Empty", ["README.md": ""])
    defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    #expect(throws: InitError.self) { try Initializer.detect(repoRoot: root) }
  }

  @Test func encodedConfigRoundTrips() throws {
    let config = AppConfig(
      app: "NativeKeys", build: .init(kind: .xcodegen, project: "Native.xcodeproj", scheme: "Native"),
      notaryProfile: "Native-notary")
    let data = try Initializer.encode(config)
    #expect(try AppConfig.decode(data) == config)
    #expect(String(decoding: data, as: UTF8.self).hasSuffix("}\n"))
  }
}
