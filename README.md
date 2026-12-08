# Dispatch

One release CLI for our Mac apps: archive, sign, notarize, staple, ZIP and DMG, Sparkle appcast, upload to casks.example.com and the Homebrew cask bump. It replaces the `scripts/release.sh` copy in every app repo.

Status: skeleton. Only `dispatch check` runs, and it only prints the resolved config.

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

These environment variables override the matching values, as they did in the release scripts: `NOTARY_PROFILE`, `UPLOAD_TARGET`, `FEED_URL`, `APPCAST_URL`, `DOWNLOAD_URL_PREFIX`, `TAP_DIR`.

## Develop

```sh
swift build
swift test
```
