---
name: dispatch-release
description: Release a Mac app with the Dispatch CLI (dispatch check, dispatch release, dispatch publish, dispatch appstore) - version bump, changelog, notarization, upload, appcast, Homebrew cask, Mac App Store package. Use when asked to release, ship or publish a new version of an app whose repository has a dispatch.json, to set up Dispatch for an app, or when a dispatch command failed.
---

# dispatch-release

Dispatch builds, signs, notarizes, staples, packages and publishes a Mac app in one run. The app repository holds `dispatch.json`; the developer's shared values (signing identity, upload server, Homebrew tap) are in `~/.config/dispatch/config.json`. `dispatch --help` and the Dispatch README are the reference for every option.

## Before anything is published

- A release uploads to a public server and updates the appcast that every installed copy reads. Get the user's go-ahead before running `dispatch release` without `--no-upload`, unless they already asked for the release in this conversation.
- A published version never gets new bytes. If a version is out and something is wrong, raise the version and release again.

## Release steps

1. Start from a clean, up-to-date default branch with the changes merged.
2. Run `dispatch bump` (`patch` by default; `minor`, `major`, or `--version x.y.z --build n` for exact values). It raises the marketing version and the build number, regenerates an XcodeGen project, and adds an empty `## [<version>] - <date>` heading to `CHANGELOG.md`. Sparkle compares `CFBundleVersion`, so the build number must grow. If it lists other files that still contain the old version, update the ones that must match (a version constant in code, for example).
3. Write plain bullets under the new heading for the people using the app. Sparkle shows the whole section; the first bullet is the one-line note in `latest.json`, so put the most important change first. Commit the bump and the changelog.
4. Without `dispatch bump`, edit the versions by hand, and for an XcodeGen project run `xcodegen generate` afterwards: `dispatch check` reads the generated project, so a stale one reports the old version.
5. Run `dispatch check`. It must print "Release prerequisites are ready." and the expected version.
6. Run `dispatch release --no-reveal` as a background or long-running command. Notarization takes minutes and twice (app and DMG); a shell with a short timeout kills it halfway. Do not run it through a mode that times out.
7. Pass `--push-tap --tag` to step 6 to push the tap and tag `v<version>` in the same run. Otherwise read the summary: if the cask was committed, push the tap with the command it prints (`git -C <tap> push`), because until then Homebrew still serves the old version; then tag if the project tags releases (`git tag v<version> && git push origin v<version>`).

`dispatch release --no-upload` builds and packages everything without publishing, for a trial run. `dispatch publish` publishes that folder later.

A beta for opted-in users: `dispatch release --channel beta`. Its build number must still be higher than the default-channel release's, and the app must let users opt in (Sparkle's `allowedChannels(for:)`). It does not touch `latest.json`, the `-latest` copies or the cask. The next default-channel release with a higher build number replaces it for everyone.

## Mac App Store

An app with an `appStore` block in `dispatch.json` also ships to the Mac App Store with `dispatch appstore`. It is separate from `dispatch release`: no notarization, feeds or cask. The README's "Mac App Store" section lists what the app and the Mac need.

1. The store build uses the same version and build number as the project. App Store Connect refuses a `CFBundleVersion` it already has, so release a new build number.
2. Run `dispatch appstore --no-upload` first. It archives the store scheme, checks that Sparkle is gone and the sandbox is on, exports a signed package and validates it with App Store Connect.
3. An upload creates a build in App Store Connect and uses up the build number. Get the user's go-ahead before running `dispatch appstore` without `--no-upload`, unless they already asked for the upload in this conversation. Run it as a long-running command.
4. Submitting the uploaded build for review happens in App Store Connect, not in Dispatch.

## When something fails

| Symptom | Cause and fix |
| --- | --- |
| No user config | Run `dispatch setup` (asks for identity, server, tap) |
| The Git worktree has changes | Commit or stash; `--allow-dirty` only on the user's word |
| The appcast already serves this version | Raise the version and build number, add a changelog section |
| No changelog section for the version | Add `## [<version>]` with bullets to `CHANGELOG.md` |
| Does not turn on the App Sandbox | Add `com.apple.security.app-sandbox` to the entitlements; only an app that is unsandboxed by decision sets `"sandbox": false` in `dispatch.json` |
| Lacks required architectures | Build universal (`arm64` and `x86_64`) below macOS 27; from 27 `arm64` is enough |
| Info.plist has no CFBundleExecutable | Add `CFBundleExecutable` = `$(EXECUTABLE_NAME)` to the app's Info.plist |
| Notarization was not accepted | Read the log path in the error, fix the signing issue, release again |
| Stopped before or during notarization | `dispatch release --resume` continues the newest export at notarization |
| Stopped during the upload | `dispatch publish`, never `release` again: it skips what is already served and finishes the rest |
| Keychain profile is missing | `dispatch setup-notary <apple-id>`; the user types the app-specific password |
| Sparkle tools not found | Build the app once in Xcode, or set `SPARKLE_BIN`. An app without Sparkle sets `"sparkle": false` in `dispatch.json` |
| `appstore`: store build still contains Sparkle | Leave the Sparkle package out of the store scheme's target and remove the `SU*` Info.plist keys |
| `appstore`: Signing identity is unavailable | Create the Apple Distribution or Mac Installer Distribution certificate in Xcode > Settings > Accounts |
| `appstore`: No profiles for the bundle ID | Create the Mac App Store profile on the developer website and copy it to `~/Library/Developer/Xcode/UserData/Provisioning Profiles/<UUID>.provisionprofile` |
| `appstore`: Cloud signing permission error | An automatic export; `dispatch appstore` exports manually, so check `appStore.profile` and the certificates |
| `appstore`: altool reports a used bundle version | Raise the build number (`dispatch bump build`) and run it again |

## Setting up a new app

1. `dispatch init` in the repository root writes `dispatch.json` (`--print` to preview) and lists what is missing.
2. Add `scripts/ExportOptions.plist` (Developer ID export, see the Dispatch README) for Xcode builds, `build/` to `.gitignore`, and a `CHANGELOG.md`.
3. `dispatch setup-notary <apple-id>` once per app and Mac, then `dispatch check`.
4. For Homebrew, create the cask once with `dispatch cask --desc "<one line>"` (`--print` to preview), review its zap paths and run `brew style` on it. The first `dispatch release` fills in version and sha256 and commits it.
