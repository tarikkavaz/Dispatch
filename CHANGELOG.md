# Changelog

## [Unreleased]
- Package skeleton: `dispatch` CLI with `check`, `setup-notary`, `release` and `init` commands (only `check` works so far, and only prints the resolved config).
- `dispatch.json` config with strict key checking and the defaults the per-app release scripts used.
- Changelog to Sparkle HTML, `latest.json`, appcast and cask edit, matching the release scripts' output.
- `dispatch check` runs the release prerequisites: tools, signing identity, notary profile, Sparkle tools and key, version, changelog, Homebrew macOS symbol and tap.
- `dispatch setup-notary <apple-id>` stores the app's notary profile.
- `dispatch release --no-upload` builds (Xcode project, XcodeGen or the app's own script), verifies signature, hardened runtime and architectures, notarizes, staples, zips and writes `latest.json` and `appcast.xml`. `--resume` continues at notarization.
- `--config <file>` reads a config from outside the repository.
- `dispatch release` publishes: uploads the ZIP, `latest.json` and `appcast.xml` with a read-back of each feed, uploads `<App>-latest.zip`, and bumps and commits the cask in the tap.
- A release refuses, before building, a version the appcast already serves or an older one.
- `--no-reveal` skips revealing the final ZIP in Finder.
- `dispatch init` writes `dispatch.json` from the project files and the values in an existing `scripts/release.sh`. `--print` previews it, `--force` overwrites.
- `dispatch publish` publishes an already built release folder: finishes a stopped upload or a `--no-upload` build, skips what is already served, refuses other bytes of a served version. Safe to run twice.
- `test` in `dispatch.json` runs a command (such as `swift test`) before the build; `dispatch init` takes it from the release script.
- A `script` build gets `SIGN_IDENTITY` exported as the Developer ID identity.
- A tap under `/private` (for example `/private/tmp`) is no longer rejected as "inside another Git repository".
- Quieter uploads: no SSH terminal warning, no curl error for an appcast that does not exist yet.
- `xcodegen generate` runs in the folder that holds `project.yml`, so a project in a subfolder works.
- A signed, notarized and stapled DMG with an `/Applications` link, uploaded as `<App>-<version>.dmg` and `<App>-latest.dmg` for website downloads.
- `check` and `release` fail when the app does not turn on the App Sandbox. `"sandbox": false` in `dispatch.json` opts out for an app that is unsandboxed by decision.
- The DMG is made with `diskutil image create from` (APFS, UDZO) instead of the deprecated `hdiutil create`.
- User config at `~/.config/dispatch/config.json` (or `DISPATCH_CONFIG`) holds the signing identity, upload host and folder, public URL and tap, instead of built-in values. `dispatch setup` writes it; `config.example.json` shows the keys; `scripts/install.sh` builds, links and runs setup.
- The Homebrew tap is optional: without `tapDir`, releases skip the tap check and the cask bump.
- Config errors name the file they come from.
- `scripts/bootstrap.sh` installs or updates Dispatch in one command (`curl ... | sh`): downloads the source tarball, builds, installs the binary, runs `dispatch setup` when needed.
- `dispatch-release` agent skill (release steps, failure table, new-app setup), linked into `~/.claude/skills` and `~/.codex/skills` by both install scripts.
- `check` fails when the app's hand-written Info.plist has no `CFBundleExecutable`, instead of the release stopping after the export.
- MIT license. The README lists the requirements and shows a Developer ID `ExportOptions.plist`; examples and test fixtures use neutral names.
