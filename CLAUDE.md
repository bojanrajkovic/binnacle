# Working in this repository

Binnacle is a macOS app for browsing and operating Kubernetes clusters. It is a Swift package:
Swift 6 language mode, macOS 26 or newer, no Xcode project.

Read [PLAN.md](PLAN.md) and [PROGRESS.md](PROGRESS.md) first. Read
[plans/architecture.md](plans/architecture.md) before changing code.

## Documentation

* PLAN.md is the index to the documentation. In-depth documents go in `plans/`.

* PROGRESS.md records what works and what doesn't.

* Documents describe the code as it is. When a fact changes, replace the stale lines.

* Screenshots, fixtures, and docs use invented cluster data. Run the app with `BINNACLE_DEMO=1`
  to get it.

## Testing against clusters

* Unit tests never contact a cluster. They decode recorded API responses from `Tests/*/Fixtures`.

* `make test-kind` runs `KindTests` against the local kind cluster.

* When you exercise the app against a real cluster, only read. Deleting, restarting, and scaling
  are for a local `kind` cluster.

## Target layout

* Logic goes in a `*Kit` target with no UI, so it is testable without a window.

* Each feature's views go in its own `*UI` target. A `*UI` target never imports another
  feature's `*UI` target. `BinnacleUI` is the exception: any `*UI` target may import it.

* The `Binnacle` executable target is the only place features meet.

* Models are `@Observable @MainActor` classes. There is no `ObservableObject`.

## Build and test

* `make check` compiles. `make test` runs the tests. Run both after every change.

* `make build` assembles and signs `build/Binnacle.app`. `make run` builds the optimized app and
  opens it.

* For a UI change, also look at the result. Run the built executable with
  `BINNACLE_SNAPSHOT_DIR=<directory>` to write PNGs of every screen without opening the app.
  [plans/build-system.md](plans/build-system.md) lists the other switches.

* Tests go where logic can be wrong: decoding, filtering, sorting, command parsing, port-forward
  framing. Use swift-testing (`@Test`, `#expect`).
