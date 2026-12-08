# Changelog

## [Unreleased]

- Package skeleton: `dispatch` CLI with `check`, `setup-notary`, `release` and `init` commands (only `check` works so far, and only prints the resolved config).
- `dispatch.json` config with strict key checking and the defaults the per-app release scripts used.
- Changelog to Sparkle HTML, `latest.json`, appcast and cask edit, matching the release scripts' output.
- `dispatch check` runs the release prerequisites: tools, signing identity, notary profile, Sparkle tools and key, version, changelog, Homebrew macOS symbol and tap.
- `dispatch setup-notary <apple-id>` stores the app's notary profile.
- `dispatch release --no-upload` builds (Xcode project, XcodeGen or the app's own script), verifies signature, hardened runtime and architectures, notarizes, staples, zips and writes `latest.json` and `appcast.xml`. `--resume` continues at notarization.
- `--config <file>` reads a config from outside the repository.
