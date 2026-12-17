import Foundation

public enum OutputMode: Sendable, Equatable {
  /// The tool writes straight to the terminal (long builds, interactive prompts).
  case stream
  /// Like `stream`, with standard input from `/dev/null`. `altool` waits on an inherited standard
  /// input that is not a terminal and never finishes.
  case streamWithoutInput
  /// Standard output is captured, standard error still reaches the terminal.
  case capture
  /// Standard output and standard error are captured together (`codesign -dv` prints to stderr).
  case captureMerged
  /// Both are discarded; only the exit status counts.
  case silent
}

public struct CommandResult: Sendable, Equatable {
  public var status: Int32
  public var output: String

  public init(status: Int32, output: String = "") {
    self.status = status
    self.output = output
  }

  public var succeeded: Bool { status == 0 }
}

/// Runs external tools. The pipeline only talks to this protocol, so tests can stand in a fake.
public protocol CommandRunning: Sendable {
  func run(_ tool: String, _ arguments: [String], in directory: URL?, mode: OutputMode) throws
    -> CommandResult
  func isAvailable(_ tool: String) -> Bool
}

extension CommandRunning {
  public func run(_ tool: String, _ arguments: [String], mode: OutputMode = .capture) throws
    -> CommandResult
  {
    try run(tool, arguments, in: nil, mode: mode)
  }

  /// Runs the tool and throws when it exits with a non-zero status.
  @discardableResult
  public func checked(
    _ tool: String, _ arguments: [String], in directory: URL? = nil, mode: OutputMode = .capture
  ) throws -> String {
    let result = try run(tool, arguments, in: directory, mode: mode)
    guard result.succeeded else {
      throw PipelineError.commandFailed(
        ([tool] + arguments).joined(separator: " "), result.status, result.output)
    }
    return result.output
  }
}

/// Runs tools with `Process`, finding them on `PATH` through `/usr/bin/env`.
public struct SystemCommandRunner: CommandRunning {
  public init() {}

  public func run(_ tool: String, _ arguments: [String], in directory: URL?, mode: OutputMode)
    throws -> CommandResult
  {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = [tool] + arguments
    if let directory { process.currentDirectoryURL = directory }
    let pipe = Pipe()
    switch mode {
    case .stream:
      break
    case .streamWithoutInput:
      process.standardInput = FileHandle.nullDevice
    case .capture:
      process.standardOutput = pipe
    case .captureMerged:
      process.standardOutput = pipe
      process.standardError = pipe
    case .silent:
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
    }
    try process.run()
    var data = Data()
    if mode == .capture || mode == .captureMerged {
      // Read before waiting, or a tool that fills the pipe buffer would block forever.
      data = pipe.fileHandleForReading.readDataToEndOfFile()
    }
    process.waitUntilExit()
    return CommandResult(
      status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
  }

  public func isAvailable(_ tool: String) -> Bool {
    if tool.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: tool) }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
    return path.split(separator: ":").contains {
      FileManager.default.isExecutableFile(atPath: "\($0)/\(tool)")
    }
  }
}

/// Progress lines, written unbuffered so they stay in order with the tools' own output.
public enum Console {
  public static func step(_ message: String) {
    FileHandle.standardOutput.write(Data("==> \(message)\n".utf8))
  }

  public static func info(_ message: String) {
    FileHandle.standardOutput.write(Data("\(message)\n".utf8))
  }

  public static func warn(_ message: String) {
    FileHandle.standardError.write(Data("warning: \(message)\n".utf8))
  }
}
