# Releasing from GitHub Actions

[`release-workflow.yml`](release-workflow.yml) is an example workflow that runs `dispatch release` on a GitHub-hosted Mac. Copy it to `.github/workflows/release.yml` in the app repository, add the secrets and variables below, then start it from the Actions tab after the version bump and the changelog are merged.

Nothing on the runner comes from a Keychain you set up by hand:

- The Developer ID certificate is imported into a temporary keychain and deleted at the end.
- Notarization and `xcodebuild`'s automatic signing use an App Store Connect API key (`notaryKey`), so no Apple account and no `notarytool` Keychain profile are needed.
- Sparkle signs with a key file (`sparkleKeyFile`) instead of the login Keychain.
- rsync logs in with a deploy key; the host key is pinned from a secret instead of trusted on first use.

## Secrets

| Secret | What it holds | How to get it |
| --- | --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID Application certificate and private key, base64 | Export both from Keychain Access as a `.p12`, then `base64 -i cert.p12 \| pbcopy` |
| `DEVELOPER_ID_P12_PASSWORD` | The `.p12` export password | Chosen at export |
| `ASC_KEY_P8` | The App Store Connect API key, the whole `AuthKey_<id>.p8` text | App Store Connect, Users and Access, Integrations, Team Keys. Role: Developer |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | Its key ID and the issuer ID | Same page |
| `SPARKLE_PRIVATE_KEY` | The Sparkle EdDSA private key | `generate_keys -x sparkle-key` on the Mac that holds it, copy the file's text, delete the file |
| `DEPLOY_SSH_KEY` | A private key that may log in to the upload host | A new key just for CI, its public half in the host's `authorized_keys` |
| `DEPLOY_KNOWN_HOSTS` | The upload host's line for `known_hosts` | `ssh-keyscan <hostname>`, checked against the host's real fingerprint |
| `TAP_TOKEN` | Write access to the tap repository | A fine-grained token with Contents read and write on the tap only |

## Variables

| Variable | Example |
| --- | --- |
| `SIGNING_IDENTITY` | `Developer ID Application: Jane Appleseed (ABCDE12345)` |
| `UPLOAD_HOST` | The alias `dispatch` uploads to, `downloads` |
| `UPLOAD_SSH_HOSTNAME`, `UPLOAD_SSH_USER` | The real host name and login behind that alias |
| `UPLOAD_ROOT` | `casks` |
| `PUBLIC_BASE_URL` | `https://downloads.example.com` |
| `TAP_REPOSITORY` | `jane/homebrew-tap` |
| `XCODE_VERSION` | `16.4`; must be installed on the runner image |
| `SCHEME` | The Xcode scheme, if it differs from the repository name |

## Notes

- The workflow runs on `macos-15`. If the app needs a newer SDK than the runner image has, change `runs-on` and `XCODE_VERSION` together.
- `release --push-tap --tag` pushes the tap with `TAP_TOKEN` and the `v<version>` tag with the workflow's own token (`permissions: contents: write`). A tag pushed by the workflow token does not start other workflows.
- A release that stops during the upload is finished from a Mac with `dispatch publish`, or by running the workflow again only after checking what is already served: `dispatch release` refuses a version that is already out.
- The keys exist on the runner only while the job runs; the last step deletes them even when the release fails.
