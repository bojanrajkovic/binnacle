# Build system

`swift build` compiles the package, `build.sh` assembles and signs the app bundle, and the
`Makefile` drives both. Xcode supplies only the toolchain. `.xcode-version` names
the Xcode the Makefile selects.

## Targets

| Command | Result |
| --- | --- |
| `make check` | Compiles. No bundle and no signing. |
| `make test` | Runs the unit tests against recorded API responses. |
| `make test-kind` | Creates the kind test cluster if it isn't running, then runs `KindTests` against it. See [testing.md](testing.md). |
| `make build` | Assembles and signs `build/Binnacle.app` from a debug build. |
| `make run` | Builds the optimized app and opens it. |
| `make install` | Copies the app to `/Applications`. |
| `make icon` | Draws `build/AppIcon.icns` with `scripts/make-icon.swift`. |
| `make dist` | Signs with Developer ID, notarizes, staples, and zips into `dist/`. |

`make help` lists the rest.

## The bundle

`build.sh` copies the executable and `Resources/Info.plist` into `build/Binnacle.app`, stamps the
version from the tag at `HEAD`, or from `VERSION` when there is no tag, and signs with the
entitlements in `Binnacle/Binnacle.entitlements`. The app is not sandboxed, because it reads
`~/.kube/config` and runs the credential plugins that file names.

A local build is signed ad hoc unless `DEV_IDENTITY` names a certificate.

## Releasing

To release, bump `VERSION` on `main`, then publish a GitHub release with a new `vX.Y.Z` tag.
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

`make dist` also runs on a Mac. It needs:

- a Developer ID certificate in the keychain;
- an App Store Connect API key that `make notary-setup` stored;
- a `vX.Y.Z` tag on `HEAD` that matches the `VERSION` file.

Pass your team ID:

```bash
make dist TEAM_ID=<team id>
```

## Continuous integration

`.github/workflows/ci.yml` runs `make check` and `make test` on every pull request and every
push to `main`.

## Environment switches

Set these when running the built executable, `build/Binnacle.app/Contents/MacOS/Binnacle`.

| Variable | Effect |
| --- | --- |
| `BINNACLE_DEMO=1` | Shows invented data and contacts no cluster. |
| `BINNACLE_SNAPSHOT_DIR=<directory>` | Writes a PNG of every screen, light and dark, into the directory and exits. |
| `BINNACLE_SNAPSHOT_SCENES=<prefixes>` | With `BINNACLE_SNAPSHOT_DIR`, renders only the scenes whose names start with one of these comma-separated prefixes. |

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
