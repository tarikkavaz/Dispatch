import ArgumentParser
import DispatchCore
import Foundation

@main
struct DispatchCommand: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dispatch",
    abstract: "Archive, sign, notarize, staple, package and publish a Mac app.",
    discussion: "Run it from the root of an app repository that holds a dispatch.json.",
    version: "0.1.0",
    subcommands: [Init.self, Check.self, SetupNotary.self, Release.self, Publish.self]
  )
}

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
      config = try AppConfig.decode(data)
    } else {
      config = try AppConfig.load(repoRoot: root)
    }
    return try ResolvedConfig(
      config: config, repoRoot: root, environment: ProcessInfo.processInfo.environment)
  }
}

extension DispatchCommand {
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
      print("Notary profile: \(config.notaryProfile)")
      print("Sparkle tools: \(result.sparkleBin.path(percentEncoded: false))")
      print("Upload target: \(config.uploadTarget)")
      print("Appcast: \(config.appcastURL)")
      if let feed = config.feedURL { print("latest.json: \(feed)") }
      print("Cask: \(config.caskPath.path(percentEncoded: false))")
      print("DMG: \(config.makeDMG ? "yes" : "no")")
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

    func run() throws {
      let config = try repo.resolvedConfig()
      let options = ReleaseOptions(
        allowDirty: allowDirty, upload: !noUpload, resume: resume, dmg: !noDmg,
        reveal: !noReveal)
      _ = try ReleasePipeline(config: config).run(options)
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
      _ = try ResolvedConfig(config: result.config, repoRoot: root)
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
