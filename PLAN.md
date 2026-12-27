# Plan

Binnacle is a macOS, iPhone, and iPad app for browsing and operating Kubernetes clusters, built to
be as quick as k9s. This file indexes the documents. [PROGRESS.md](PROGRESS.md) says what works today.

## Documents

- [plans/architecture.md](plans/architecture.md): the targets, how a window gets its data, and
  how the app talks to a cluster.
- [plans/build-system.md](plans/build-system.md): the Makefile, the app bundles, signing, and the
  environment switches for demo data and snapshots.
- [plans/testing.md](plans/testing.md): the unit tests and the kind test cluster with its OIDC
  users.

## Decisions

- **One package, two apps.** Logic lives in `KubeKit` and `StateKit`, which import no AppKit or
  UIKit. The iPhone and iPad app adds its own navigation and reuses the models and detail views.
- **Cards on iPhone and iPad.** The Pods table needs about 1,000 points of width, and an open iPhone
  Duo is at most 951 points wide. A card fits a narrower screen because it puts the object's name
  above the server's other columns.
- **A native client, not `kubectl`.** The app speaks to the API server itself. A sandboxed iOS
  build can't run a subprocess, and parsing `kubectl` output is fragile.
- **Server-side tables.** Every table asks the API server for the columns it would give
  `kubectl get`. A custom resource gets real columns with no code written for it.
- **Releases come from what's running.** The Managed Releases table groups live workloads by their
  labels and annotations, then adds Helm's records. Helm's records alone would leave out charts that
  Argo CD installed, and would show old records for releases that Argo CD took over. The tradeoff is
  that the table can leave out a chart that doesn't label its workloads.
- **One context per window.** A window never mixes clusters, so a destructive action always has
  one obvious target.
- **Every change is confirmed.** Binnacle asks before it deletes, restarts, scales, or edits an
  object, and the dialog shows the object, namespace, and context. For an edit, the dialog also
  shows the changed lines. You can mark a context read-only.
- **Not sandboxed.** The app reads `~/.kube/config` and runs the credential plugins it names
  (`aws`, `gcloud`, `tsh`), which the sandbox forbids. It ships with a Developer ID signature
  and notarization instead of through the App Store.
- **Imported credentials stay on the iPhone or iPad.** The app stores each imported context in the
  Keychain, readable only while the device is unlocked and never copied to another device. It can't run
  credential plugins. For a context
  that uses kubelogin, the app reads the settings in the plugin's arguments and signs in to the OIDC
  provider directly. The tokens from a sign-in also stay on the device. The import lists each context that needs another plugin and gives the reason it
  can't be imported.
- **Context sync is off until the user turns it on.** The Mac app can copy its contexts to the
  user's iCloud Keychain, and the iPhone and iPad app then shows them. A context can contain cluster
  administrator credentials, so the user decides whether to copy them off the Mac.
- **System chrome.** The sidebar, toolbar, and navigation stack are system controls and follow
  light and dark mode. Only cluster data (table cells, logs, YAML) is monospaced.

## Later

- For a managed release: a table of its objects, and a page with its history, values, manifest, and
  notes.
- Rethink filter chips. Only `-l` label selectors become chips, while patterns and `!` patterns
  stay as typed text, so the field mixes two kinds of filter in a way that's hard to predict. One
  option is to make every filter a chip on Return, so several patterns can combine. Another is to
  drop chips and show the active label selector some other way.
