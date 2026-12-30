---
title: Release
description: "How a Rounds release is made: a tag starts the workflow, which tests, signs and publishes the app, the Sparkle update feed and the Homebrew cask."
---

A tag starts a release. The signing job in `.github/workflows/release.yml` runs on the `xcode-27` runner (macOS 27, Apple silicon).

## Make a release

1. Write the new version in `VERSION`, for example `0.2.0`, and its section in `CHANGELOG.md` (`## 0.2.0`), and commit them. The section is the release notes: one short line for each change a user can see, in words a user knows, under Breaking changes, Features and Fixes. Put all commits of one feature on one line, and leave out commits that undo each other, fixes to work that was not released, and changes only to code, tests, docs or the build. An agent drafts it with a cheaper model from `scripts/release-notes.sh v<previous> HEAD HenryQW/rounds`, which lists the commits by type.
2. Tag the commit with the same version, then push the tag:

```sh
git tag v0.2.0
git push origin v0.2.0
```

The workflow stops if the tag is not `v` followed by the version in `VERSION`, or if `CHANGELOG.md` has no section for it (`scripts/changelog.sh`).

## What the workflow does

1. If `TAP_TOKEN` is set, it checks that the token works and can write to the tap (`scripts/check-tap-token.sh`, a `git push --dry-run` that changes nothing), before it publishes anything.
2. It runs the tests.
3. The workflow imports the signing certificate with `scripts/import-identity.sh`. It builds and signs `Rounds.app` with `scripts/bundle.sh`. It verifies the "Rounds Self-Signed" identity and makes `Rounds.dmg` with `scripts/dmg.sh`.
4. It signs `Rounds.dmg` with the Sparkle key and writes `appcast.xml` (`scripts/appcast.sh`), the feed that installed copies of Rounds read for updates. The feed holds the release notes (step 5) as Markdown, so the update window shows them as text. It stops if the key is not set. Then `scripts/verify-update.swift` checks the update as each installed copy will: the signature against `SUPublicEDKey` in the new app, the DMG's length, and the version. It stops on a mismatch.
5. It publishes a GitHub release with two files: `Rounds.dmg`, which is the download, the Homebrew cask's file and the Sparkle update, and `appcast.xml`. The install script always downloads the `Rounds.dmg` of the latest release. The release notes are the version's section of `CHANGELOG.md` (step 1). The release becomes public only when both files are there. If the run stops, run it again: it completes the release. While the files change, the release is a draft and the latest links give the release before it.
6. If `TAP_TOKEN` is set, it writes the new version and checksum into `Casks/rounds.rb` in `HenryQW/homebrew-tap`.

## Beta builds

`.github/workflows/beta.yml` builds each push to `main` that changes more than docs, the website or the Bouncer plugin (a release tag fills the same prerelease from `release.yml`), with the same signing identity and Sparkle key, and the same update verification. It replaces the files of the GitHub prerelease `beta`, and moves the tag `beta` to the build. The beta DMG has the version in its name (`Rounds-0.1.3.8.dmg`), so an appcast never names a DMG that a later build replaced. Neither workflow replaces a newer version (`scripts/newest-version.sh`), so an old run that you start again changes nothing, and it waits for a build in progress. The workflow uploads the DMG before the appcast, then removes the DMGs of older builds. Both workflows write the prerelease in the concurrency group `beta`, so only one run writes it at a time. Users who choose the Beta update channel get it. Its version is the last tag and the number of commits since it (`0.1.3.8`), so it is above that release and below the next one; on a tagged commit it is the release version. Its notes list the commits since the last release (`scripts/release-notes.sh`), by their Conventional Commits type, for testers. A prerelease is never the latest release, so the install script, the Stable channel and the cask do not change. `scripts/import-identity.sh` and `scripts/appcast.sh` are shared by both workflows.

## Checks

- **Commits** (`.github/workflows/commits.yml`): each commit pushed to `main`, or in a pull request, must have a Conventional Commits subject (`scripts/check-commits.sh`), so the beta notes can group it. For each pull request, it also runs the docs, source text and style gates (`scripts/check-docs.sh`, `scripts/check-style.sh` and their tests) and the tests of the install script and of the version compare on Linux.
- **Pull request checks** (`.github/workflows/checks.yml`): the Swift module boundaries and the Rounds tests. They run only when a pull request changes `Sources/`, `Tests/`, `Resources/`, `scripts/`, `Package.swift`, `Package.resolved` or this workflow.
- **Bouncer plugin checks** (`.github/workflows/bouncer.yml`): the Bouncer script tests. They run only when a pull request changes `plugins/` or this workflow.
- A skipped workflow reports no status. `main` has no rule that requires a check by name, so a skipped check does not block a merge.
- **Tap token** (`.github/workflows/tap-token.yml`): each Monday, it fails when `TAP_TOKEN` does not work, cannot write to the tap, or expires within 30 days. GitHub emails the owner about a failed scheduled run. Run it by hand from the Actions tab after you set a new token.

## Signing

A release is signed with the self-signed certificate "Rounds Self-Signed". Every release then has the same identity, so macOS keeps the permissions you gave Rounds (such as Automation) after an update, and Sparkle can also check the code signature. macOS does not trust the certificate, and Rounds has no Developer ID, so Apple does not notarize it. macOS says that a copy downloaded with a browser is damaged, and users remove the quarantine flag (see [Install](/install#disk-image); the disk image has a note with the steps). The install script (`website/public/install.sh`) downloads with `curl`, which adds no quarantine flag, and accepts only an app signed with this certificate (it compares the certificate's SHA-256). The cask removes the flag in its `postflight`. If you change the certificate, change the SHA-256 in the script in the same commit.

## Linear Keychain helper

The helper reads, saves and removes every Rounds Keychain item: the Linear key, the values of each push channel and the magpie key. Beta and Stable use the same unsigned helper executable and property list from `Resources/`. The bundle script verifies their checksums and signs the helper with the release certificate. The helper's code signature hash must stay the same across routine app updates so Keychain can reuse its approval. The bundle script stops when the hash is not the one in `Resources/LinearKeychain.cdhash`.

Run `sh scripts/build-linear-keychain-helper.sh` only when the helper changes. Commit the source, executable and checksum together. A helper or certificate change can require a new Keychain approval. If the release certificate changes, update the certificate checks in the app, helper and bundle script. Then regenerate the helper. After each of these changes the bundle script prints the new hash; commit it in `Resources/LinearKeychain.cdhash`.

## The secrets

`SIGNING_CERTIFICATE_P12` and `SIGNING_CERTIFICATE_PASSWORD` are the signing certificate (a base64 p12 file) and its password. Both are in 1Password (account 35brookroad, vault Employee, item "Rounds code signing certificate"; the file is attached as `p12`). The certificate expires on 2046-10-29. To set the secrets again:

```sh
op read --account 35brookroad.1password.com "op://Employee/Rounds code signing certificate/p12" | base64 | tr -d '\n' | gh secret set SIGNING_CERTIFICATE_P12 -R HenryQW/rounds
op read --account 35brookroad.1password.com "op://Employee/Rounds code signing certificate/p12 password" | gh secret set SIGNING_CERTIFICATE_PASSWORD -R HenryQW/rounds
```

A new certificate gives the next release a new identity: macOS asks for permissions again once, and Sparkle accepts that update by its EdDSA signature only.

`SPARKLE_ED_PRIVATE_KEY` is the private half of the EdDSA key that signs updates. Its public half is `SUPublicEDKey` in `Resources/Info.plist`. The key is in 1Password (account 35brookroad, vault Employee, item "Rounds Sparkle EdDSA key"). To set the secret again:

```sh
op read --account 35brookroad.1password.com "op://Employee/Rounds Sparkle EdDSA key/private key" | gh secret set SPARKLE_ED_PRIVATE_KEY -R HenryQW/rounds
```

Keep the key. Rounds has no Developer ID, so Sparkle accepts an update only with a signature from this key. If the key is lost, no installed copy can update, and users must download the next release by hand.

Set `TAP_TOKEN` in the repository settings, under Secrets and variables > Actions: a fine-grained token with write access to the contents of `HenryQW/homebrew-tap`. Without it the release still publishes, and the tap does not change.

## The Homebrew tap

The tap is the repository `HenryQW/homebrew-tap`. Make it once, empty, on GitHub. The workflow adds `Casks/rounds.rb` from the template `packaging/homebrew/rounds.rb`. Users install with:

```sh
brew trust --tap henryqw/tap && brew install --cask henryqw/tap/rounds
```

A tap is a public GitHub repository whose name starts with `homebrew-`. `brew trust --tap henryqw/tap` lets Homebrew load casks from it. `brew install --cask henryqw/tap/rounds` clones `github.com/HenryQW/homebrew-tap` (the first time only), reads `Casks/rounds.rb`, downloads the disk image from the GitHub release, checks its SHA-256, and copies Rounds to `/Applications`. `brew update` gets new versions of the cask. Homebrew does not review a tap. The tap and the `rounds` repository must be public: Homebrew downloads without a GitHub sign-in.

To check the cask before a release, fill in the template and run `brew style` on it.

The official Homebrew cask repository does not take Rounds: it accepts only apps that pass Gatekeeper, so it needs a Developer ID and notarization.
