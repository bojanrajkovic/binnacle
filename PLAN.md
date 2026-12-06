# Plan

Binnacle is a macOS app for browsing and operating Kubernetes clusters, built to be as quick as
k9s. This file indexes the documents. [PROGRESS.md](PROGRESS.md) says what works today.

## Documents

- [plans/architecture.md](plans/architecture.md): the targets, how a window gets its data, and
  how the app talks to a cluster.
- [plans/build-system.md](plans/build-system.md): the Makefile, the app bundle, signing, and the
  environment switches for demo data and snapshots.
- [plans/testing.md](plans/testing.md): the unit tests and the kind test cluster with its OIDC
  users.

## Decisions

- **macOS first.** iPadOS and iOS come later. Logic lives in `KubeKit` and `StateKit`, which
  import no AppKit, so a second platform adds views and reuses the rest.
- **A native client, not `kubectl`.** The app speaks to the API server itself. A sandboxed iOS
  build can't run a subprocess, and parsing `kubectl` output is fragile.
- **Server-side tables.** Every table asks the API server for the columns it would give
  `kubectl get`. A custom resource gets real columns with no code written for it.
- **One context per window.** A window never mixes clusters, so a destructive action always has
  one obvious target.
- **Every change is confirmed.** Delete, restart, and scale ask first and name the object,
  namespace, and context. A context can be marked read-only.
- **Not sandboxed.** The app reads `~/.kube/config` and runs the credential plugins it names
  (`aws`, `gcloud`, `tsh`), which the sandbox forbids. It ships with a Developer ID signature
  and notarization instead of through the App Store.
- **System chrome.** The sidebar, toolbar, and navigation stack are system controls and follow
  light and dark mode. Only cluster data (table cells, logs, YAML) is monospaced.

## Later

- Editing YAML and applying it.
- Helm releases.
- iPadOS and iOS.
- Rethink filter chips. Only `-l` label selectors become chips, while patterns and `!` patterns
  stay as typed text, so the field mixes two kinds of filter in a way that's hard to predict. One
  option is to make every filter a chip on Return, so several patterns can combine. Another is to
  drop chips and show the active label selector some other way.
