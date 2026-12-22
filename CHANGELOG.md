# Changelog

## [Unreleased]

- `dispatch appstore` builds, validates and uploads an app's Mac App Store package: the `appStore` block in `dispatch.json` names the store scheme and provisioning profile, `appStoreKey` in the user config (else `notaryKey`) is the App Store Connect API key. It archives the store scheme, refuses a build that still contains Sparkle or is not sandboxed, warns about temporary exceptions, exports with manual signing (an App Manager key may not use cloud signing), checks both signatures, runs `altool --validate-app` and uploads. `--no-upload` stops after validation. Store builds go to `build/appstore`. `check` prints the store settings.
- `appStore.extensionProfiles` maps each embedded extension's bundle ID to its Mac App Store profile, so apps with a widget or other extension can be exported with manual signing.

## [0.4.0] - 2026-12-13

- GitHub Releases as an upload target: `"github": "owner/repo"` in `dispatch.json`. Dispatch fills a draft release `v<version>` with the ZIP, DMG, feeds and `-latest` copies, publishes it, and reads the feeds back from `releases/latest/download`. The user config's server keys are now optional.
- `release --channel beta` publishes a Sparkle channel release: the appcast keeps one item per channel, the version guard compares within the channel, and `latest.json`, the `-latest` copies and the cask stay on the default-channel release. `publish` reads the channel from the built appcast.
- Styled DMG: `dmgBackground` and `dmgLayout` in `dispatch.json`, and `dispatch dmg-layout`, which opens a writable DMG in Finder to arrange once and saves its `.DS_Store`. Releases with a layout build a writable image, add the layout and convert it, because `diskutil image create from <folder>` drops `.DS_Store` files.
- `dispatch setup --force` keeps `teamID`, `notaryKey` and `sparkleKeyFile`, which it does not ask for.

## [0.3.0] - 2026-12-13

- Notarize with an App Store Connect API key (`notaryKey` in the user config, or `NOTARY_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER`) instead of a Keychain profile, and sign for Sparkle with a key file (`sparkleKeyFile` or `SPARKLE_KEY_FILE`) instead of the login Keychain. `check` verifies both files and that `notarytool` accepts the key.
- With an API key, `xcodebuild` archive and export sign in with it (`-authenticationKeyPath`), so automatic signing works without an Apple account in Xcode.
- `docs/ci-release.md` and `docs/release-workflow.yml`: an example GitHub Actions release workflow.

## [0.2.0] - 2026-12-13

- `"sparkle": false` in `dispatch.json` releases an app without Sparkle: no Sparkle tools or key, no appcast. `latest.json` gets the ZIP's `url` and `sha256` and becomes the release record that the version guard and `dispatch publish` read. Sparkle apps' files are unchanged.
- `dispatch bump [major|minor|patch|build]` raises the marketing version and build number in `project.yml`, `project.pbxproj` or the Info.plist, adds the changelog heading, regenerates XcodeGen projects and lists other files that still contain the old version. `--version` and `--build` set exact values.
- `release --push-tap` pushes the tap after the cask commit; `--tag` tags `v<version>` and pushes the tag.
- `dispatch cask --desc "..."` writes a new cask into the tap from the project's settings (bundle ID, minimum macOS, `auto_updates` for Sparkle apps, zap paths). The first release fills in version and sha256 and commits it.

## [0.1.0] - 2026-12-13

First public release.

- `dispatch release`: archive (Xcode project, XcodeGen or the app's own build script), Developer ID signing, checks for the hardened runtime, App Sandbox, `CFBundleVersion` and required architectures (universal below macOS 27, `arm64` from 27), notarization and stapling, ZIP, a signed and notarized DMG, Sparkle signature and appcast, `latest.json`.
- Publishing over rsync with a read-back of each feed, `<App>-latest.zip` and `<App>-latest.dmg` for website links, and a path-limited cask bump in a Homebrew tap. A version the appcast already serves is refused before the build.
- `dispatch check` runs every prerequisite without building: tools, identity, notary profile, Sparkle tools and key, version, changelog, sandbox, `CFBundleExecutable`, tap.
- `dispatch publish` finishes a release that stopped during the upload, or publishes a `release --no-upload` build. Safe to run twice.
- `--resume` continues at notarization, `--no-upload`, `--no-dmg`, `--no-reveal`, `--allow-dirty`.
- `dispatch init` writes `dispatch.json` from the project files and an existing release script. `dispatch setup` writes the user config (`~/.config/dispatch/config.json`) with the signing identity, upload server and tap. `dispatch setup-notary` stores the notary profile.
- `dispatch.json` and the user config have strict keys and JSON schemas in `schema/`.
- One-command install (`scripts/bootstrap.sh`), `scripts/install.sh` for clones, and the `dispatch-release` agent skill for Claude Code and Codex.
