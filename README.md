# Dispatch

One release CLI for Mac apps distributed outside the App Store: archive, sign, notarize, staple, ZIP and DMG, Sparkle appcast, upload over rsync to your own server, and an optional Homebrew cask bump.

## Install

Both ways need Xcode or the command-line tools, and both run `dispatch setup` when there is no user config yet.

### One command

```sh
curl -fsSL https://raw.githubusercontent.com/tarikkavaz/Dispatch/master/scripts/bootstrap.sh | sh
```

It downloads the source (no Git clone) to `~/.local/share/dispatch`, builds a release binary and installs it as `~/.local/bin/dispatch`. Run the same command again to update; the build cache and the user config are kept. `DISPATCH_REF` picks a branch or a release tag (`curl ... | DISPATCH_REF=v0.4.0 sh`), `BIN_DIR` and `DISPATCH_HOME` change the folders.

### Homebrew

```sh
brew install tarikkavaz/tap/dispatch
```

It builds the latest release from source. The agent skill and the schemas are in `$(brew --prefix)/share/dispatch`; `brew info dispatch` shows how to link the skill.

### From a clone

For working on Dispatch itself:

1. Clone the repository:

   ```sh
   git clone https://github.com/tarikkavaz/Dispatch.git
   cd Dispatch
   ```

2. Build it and link `~/.local/bin/dispatch` to the build (`BIN_DIR` changes the folder):

   ```sh
   sh scripts/install.sh
   ```

3. To update, pull and run the install script again:

   ```sh
   git pull
   sh scripts/install.sh
   ```

### Agent skill

Both install ways also link [`skills/dispatch-release`](skills/dispatch-release/SKILL.md) into `~/.claude/skills` and `~/.codex/skills`, when those folders exist, so Claude Code and Codex know the release steps and how to recover from each failure in any app repository. `DISPATCH_SKILL=0` skips it; an existing folder of the same name is left alone.

## User config

Values shared by all your apps live in `~/.config/dispatch/config.json` (`DISPATCH_CONFIG` sets another path), never in an app repository. `dispatch setup` writes it: it finds the Developer ID Application identity in the Keychain and asks for the rest. `dispatch setup --force` changes it, `--print` only shows it. See [`config.example.json`](config.example.json).

| Key | Default | Meaning |
| --- | --- | --- |
| `signingIdentity` | required | `Developer ID Application: Name (TEAMID)` |
| `teamID` | from the identity | Team for `notarytool` |
| `uploadHost` | none | SSH host or `~/.ssh/config` alias rsync uploads to; the three server keys are required for every app that does not use GitHub Releases |
| `uploadRoot` | none | Folder on that host with one folder per app |
| `publicBaseURL` | none | Public address of `uploadRoot` |
| `tapDir` | none | Homebrew tap checkout; without it releases leave Homebrew alone. `~` is expanded |
| `notaryKey` | none | App Store Connect API key `{ "path": "~/keys/AuthKey_X.p8", "keyID": "...", "issuer": "..." }` for `notarytool`, instead of each app's Keychain profile |
| `sparkleKeyFile` | none | Sparkle private key file (`generate_keys -x` exports it), instead of the login Keychain |
| `appStoreKey` | `notaryKey` | App Store Connect API key, same shape as `notaryKey`, that `dispatch appstore` archives, validates and uploads with. App Manager role or higher |

Unknown keys are an error. Without the file, every command except `setup` stops and points to `dispatch setup`.

## Requirements

- macOS 15 or later, Xcode command-line tools, and `xcodegen` for XcodeGen projects.
- A Developer ID Application certificate in the Keychain, and a `notarytool` profile per app (`dispatch setup-notary`).
- Usually [Sparkle](https://sparkle-project.org) in the app, with the EdDSA private key in the login Keychain. Dispatch signs the ZIP with Sparkle's `sign_update` and writes the appcast. An app without Sparkle sets `"sparkle": false`.
- Somewhere to publish: a server you can reach with rsync over SSH, whose upload folder is served over HTTPS at `publicBaseURL` (each app gets its own folder with the ZIP, DMG, `appcast.xml` and `latest.json`), or the app's GitHub repository (`"github": "owner/repo"` and the [`gh`](https://cli.github.com) CLI, signed in).
- Optional: a Homebrew tap checkout. `dispatch cask --desc "..."` writes a new `Casks/<cask>.rb` from the project's settings (bundle ID for the zap paths, minimum macOS, `auto_updates` for Sparkle apps); each release then bumps it.
- A `CHANGELOG.md` with a `## [<version>]` section of bullets for every release. Sparkle shows the section; its first bullet is the note in `latest.json`.

## Use

Run from the root of an app repository that holds a `dispatch.json`:

```sh
dispatch setup                       # once per Mac: the user config
dispatch init                        # write dispatch.json (--print to preview)
dispatch bump [major|minor|patch]    # raise version and build, add the changelog heading
dispatch check                       # prerequisites, builds nothing
dispatch setup-notary <apple-id>     # once per app and Mac
dispatch cask --desc "..."           # once per app: a new cask in the tap (--print to preview)
dispatch release                     # the full pipeline
dispatch release --no-upload         # build and package only
dispatch release --resume            # continue at notarization
dispatch release --push-tap --tag    # also push the tap and tag v<version>
dispatch release --channel beta      # a Sparkle beta only opted-in installs see
dispatch dmg-layout                  # once: arrange the DMG window in Finder and save it
dispatch publish                     # publish an already built release folder
dispatch appstore                    # build, validate and upload the Mac App Store package
dispatch appstore --no-upload        # build, check and validate only
```

`dispatch publish` uploads the newest release folder of the current version (or `--release <folder>`) without building again. It finishes a release that stopped during the upload, or publishes one built with `release --no-upload`. It compares the folder's appcast with the served one: same version and signature means the feeds are out and only the latest copies, the DMG and the cask are done; same version with another signature, or a newer version, is refused. Running it twice is safe.

`dispatch bump` raises the marketing version (`patch` is the default; `major`, `minor` and `patch` zero the parts after them, `build` keeps it) and adds one to the build number, in `project.yml`, `project.pbxproj` or the `script` build's Info.plist, and adds `## [<version>] - <date>` to the changelog (entries under `## [Unreleased]` move into it). `--version` and `--build` set exact values, for example for a four-part version. It commits nothing, regenerates an XcodeGen project, and lists other tracked files that still contain the old version. The new section has no bullets, so `check` fails until the notes are written.

`release --push-tap` pushes the tap after the cask commit, `--tag` tags the released commit `v<version>` and pushes the tag. Both only warn when they fail: the release is already out.

## dispatch.json

Only `app` and `build.kind` are required. Unknown keys are an error. Both files can name their JSON schema in a `"$schema"` key ([`schema/`](schema/)), which `dispatch init` and `dispatch setup` write, so editors complete and check the keys.

`dispatch init` writes it for you. It detects the build style from the project files and carries over the scheme, project, notary profile, cask and feed folder from an existing `scripts/release.sh` (at the root or one folder down). It writes only values that differ from the defaults, and notes what is missing (export options, changelog, a `build/` ignore rule).

```json
{
  "app": "MyApp",
  "build": { "kind": "xcodeproj" }
}
```

| Key | Default | Meaning |
| --- | --- | --- |
| `app` | required | App name, as in `MyApp.app` |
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
| `dmgBackground` | none | DMG window background image, copied to `.background/` in the DMG |
| `dmgLayout` | none | The DMG window's Finder layout, a `.DS_Store` captured with `dispatch dmg-layout` |
| `latestJSON` | `true` | Also write and upload `latest.json`; required when `sparkle` is `false` |
| `github` | none | `owner/repo`: publish to that repository's GitHub Releases instead of the rsync server (see below) |
| `sparkle` | `true` | Sign the ZIP for Sparkle and publish `appcast.xml`. `false`: no Sparkle tools or key needed, and `latest.json` gets the ZIP's `url` and `sha256` and is the release record |
| `test` | none | Command run with `/bin/sh -c` before the build, such as `swift test`; a failure stops the release |
| `sandbox` | `true` | The app must turn on the App Sandbox; `false` only for an app that is unsandboxed by decision |
| `appStore` | none | The Mac App Store build for `dispatch appstore` (see below) |
| `appStore.scheme` | required | Scheme that builds the store variant (no Sparkle) |
| `appStore.profile` | required | Name of the Mac App Store provisioning profile for the app's bundle ID |
| `appStore.signingCertificate` | `Apple Distribution` | Identity that signs the app |
| `appStore.installerCertificate` | `3rd Party Mac Developer Installer` | Mac Installer Distribution identity that signs the package |
| `appStore.extensionProfiles` | none | Mac App Store profile of each embedded extension (a widget, for example), by bundle ID: `{ "com.example.app.widgets": "MyApp Widgets Mac App Store" }` |

A `script` build, for an app whose own script makes the `.app` (a SwiftPM app, for example):

```json
{
  "app": "MyApp",
  "build": {
    "kind": "script",
    "command": "UNIVERSAL=1 HARDENED=1 sh scripts/make-app.sh",
    "appPath": "build/MyApp.app",
    "infoPlist": "Resources/Info.plist"
  }
}
```

A `script` build runs with `SIGN_IDENTITY` exported as the Developer ID identity (unless it is already set), so a script that signs ad hoc by default signs for distribution.

### Export options

Xcode builds export with `scripts/ExportOptions.plist` (`build.exportOptions` changes the path). For Developer ID:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>export</string>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>stripSwiftSymbols</key>
	<true/>
	<key>teamID</key>
	<string>ABCDE12345</string>
</dict>
</plist>
```

### Overrides

These environment variables override the matching values: `NOTARY_PROFILE`, `UPLOAD_TARGET`, `FEED_URL`, `APPCAST_URL`, `DOWNLOAD_URL_PREFIX`, `TAP_DIR`, `SPARKLE_BIN`, `SPARKLE_KEY_FILE`. `NOTARY_KEY`, `NOTARY_KEY_ID` and `NOTARY_ISSUER`, all three set, notarize with that API key.

`--config <file>` reads another config file instead of the repository's `dispatch.json`, for trying Dispatch on an app before committing a config to it.

## Notes

- Publishing order: ZIP, `latest.json` (read back), `appcast.xml` (read back, Sparkle apps only), `<App>-latest.zip` (a failure only warns), then, when a tap is configured, the cask bump with a path-limited commit `feat: <cask> <version>`. Pushing the tap stays manual.
- GitHub Releases (`"github": "owner/repo"`): Dispatch creates a draft release `v<version>` at the current commit (it must be pushed) with the changelog section as notes, uploads the ZIP, DMG, `latest.json`, `appcast.xml` and the `-latest` copies to it, and only then publishes it. The feeds and the `-latest` copies are served from `https://github.com/<owner>/<repo>/releases/latest/download/<file>`, which follows the newest published release, so Sparkle's feed address never changes. A draft left by a stopped run is continued; a published release of the same version is refused. `gh` must be signed in with write access to the repository.
- Channels (`release --channel beta`): the appcast item gets `<sparkle:channel>beta</sparkle:channel>`, which Sparkle shows only to installs whose updater delegate allows that channel (`allowedChannels(for:)`). The appcast keeps one item per channel: a beta keeps the default-channel item, and a default-channel release keeps a beta with a higher build number and drops one it supersedes. The version guard compares within the channel. A channel release leaves `latest.json`, the `-latest` copies and the cask on the default-channel release. Not available with `"sparkle": false` or GitHub Releases, whose `latest/download` address only follows default-channel releases.
- A release refuses, before building, when the served appcast's `shortVersionString` is the same version or newer. A published version never gets new bytes. If a run stopped during the upload, finish it with `dispatch publish`.
- `--no-reveal` skips revealing the final ZIP in Finder.
- The DMG (`"dmg": false` or `--no-dmg` to skip) holds the stapled app and an `/Applications` link, and is signed, notarized and stapled itself. It is built before any upload, so a rejected DMG stops the release with nothing published. It is uploaded as `<App>-<version>.dmg` and `<App>-latest.dmg` after the appcast; a failed DMG upload only warns. Sparkle and the cask keep using the ZIP. The image is UDZO with an APFS volume, made with `diskutil image create from`, because macOS 27 deprecates `hdiutil create`.
- A styled DMG window: put a background image in the repository (`"dmgBackground": "dmg/background.png"`), run `dispatch dmg-layout`, and arrange the window it opens in Finder: icon view, the background picture (from the hidden `.background` folder, Command-Shift-. shows it), icon positions, window size. Closing the window and pressing Enter saves its `.DS_Store` to `dmg/DS_Store`; set `"dmgLayout": "dmg/DS_Store"` and commit both files. Every release then ships that layout. `diskutil image create from <folder>` leaves `.DS_Store` files out, so with a layout Dispatch makes a writable image, copies the layout onto the mounted volume and converts the image to UDZO. The layout refers to the volume name and the app's file name, so rerun `dmg-layout` after renaming the app or changing the background.
- Every app must be sandboxed unless `dispatch.json` sets `"sandbox": false`. `check` and the start of `release` read it from the build settings: `ENABLE_APP_SANDBOX = YES`, or `com.apple.security.app-sandbox` in the `CODE_SIGN_ENTITLEMENTS` file. A `script` build has no build settings, so only the signed app is checked. After the export, `release` checks the signed app's entitlements again (`codesign -d --entitlements -`).

- `sparkle:version` in the appcast is the built app's `CFBundleVersion`, read from the exported app. Sparkle compares it with the installed app's `CFBundleVersion`, so `CFBundleVersion` must grow with every release (usually a build number).
- Required architectures follow the built app's `LSMinimumSystemVersion` (the build settings' `MACOSX_DEPLOYMENT_TARGET` if it is missing): below macOS 27 the app must be universal (`arm64` and `x86_64`), macOS 27 and later run only on Apple silicon, so `arm64` alone is enough. `check` prints which ones it will require.
- An `xcodegen` app runs `xcodegen generate` before every release (after the clean-worktree check). `check` only generates when the project does not exist yet.
- The Sparkle tools are found in the newest DerivedData folder named after the `.xcodeproj` (which can differ from the app name), or in `.build/artifacts` for a `script` build.

## Mac App Store

`dispatch appstore` releases a second, store build of an app next to the direct one. The direct pipeline (notarization, ZIP, DMG, feeds, cask) does not run, and the store build goes to `build/appstore`, apart from `build/releases`.

What the app needs:

- A scheme that builds the store variant: the same bundle ID, without Sparkle (App Review guideline 2.4.5 forbids an own updater) and without Sparkle's `mach-lookup` temporary exception. An XcodeGen project can make it a second target from a shared template.
- An app record in App Store Connect with that bundle ID.
- The Apple Distribution and Mac Installer Distribution certificates in the Keychain (Xcode > Settings > Accounts > Manage Certificates). The Keychain lists the installer identity as `3rd Party Mac Developer Installer`.
- A Mac App Store provisioning profile for the bundle ID (developer website > Profiles > Mac App Store Connect). Double-clicking a distribution profile fails, so copy it to `~/Library/Developer/Xcode/UserData/Provisioning Profiles/<UUID>.provisionprofile`.
- `appStoreKey` (or `notaryKey`) in the user config: an App Store Connect API key with the App Manager role or higher.

```json
{
  "app": "MyApp",
  "build": { "kind": "xcodegen" },
  "appStore": { "scheme": "MyApp App Store", "profile": "MyApp Mac App Store" }
}
```

The run: a clean-worktree check, both identities in the Keychain, `xcodegen generate`, the `test` command, the archive of `appStore.scheme`, then checks on the archived app (its version, no `Sparkle.framework` and no `SU*` Info.plist keys, the App Sandbox on, a warning for each temporary exception). The export signs manually with `appStore.signingCertificate`, `appStore.installerCertificate` and the profile, because an automatic export asks for cloud signing, which an App Manager key may not use ("Cloud signing permission error"). The package's installer signature and the app's signature inside it are checked, `altool --validate-app` checks it with App Store Connect, and `altool --upload-app` uploads it. Every upload needs a new `CFBundleVersion`; validation reports a used one.

## Releasing from CI

[docs/ci-release.md](docs/ci-release.md) explains an example GitHub Actions workflow ([docs/release-workflow.yml](docs/release-workflow.yml)) that releases an app on a hosted Mac: the certificate in a temporary keychain, an App Store Connect API key for notarization and automatic signing, a Sparkle key file, a deploy key for the upload, and a token for the tap.

## Develop

```sh
swift build
swift test
```

To release Dispatch itself: move the `[Unreleased]` entries in `CHANGELOG.md` into a new `## [x.y.z] - date` section, set `DispatchVersion.current` to the same version (a test checks they match), merge, tag `vx.y.z`, create the GitHub release, then update `url` and `sha256` in `Formula/dispatch.rb` in the tap.

## License

MIT, see [LICENSE](LICENSE).
