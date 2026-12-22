import ArgumentParser
import DispatchCore
import Foundation

@main
struct DispatchCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dispatch",
    abstract: "Archive, sign, notarize, staple, package and publish a Mac app.",
    discussion: "Run it from the root of an app repository that holds a dispatch.json.",
    version: DispatchVersion.current,
    subcommands: [
      Setup.self, Init.self, Check.self, SetupNotary.self, Cask.self, Bump.self, DMGLayout.self,
      Release.self, Publish.self, AppStore.self,
    ]
  )
}

extension VersionBump.Part: ExpressibleByArgument {}

/// Options every subcommand that works on an app repository shares.
struct RepoOptions: ParsableArguments {
  @Option(name: .customLong("repo"), help: "The app repository. Default: the current directory.")
  var repoPath: String?

  @Option(name: .customLong("config"), help: "The config file. Default: dispatch.json in the repository.")
  var configPath: String?

  func resolvedConfig() throws -> ResolvedConfig {
    let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
    let root = URL(filePath: repoPath ?? ".", directoryHint: .isDirectory, relativeTo: cwd)
      .standardizedFileURL
    let config: AppConfig
    if let configPath {
      let url = URL(filePath: configPath, relativeTo: cwd)
      guard let data = FileManager.default.contents(atPath: url.path(percentEncoded: false)) else {
        throw ConfigError.notFound(url.path(percentEncoded: false))
      }
      config = try ConfigError.in(url.path(percentEncoded: false)) { try AppConfig.decode(data) }
    } else {
      config = try AppConfig.load(repoRoot: root)
    }
    let environment = ProcessInfo.processInfo.environment
    return try ResolvedConfig(
      config: config, repoRoot: root, environment: environment,
      user: try UserConfig.load(environment: environment))
  }
}

extension DispatchCommand {
  struct Setup: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Write the user config: signing identity, upload server and Homebrew tap.",
      discussion: """
        The file is ~/.config/dispatch/config.json, or the path in DISPATCH_CONFIG. Every value \
        not given as an option is asked for; an existing config supplies the suggestions.
        """)

    @Option(help: "Developer ID Application identity. Default: the one in the Keychain.")
    var signingIdentity: String?
    @Option(help: "SSH host or ~/.ssh/config alias that rsync uploads to.")
    var uploadHost: String?
    @Option(help: "Folder on the upload host that holds one folder per app.")
    var uploadRoot: String?
    @Option(help: "Public address of that folder, such as https://downloads.example.com.")
    var publicBaseURL: String?
    @Option(help: "Homebrew tap checkout whose casks releases bump. Pass \"\" for none.")
    var tapDir: String?
    @Flag(help: "Overwrite an existing user config.")
    var force = false
    @Flag(help: "Print the config instead of writing it.")
    var print = false

    func run() throws {
      let url = UserConfig.url(environment: ProcessInfo.processInfo.environment)
      let path = url.path(percentEncoded: false)
      let exists = FileManager.default.fileExists(atPath: path)
      if exists && !force && !self.print {
        throw ValidationError("\(path) already exists. Pass --force to replace it.")
      }
      let current = exists ? try? UserConfig.load() : nil

      let identities = try SystemCommandRunner().checked(
        "security", ["find-identity", "-v", "-p", "codesigning"])
      let identity = try signingIdentity
        ?? Self.pickIdentity(
          UserConfig.developerIDs(inFindIdentityOutput: identities), current: current?.signingIdentity)
      let host = try uploadHost
        ?? Self.ask(
          "SSH host or alias to upload to (empty if every app uses GitHub Releases)",
          suggestion: current?.uploadHost, allowEmpty: true)
      var root: String?
      var base: String?
      if !host.isEmpty {
        root = try uploadRoot
          ?? Self.ask("Folder on \(host) that holds one folder per app", suggestion: current?.uploadRoot)
        base = try publicBaseURL
          ?? Self.ask("Public address of that folder", suggestion: current?.publicBaseURL)
      }
      let tap = try tapDir
        ?? Self.ask(
          "Homebrew tap checkout (empty for none)", suggestion: current?.tapDir, allowEmpty: true)

      var config = UserConfig(
        signingIdentity: identity, uploadHost: host.isEmpty ? nil : host, uploadRoot: root,
        publicBaseURL: base, tapDir: tap.isEmpty ? nil : Self.homeRelative(tap))
      // Keep what setup does not ask for.
      config.teamID = current?.teamID
      config.notaryKey = current?.notaryKey
      config.sparkleKeyFile = current?.sparkleKeyFile.map(Self.homeRelative)
      if let key = config.notaryKey { config.notaryKey?.path = Self.homeRelative(key.path) }
      config.appStoreKey = current?.appStoreKey
      if let key = config.appStoreKey { config.appStoreKey?.path = Self.homeRelative(key.path) }
      _ = try config.resolvedTeamID()
      let data = try config.encoded()
      if self.print {
        FileHandle.standardOutput.write(data)
        return
      }
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      Swift.print("Wrote \(path).")
      Swift.print("Next: run `dispatch check` in an app repository.")
    }

    static func pickIdentity(_ found: [String], current: String?) throws -> String {
      if let current, found.contains(current) || found.isEmpty {
        return try ask("Signing identity", suggestion: current)
      }
      switch found.count {
      case 0:
        Swift.print("No Developer ID Application identity found in the Keychain.")
        return try ask("Signing identity", suggestion: nil)
      case 1:
        return try ask("Signing identity", suggestion: found[0])
      default:
        for (index, name) in found.enumerated() { Swift.print("  \(index + 1)) \(name)") }
        let answer = try ask("Signing identity, by number", suggestion: "1")
        guard let number = Int(answer), found.indices.contains(number - 1) else {
          throw ValidationError("No identity number \(answer).")
        }
        return found[number - 1]
      }
    }

    /// Asks on standard input. An empty answer, or no input at all, takes the suggestion.
    static func ask(_ prompt: String, suggestion: String?, allowEmpty: Bool = false) throws -> String {
      let hint = suggestion.map { " [\($0)]" } ?? ""
      Swift.print("\(prompt)\(hint): ", terminator: "")
      guard let line = readLine() else {
        Swift.print("")
        if let suggestion { return suggestion }
        if allowEmpty { return "" }
        throw ValidationError("No answer for \"\(prompt)\". Pass it as an option instead.")
      }
      let answer = line.trimmingCharacters(in: .whitespaces)
      if !answer.isEmpty { return answer }
      if let suggestion { return suggestion }
      if allowEmpty { return "" }
      return try ask(prompt, suggestion: suggestion, allowEmpty: allowEmpty)
    }

    /// Writes a path under the home folder as `~/...`, so the file is the same on other Macs.
    static func homeRelative(_ path: String) -> String {
      let home = NSHomeDirectory()
      return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
  }

  struct Check: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check the release prerequisites without building.")

    @OptionGroup var repo: RepoOptions

    func run() throws {
      let config = try repo.resolvedConfig()
      let result = try Preflight(config: config, runner: SystemCommandRunner())
        .run(upload: true, generateProject: false)
      print("Release prerequisites are ready.")
      print("App: \(config.appName) \(result.info.version) (\(result.info.buildNumber)), \(config.buildKind.rawValue)")
      print("Minimum macOS: \(result.info.minimumSystemVersion) (cask \(result.macOSSymbol))")
      let archs = Signing.requiredArchitectures(forDeploymentTarget: result.info.minimumSystemVersion)
      print("Required architectures: \(archs.joined(separator: ", "))")
      switch result.sandbox {
      case .notRequired: print("App Sandbox: not required (\"sandbox\": false)")
      case .inBuildSettings: print("App Sandbox: on in the build settings, checked again after the build")
      case .afterBuild: print("App Sandbox: required, checked after the build")
      }
      print("Signing identity: \(config.signingIdentity)")
      print("Notarization: \(config.notaryAuth.summary)")
      if let keyFile = config.sparkleKeyFile {
        print("Sparkle key: \(keyFile.path(percentEncoded: false))")
      }
      print("Sparkle tools: \(result.sparkleBin?.path(percentEncoded: false) ?? "not used (\"sparkle\": false)")")
      print("Upload target: \(config.uploadTarget)")
      print("Appcast: \(config.appcastURL ?? "none, latest.json is the release record")")
      if let feed = config.feedURL { print("latest.json: \(feed)") }
      print("Cask: \(config.caskPath?.path(percentEncoded: false) ?? "none (no tap in the user config)")")
      print("DMG: \(config.makeDMG ? "yes" : "no")")
      if let store = config.appStore {
        let key = config.appStoreKey.map { "API key \($0.keyID)" } ?? "no API key (appStoreKey)"
        print("App Store: scheme \(store.scheme), profile \(store.profile), \(key)")
        for (bundleID, profile) in store.extensionProfiles.sorted(by: { $0.key < $1.key }) {
          print("App Store extension: \(bundleID), profile \(profile)")
        }
      }
    }
  }

  struct AppStore: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "appstore",
      abstract: "Build, validate and upload the Mac App Store package.",
      discussion: """
        Needs "appStore" in dispatch.json and an App Store Connect API key (appStoreKey, else \
        notaryKey) in the user config. Archives the store scheme, exports a package signed with \
        Apple Distribution and the Mac App Store profile, checks that Sparkle is gone and the \
        sandbox is on, validates it with App Store Connect and uploads it. Builds go to \
        build/appstore. The direct release is not touched.
        """)

    @OptionGroup var repo: RepoOptions
    @Flag(help: "Build even when the Git worktree has changes.")
    var allowDirty = false
    @Flag(help: "Build, check and validate, but do not upload.")
    var noUpload = false

    func run() throws {
      let config = try repo.resolvedConfig()
      _ = try AppStorePipeline(config: config)
        .run(AppStoreOptions(allowDirty: allowDirty, upload: !noUpload))
    }
  }

  struct SetupNotary: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "setup-notary",
      abstract: "Store the app's notary profile in the Keychain.")

    @OptionGroup var repo: RepoOptions
    @Argument(help: "Your Apple ID. The app-specific password is asked for securely.")
    var appleID: String

    func run() throws {
      let config = try repo.resolvedConfig()
      print("Creating Keychain profile \(config.notaryProfile) for team \(config.teamID).")
      print("Use an app-specific password when prompted.")
      try SystemCommandRunner().checked(
        "xcrun",
        [
          "notarytool", "store-credentials", config.notaryProfile, "--apple-id", appleID,
          "--team-id", config.teamID,
        ], mode: .stream)
    }
  }

  struct Release: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Build, notarize and publish the version in the project's build settings.")

    @OptionGroup var repo: RepoOptions
    @Flag(help: "Release even when the Git worktree has changes.")
    var allowDirty = false
    @Flag(help: "Build and package, but upload nothing and leave the cask alone.")
    var noUpload = false
    @Flag(help: "Continue the newest export of this version at notarization.")
    var resume = false
    @Flag(help: "Skip the DMG for this release.")
    var noDmg = false
    @Flag(help: "Do not reveal the final ZIP in Finder at the end.")
    var noReveal = false
    @Flag(help: "Push the tap after the cask commit.")
    var pushTap = false
    @Flag(help: "Tag the released commit v<version> and push the tag.")
    var tag = false
    @Option(help: "Sparkle channel, such as beta: only installs that opt in see the release.")
    var channel: String?

    func run() throws {
      let config = try repo.resolvedConfig()
      let options = ReleaseOptions(
        allowDirty: allowDirty, upload: !noUpload, resume: resume, dmg: !noDmg,
        reveal: !noReveal, pushTap: pushTap, tag: tag, channel: channel)
      _ = try ReleasePipeline(config: config).run(options)
    }
  }

  struct Bump: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Raise the version and build number and add the changelog heading.",
      discussion: """
        Edits project.yml, project.pbxproj or the Info.plist, and CHANGELOG.md. Commits nothing: \
        write the changelog bullets, review, commit, then run `dispatch release`.
        """)

    @OptionGroup var repo: RepoOptions
    @Argument(help: "major, minor, patch, or build (the build number only).")
    var part: VersionBump.Part = .patch
    @Option(help: "Set this marketing version instead of computing it.")
    var version: String?
    @Option(help: "Set this build number instead of adding one.")
    var build: String?

    func run() throws {
      let config = try repo.resolvedConfig()
      let result = try VersionBumper(config: config).run(part: part, version: version, build: build)
      print("\(config.appName): \(result.oldVersion) (\(result.oldBuild)) -> \(result.version) (\(result.build))")
      print("Edited: \(result.edited.joined(separator: ", "))")
      if !result.otherMentions.isEmpty {
        print("These tracked files still contain \(result.oldVersion); check whether they need it too:")
        for file in result.otherMentions { print("  \(file)") }
      }
      print("Next: write the bullets under ## [\(result.version)] in CHANGELOG.md, commit, then `dispatch release`.")
    }
  }

  struct Cask: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Write a new Homebrew cask for the app into the tap.",
      discussion: """
        For an app the tap has no cask for yet. Version and sha256 are placeholders: the first \
        `dispatch release` fills them in and commits the file. Review the zap paths first.
        """)

    @OptionGroup var repo: RepoOptions
    @Option(help: "One-line description of the app, for `desc`.")
    var desc: String
    @Option(help: "The app's web page. Default: its download folder.")
    var homepage: String?
    @Flag(help: "Print the cask instead of writing it.")
    var print = false
    @Flag(help: "Replace an existing cask.")
    var force = false

    func run() throws {
      let config = try repo.resolvedConfig()
      let creator = CaskCreator(config: config)
      let template = try creator.template(description: desc, homepage: homepage)
      if self.print {
        Swift.print(template.render(), terminator: "")
        return
      }
      let path = try creator.write(template, force: force).path(percentEncoded: false)
      Swift.print("Wrote \(path). Check it with `brew style`, then the next `dispatch release` fills in version and sha256 and commits it.")
    }
  }

  struct DMGLayout: ParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "dmg-layout",
      abstract: "Arrange the DMG window in Finder once and save the layout for every release.",
      discussion: """
        Builds a writable DMG with the newest built app (or a placeholder), the Applications link \
        and the dmgBackground image, and opens it in Finder. Arrange it, close the window, press \
        Enter: the .DS_Store is saved to the dmgLayout path (default dmg/DS_Store). Add \
        "dmgLayout" to dispatch.json and commit the file.
        """)

    @OptionGroup var repo: RepoOptions
    @Option(help: "Where to save the layout, relative to the repository. Default: dispatch.json's dmgLayout, else dmg/DS_Store.")
    var output: String?

    func run() throws {
      var config = try repo.resolvedConfig()
      let runner = SystemCommandRunner()
      let fm = FileManager.default
      let target = output.map { config.repoRoot.appending(path: $0) }
        ?? config.dmgLayoutPath ?? config.repoRoot.appending(path: "dmg/DS_Store")
      // Stage without the old layout, so the window starts plain.
      config.dmgLayoutPath = nil

      let work = fm.temporaryDirectory.appending(path: "dispatch-dmg-layout-\(UUID().uuidString)")
      defer { try? fm.removeItem(at: work) }
      let staging = work.appending(path: "staging")
      let built = (try? fm.contentsOfDirectory(
        at: config.releasesRoot, includingPropertiesForKeys: nil))?
        .map { $0.appending(path: "export/\(config.appName).app") }
        .filter { fm.fileExists(atPath: $0.path(percentEncoded: false)) }
        .sorted { $0.path() > $1.path() }.first
      let app: URL
      if let built {
        app = built
      } else {
        app = work.appending(path: "placeholder/\(config.appName).app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        Swift.print("No built app yet: a placeholder with the app's name stands in for it.")
      }
      try ReleasePipeline.stageDMG(app: app, into: staging, config: config, runner: runner)

      let image = work.appending(path: "layout.dmg")
      try runner.checked(
        "diskutil",
        [
          "image", "create", "from", "--format", "UDRW", "--volumeName", config.appName,
          staging.path(percentEncoded: false), image.path(percentEncoded: false),
        ])
      let mount = work.appending(path: "mount")
      try fm.createDirectory(at: mount, withIntermediateDirectories: true)
      try runner.checked(
        "diskutil",
        ["image", "attach", "--mountPoint", mount.path(percentEncoded: false), image.path(percentEncoded: false)])
      defer { _ = try? runner.run("diskutil", ["unmount", "force", mount.path(percentEncoded: false)], mode: .silent) }
      _ = try runner.run("open", [mount.path(percentEncoded: false)], mode: .silent)

      Swift.print("""
        The DMG window is open in Finder. Set it up as users should see it:
          1. View > as Icons, then View > Show View Options (Command-J): icon size, and
             Background: Picture. Press Command-Shift-. to see .background, drag its image in.
          2. Drag the app and Applications into place, size the window, hide the toolbar.
          3. Close the window so Finder saves the layout.
        Then press Enter here (Control-C cancels).
        """)
      _ = readLine()
      let store = mount.appending(path: ".DS_Store")
      guard fm.fileExists(atPath: store.path(percentEncoded: false)) else {
        throw ValidationError("Finder wrote no layout. Change a view option, close the window and run it again.")
      }
      try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? fm.removeItem(at: target)
      try fm.copyItem(at: store, to: target)
      let relative = target.path(percentEncoded: false)
        .replacingOccurrences(of: config.repoRoot.path(percentEncoded: false), with: "")
      Swift.print("Saved \(relative). Set \"dmgLayout\": \"\(relative)\" in dispatch.json if it is not there, and commit it with the background.")
    }
  }

  struct Publish: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Publish a release folder that was already built, without building again.",
      discussion: """
        Finishes a release that stopped during the upload, or publishes one built with \
        `release --no-upload`. Skips what is already served and can be run again.
        """)

    @OptionGroup var repo: RepoOptions
    @Option(help: "The release folder. Default: the newest one for the project's current version.")
    var release: String?

    func run() throws {
      let config = try repo.resolvedConfig()
      let publish = PublishExisting(config: config)
      let folder: URL
      if let release {
        let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        folder = URL(filePath: release, directoryHint: .isDirectory, relativeTo: cwd).standardizedFileURL
      } else {
        let info = try Preflight(config: config, runner: SystemCommandRunner())
          .versionInfo(generateProject: false)
        guard let newest = publish.newestRelease(for: info) else {
          throw PipelineError.nothingToResume(ReleaseDirectory.baseName(app: config.appName, info: info))
        }
        folder = newest
      }
      _ = try publish.run(releaseDir: folder)
    }
  }

  struct Init: ParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Write a starting dispatch.json by detecting the build style.")

    @Option(name: .customLong("repo"), help: "The app repository. Default: the current directory.")
    var repoPath: String?
    @Flag(help: "Print the config instead of writing dispatch.json.")
    var print = false
    @Flag(help: "Overwrite an existing dispatch.json.")
    var force = false

    func run() throws {
      let cwd = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
      let root = URL(filePath: repoPath ?? ".", directoryHint: .isDirectory, relativeTo: cwd)
        .standardizedFileURL
      let result = try Initializer.detect(repoRoot: root)
      // Resolving catches a config Dispatch could not use before it is written.
      _ = try ResolvedConfig(config: result.config, repoRoot: root, user: try UserConfig.load())
      let data = try Initializer.encode(result.config)

      let runner = SystemCommandRunner()
      var notes = result.notes
      let ignored = try runner.run(
        "git", ["-C", root.path(percentEncoded: false), "check-ignore", "-q", "build/releases/x"],
        mode: .silent)
      if !ignored.succeeded {
        notes.append("build/ is not in .gitignore. Add it, or the release folders make the worktree dirty.")
      }

      if self.print {
        FileHandle.standardOutput.write(data)
      } else {
        let target = root.appending(path: AppConfig.fileName)
        let path = target.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: path) && !force { throw InitError.exists(path) }
        try data.write(to: target, options: .atomic)
        Console.info("Wrote \(path)")
      }
      for note in notes { Console.info("note: \(note)") }
    }
  }
}
