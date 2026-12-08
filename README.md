# Dispatch

One release CLI for our Mac apps: archive, sign, notarize, staple, ZIP and DMG, Sparkle appcast, upload to casks.example.com and the Homebrew cask bump. It replaces the `scripts/release.sh` copy in every app repo.

Status: `check`, `setup-notary` and `release --no-upload` work (build, verify, notarize, staple, ZIP, `latest.json`, appcast). Uploading, the cask bump and the DMG are not implemented yet, so apps still publish with their own `scripts/release.sh`.

## Install

Build from source and link the binary into `~/.local/bin`:

```sh
swift build -c release
ln -sf "$PWD/.build/release/dispatch" ~/.local/bin/dispatch
```

## Use

Run from the root of an app repository that holds a `dispatch.json`:

```sh
dispatch check                       # prerequisites, builds nothing
dispatch setup-notary <apple-id>     # once per app and Mac
dispatch release                     # the full pipeline
dispatch release --no-upload         # build and package only
dispatch release --resume            # continue at notarization
```

## dispatch.json

Only `app` and `build.kind` are required. Unknown keys are an error.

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
| `feedFolder` | app name, lower case | Folder on casks.example.com |
| `notaryProfile` | `<app>-notary` | Keychain profile for `notarytool` |
| `changelog` | `CHANGELOG.md` | Must have a `## [<version>]` section with bullets |
| `dmg` | `true` | Also build a signed, notarized DMG |
| `latestJSON` | `true` | Also write and upload `latest.json` |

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

These environment variables override the matching values, as they did in the release scripts: `NOTARY_PROFILE`, `UPLOAD_TARGET`, `FEED_URL`, `APPCAST_URL`, `DOWNLOAD_URL_PREFIX`, `TAP_DIR`, `SPARKLE_BIN`.

`--config <file>` reads another config file instead of the repository's `dispatch.json`, for trying Dispatch on an app before committing a config to it.

## Notes

- `sparkle:version` in the appcast is the built app's `CFBundleVersion`, read from the exported app. Sparkle compares it with the installed app's `CFBundleVersion`, which is the marketing version in Posta and the build number in the other apps.
- An `xcodegen` app runs `xcodegen generate` before every release (after the clean-worktree check). `check` only generates when the project does not exist yet.
- The Sparkle tools are found in the newest DerivedData folder named after the `.xcodeproj` (`Native-*` for NativeKeys), or in `.build/artifacts` for a `script` build.

## Develop

```sh
swift build
swift test
```
