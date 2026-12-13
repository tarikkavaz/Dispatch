import Foundation

@testable import DispatchCore

extension UserConfig {
  /// A neutral user config for tests.
  static let fixture = UserConfig(
    signingIdentity: "Developer ID Application: Jane Appleseed (ABCDE12345)",
    uploadHost: "example.com", uploadRoot: "casks", publicBaseURL: "https://casks.example.com",
    tapDir: "/Users/test/homebrew-tap")
}
