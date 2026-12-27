# Build system

`swift build` compiles the package, `build.sh` assembles and signs the Mac app's bundle, and the
`Makefile` drives both. For the Mac app, Xcode supplies only the toolchain. XcodeGen and
`xcodebuild` build the iPhone and iPad app. `.xcode-version` names
the Xcode the Makefile selects.

## Targets

| Command | Result |
| --- | --- |
| `make check` | Compiles. No bundle and no signing. |
| `make ios` | Builds the iPhone and iPad app for the simulator in `build/ios`, with an ad hoc signature. |
| `make ios-project` | Writes `Mobile/BinnacleMobile.xcodeproj`, which you can open in Xcode. |
| `make test` | Runs the unit tests against recorded API responses. |
| `make test-kind` | Creates the kind test cluster if it isn't running, then runs `KindTests` against it. See [testing.md](testing.md). |
| `make build` | Assembles and signs `build/Binnacle.app` from a debug build. |
| `make run` | Builds the optimized app and opens it. |
| `make install` | Copies the app to `/Applications`. |
| `make icon` | Draws both apps' icons with `scripts/make-icon.swift`. |
| `make ios-archive` | Builds `build/Binnacle.xcarchive`, a signed release archive of the iPhone and iPad app. |
| `make testflight` | Runs `make ios-archive`, then uploads the archive to TestFlight. |
| `make dist` | Signs with Developer ID, notarizes, staples, and zips into `dist/`. |

`make help` lists the rest.

## The bundle

`build.sh` copies the executable and `Resources/Info.plist` into `build/Binnacle.app`, stamps the
version from the tag at `HEAD`, or from `VERSION` when there is no tag, and signs with the
entitlements in `Binnacle/Binnacle.entitlements`. The app is not sandboxed, because it reads
`~/.kube/config` and runs the credential plugins that file names.

A local build is signed ad hoc unless `DEV_IDENTITY` names a certificate.

Syncing contexts to iPhone and iPad needs a provisioning profile, because the Mac app shares the
iPhone app's Keychain group. Set `PROVISION_PROFILE` to the profile's path, and set `DEV_IDENTITY`
to the name of a certificate that the profile includes. In any other build, Settings shows an error
when you turn on sync.

## The iPhone and iPad app

`Mobile/project.yml` describes the app, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) writes
the Xcode project from it. Change settings in `project.yml`, because the next `make ios` overwrites
the project. Git ignores the project. `mise install` installs XcodeGen.

Xcode reads package versions from inside the project and ignores the repository's
`Package.resolved`. `make ios-project` copies that file into the project, and `make ios` stops
`xcodebuild` from resolving newer versions. Both apps then use the same package versions.

### TestFlight

`make testflight` builds a signed archive and uploads it to App Store Connect. The build appears in
TestFlight after App Store Connect processes it. To upload from Xcode instead, run
`make ios-archive`, open `build/Binnacle.xcarchive`, and choose **Distribute App**. CI doesn't upload
builds.

Before the first upload:

1. In Xcode's Accounts settings, sign in with an Apple account that belongs to the team in
   `Mobile/project.yml`. Xcode uses the account to create the certificates and profiles that it needs.
2. In App Store Connect, create an app with the bundle ID `com.coderinserepeat.binnacle`.

Both apps take their version from the tag at `HEAD`, or from `VERSION` when there is no tag. The build
number is the time of the build in UTC.

The app contains two declarations for Apple:

- `Mobile/App/PrivacyInfo.xcprivacy` states that Binnacle collects no data. It also lists why the app
  uses certain APIs, such as `UserDefaults`, because Apple requires a reason for them. Update the file
  when the app starts to use another API that requires a reason.
- `ITSAppUsesNonExemptEncryption` is `false`, because the app uses only the encryption in Apple's
  operating systems.

## Releasing

To release, bump `VERSION` on `main`, then publish a GitHub release with a new `vX.Y.Z` tag.
The `release-notes` skill (`.claude/skills/release-notes/SKILL.md`) prepares the `VERSION` bump
and the release. The skill:

1. Drafts plain-language notes from the changes since the last tag and shows them to you.
2. Opens the `VERSION` bump PR and puts the notes in a draft release.
3. Asks whether to merge the bump PR and, if you say yes, merges it after its checks pass.
4. Pins the draft to the bump PR's merge commit after the PR merges.

You publish the draft.

Publishing the release starts `.github/workflows/release.yml`. It imports the Developer ID
certificate into a temporary keychain and runs `make dist`, which signs, notarizes, and staples
the app, then zips it. It then attests the zip and attaches the zip and its checksum to the
release.

The workflow reads its secrets from the `release` environment:

| Secret | Contents |
| --- | --- |
| `BUILD_CERTIFICATE_BASE64` | The Developer ID Application certificate and key, as a base64 `.p12`. |
| `P12_PASSWORD` | The `.p12` file's password. |
| `NOTARY_KEY_P8` | The App Store Connect API key, as the text of its `.p8` file. |
| `NOTARY_KEY_ID` | The API key's ID. |
| `NOTARY_ISSUER_ID` | The API key's issuer ID. |
| `PROVISION_PROFILE_BASE64` | A Developer ID provisioning profile for `com.coderinserepeat.binnacle`, in base64. |

`make dist` also runs on a Mac. It needs:

- a Developer ID certificate in the keychain;
- an App Store Connect API key that `make notary-setup` stored;
- a `vX.Y.Z` tag on `HEAD` that matches the `VERSION` file.

Pass your team ID:

```bash
make dist TEAM_ID=<team id>
```

## Continuous integration

`.github/workflows/ci.yml` runs `make check`, `make test`, and `make ios` on every pull
request and every push to `main`.

## Dependency updates

[Renovate](https://docs.renovatebot.com) opens pull requests for dependency updates.
`renovate.json` extends the shared preset `github>bojanrajkovic/renovate-config` and adds rules
for Xcode and Swift packages. With the preset, Renovate merges minor, patch, and digest updates
once their checks pass. Major updates, and minor updates to 0.x versions, wait for a person.

| Dependency | File | Merges on its own |
| --- | --- | --- |
| kubectl, kubelogin, XcodeGen | `mise.toml` | Minor and patch |
| kind | `mise.toml` | Patch, because kind is still 0.x |
| Actions | `.github/workflows/` | Minor, patch, and digest |
| Swift packages | `Package.swift` | No |
| Xcode | `.xcode-version` | No |

Swift package updates wait for a person, because Binnacle builds the Shell tab on libghostty. After
each update, someone tests the Shell tab by hand. Xcode updates wait too: the new Xcode has to be installed on each Mac that
builds Binnacle before the update merges.

Renovate finds Swift packages by reading `.package(url:)` calls, so `Package.swift` declares
every dependency with one. Renovate changes only `Package.swift`, so
`scripts/renovate/swift-packages.sh` runs as a post-upgrade task. For each updated package, it
moves the pin in `Package.resolved` to the commit that the new tag points to. It reads tags with
`git ls-remote` instead of running `swift package resolve`, which would run the new version's
manifest on a Renovate worker that has a key to write to every repository.

## Environment switches

Set these when running the built executable, `build/Binnacle.app/Contents/MacOS/Binnacle`.

| Variable | Effect |
| --- | --- |
| `BINNACLE_DEMO=1` | Shows invented data and contacts no cluster. The iPhone and iPad app reads it too. |
| `BINNACLE_SNAPSHOT_DIR=<directory>` | Writes a PNG of every screen, light and dark, into the directory and exits. |
| `BINNACLE_SNAPSHOT_SCENES=<prefixes>` | With `BINNACLE_SNAPSHOT_DIR`, renders only the scenes whose names start with one of these comma-separated prefixes. |

Set `BINNACLE_SCREEN` to choose the page that the iPhone and iPad app opens at launch, so a script
can take a screenshot of that page. The value is `types`, `releases`, `objects`, or a detail tab's
name, such as `Logs` or `History`. `objects` opens the list of a release's objects. To pass the
variable through `simctl`, set `SIMCTL_CHILD_BINNACLE_SCREEN`.

Snapshots without `BINNACLE_DEMO` render the kubeconfig's current context and only read from it.
Use `BINNACLE_DEMO=1` for anything that goes in a document.

### How snapshots work

Each scene opens a real window far off screen, waits for it to settle, and captures it with
ScreenCaptureKit. A window drawn offscreen with `cacheDisplay` would miss Liquid Glass, sidebar
materials, and dark-mode label colors, which macOS draws only for windows on screen.

Capturing needs Screen Recording permission for the app that launches the snapshot run, such as
Terminal or the Claude app. Without the permission, the run fails with a message that gives the
setting's location: System Settings > Privacy & Security > Screen & System Audio Recording. Allow
the app there and run again. Binnacle needs the permission only for snapshot runs.

Alerts, menus, and popovers are separate windows and don't appear in snapshots. Check those in the
running app.
