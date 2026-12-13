# Dispatch

One release CLI for Mac apps distributed outside the App Store: archive, sign, notarize, staple, ZIP and DMG, Sparkle appcast, upload over rsync to your own server, and an optional Homebrew cask bump.

## Install

```sh
sh scripts/install.sh
```

It builds a release binary, links it to `~/.local/bin/dispatch` (`BIN_DIR` changes the folder) and runs `dispatch setup` when there is no user config yet. Run it again after a pull to rebuild.

## User config

Values shared by all your apps live in `~/.config/dispatch/config.json` (`DISPATCH_CONFIG` sets another path), never in an app repository. `dispatch setup` writes it: it finds the Developer ID Application identity in the Keychain and asks for the rest. `dispatch setup --force` changes it, `--print` only shows it. See [`config.example.json`](config.example.json).

| Key | Default | Meaning |
| --- | --- | --- |
| `signingIdentity` | required | `Developer ID Application: Name (TEAMID)` |
| `teamID` | from the identity | Team for `notarytool` |
| `uploadHost` | required | SSH host or `~/.ssh/config` alias rsync uploads to |
| `uploadRoot` | required | Folder on that host with one folder per app |
| `publicBaseURL` | required | Public address of `uploadRoot` |
| `tapDir` | none | Homebrew tap checkout; without it releases leave Homebrew alone. `~` is expanded |

Unknown keys are an error. Without the file, every command except `setup` stops and points to `dispatch setup`.

## Use

Run from the root of an app repository that holds a `dispatch.json`:

```sh
dispatch setup                       # once per Mac: the user config
dispatch init                        # write dispatch.json (--print to preview)
dispatch check                       # prerequisites, builds nothing
dispatch setup-notary <apple-id>     # once per app and Mac
dispatch release                     # the full pipeline
dispatch release --no-upload         # build and package only
dispatch release --resume            # continue at notarization
dispatch publish                     # publish an already built release folder
```

`dispatch publish` uploads the newest release folder of the current version (or `--release <folder>`) without building again. It finishes a release that stopped during the upload, or publishes one built with `release --no-upload`. It compares the folder's appcast with the served one: same version and signature means the feeds are out and only the latest copies, the DMG and the cask are done; same version with another signature, or a newer version, is refused. Running it twice is safe.

## dispatch.json

Only `app` and `build.kind` are required. Unknown keys are an error.

`dispatch init` writes it for you. It detects the build style from the project files and carries over the scheme, project, notary profile, cask and feed folder from an existing `scripts/release.sh` (at the root or one folder down, as in Correctify). It writes only values that differ from the defaults, and notes what is missing (export options, changelog, a `build/` ignore rule).

```json
{
  "app": "Posta",
  "build": { "kind": "xcodeproj" }
}
```

| Key | Default | Meaning |
| --- | --- | --- |
| `app` | required | App name, as in `Posta.app` |
| `build.kind` | required | `xcodeproj`, `xcodegen` or `script` |
| `build.project` | `<app>.xcodeproj` | Xcode project (`xcodeproj`, `xcodegen`) |
| `build.scheme` | app name | Scheme to archive |
| `build.exportOptions` | `scripts/ExportOptions.plist` | Developer ID export options |
| `build.command` | none | `script`: build command, run with `/bin/sh -c` from the repo root |
| `build.appPath` | none | `script`: the built `.app` |
| `build.infoPlist` | none | `script`: `Info.plist` holding the version |
| `cask` | app name, lower case | Cask token in the tap |
| `feedFolder` | app name, lower case | Folder under `uploadRoot` and `publicBaseURL` |
| `notaryProfile` | `<app>-notary` | Keychain profile for `notarytool` |
| `changelog` | `CHANGELOG.md` | Must have a `## [<version>]` section with bullets |
| `dmg` | `true` | Also build a signed, notarized DMG |
| `latestJSON` | `true` | Also write and upload `latest.json` |
| `test` | none | Command run with `/bin/sh -c` before the build, such as `swift test`; a failure stops the release |
| `sandbox` | `true` | The app must turn on the App Sandbox; `false` only for an app that is unsandboxed by decision (Harbor) |

A `script` build (VirtualRemote):

```json
{
  "app": "VirtualRemote",
  "build": {
    "kind": "script",
    "command": "UNIVERSAL=1 HARDENED=1 sh scripts/make-app.sh",
    "appPath": "build/VirtualRemote.app",
    "infoPlist": "Resources/Info.plist"
  }
}
```

A `script` build runs with `SIGN_IDENTITY` exported as the Developer ID identity (unless it is already set), because VirtualRemote's `make-app.sh` signs ad hoc without it.

These environment variables override the matching values, as they did in the release scripts: `NOTARY_PROFILE`, `UPLOAD_TARGET`, `FEED_URL`, `APPCAST_URL`, `DOWNLOAD_URL_PREFIX`, `TAP_DIR`, `SPARKLE_BIN`.

`--config <file>` reads another config file instead of the repository's `dispatch.json`, for trying Dispatch on an app before committing a config to it.

## Notes

- Publishing order: ZIP, `latest.json` (read back), `appcast.xml` (read back), `<App>-latest.zip` (a failure only warns), then, when a tap is configured, the cask bump with a path-limited commit `feat: <cask> <version>`. Pushing the tap stays manual.
- A release refuses, before building, when the served appcast's `shortVersionString` is the same version or newer. A published version never gets new bytes. If a run stopped during the upload, finish it with `dispatch publish`.
- `--no-reveal` skips revealing the final ZIP in Finder.
- The DMG (`"dmg": false` or `--no-dmg` to skip) holds the stapled app and an `/Applications` link, and is signed, notarized and stapled itself. It is built before any upload, so a rejected DMG stops the release with nothing published. It is uploaded as `<App>-<version>.dmg` and `<App>-latest.dmg` after the appcast; a failed DMG upload only warns. Sparkle and the cask keep using the ZIP. No background art or window layout yet. The image is UDZO with an APFS volume, made with `diskutil image create from`, because macOS 27 deprecates `hdiutil create`.
- Every app must be sandboxed unless `dispatch.json` sets `"sandbox": false`. `check` and the start of `release` read it from the build settings: `ENABLE_APP_SANDBOX = YES`, or `com.apple.security.app-sandbox` in the `CODE_SIGN_ENTITLEMENTS` file. A `script` build has no build settings, so only the signed app is checked. After the export, `release` checks the signed app's entitlements again (`codesign -d --entitlements -`).

- `sparkle:version` in the appcast is the built app's `CFBundleVersion`, read from the exported app. Sparkle compares it with the installed app's `CFBundleVersion`, which is the marketing version in Posta and the build number in the other apps.
- Required architectures follow the built app's `LSMinimumSystemVersion` (the build settings' `MACOSX_DEPLOYMENT_TARGET` if it is missing): below macOS 27 the app must be universal (`arm64` and `x86_64`), macOS 27 and later run only on Apple silicon, so `arm64` alone is enough. `check` prints which ones it will require.
- An `xcodegen` app runs `xcodegen generate` before every release (after the clean-worktree check). `check` only generates when the project does not exist yet.
- The Sparkle tools are found in the newest DerivedData folder named after the `.xcodeproj` (`Native-*` for NativeKeys), or in `.build/artifacts` for a `script` build.

## Develop

```sh
swift build
swift test
```
