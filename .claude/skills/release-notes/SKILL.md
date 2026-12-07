---
name: release-notes
description: Write plain-language notes for Binnacle's next release, put them in a draft GitHub release, and open the VERSION bump PR. Use when the maintainer asks for release notes, asks to cut or prepare a release, or mentions the next version.
---

# Release notes

A Binnacle release starts when the maintainer publishes a GitHub release with a new `vX.Y.Z` tag. Publishing runs `.github/workflows/release.yml`, which builds, notarizes, and attaches the app. The build fails unless the `VERSION` file on the tagged commit matches the tag. [plans/build-system.md](../../../plans/build-system.md#releasing) describes the workflow.

This skill writes release notes in plain language for people who use Binnacle. It puts them in a draft release, opens a PR that bumps `VERSION`, and pins the draft to that PR's merge commit. The maintainer publishes the release. Never publish it yourself.

```mermaid
flowchart LR
  G[Gather changes] --> D[Draft notes and version]
  D --> A{Maintainer approves?}
  A -- changes --> D
  A -- yes --> W[Bump PR + draft release]
  W --> M[You or the maintainer merges the bump PR]
  M --> P[Pin the draft to the merge commit]
  P --> X[Maintainer publishes]
```

## 1. Gather

```sh
git fetch --tags origin main
git describe --tags --abbrev=0 --match 'v[0-9]*' origin/main   # the last release's tag; fails when none exists
git log --format='%h %s' <last-tag>..origin/main
```

When no tag exists, this release is the first, and it covers every commit on `main`.

PRs are squash-merged, so a commit subject that ends in `(#N)` came from PR N. Read that PR's body (`gh pr view <N> --json title,body`), because the commit subject alone rarely says enough about what changed. A commit without `(#N)` was pushed to `main` directly. Read its body instead (`git show -s --format=%B <sha>`).

Note the SHA of `origin/main` that the notes cover. Step 5 uses it to find commits that merged after you drafted the notes.

Look for changes that make users act before they upgrade:

```sh
git diff <last-tag>..origin/main -- Package.swift Resources/Info.plist Binnacle/Binnacle.entitlements
```

These changes belong in **Before you upgrade**:

- a higher minimum macOS version
- a new entitlement or permission prompt
- a change to how Binnacle reads `~/.kube/config` or runs credential plugins

## 2. Draft

Write for someone who uses Binnacle to look at their clusters, not for a developer.

**The first release** describes the app instead of listing changes. Write a short paragraph on what Binnacle is, then list its features grouped by screen. [PROGRESS.md](../../../PROGRESS.md) records what works.

**Later releases** list changes since the last tag, grouped by what a user notices:

- `## What's new`: things they can now do.
- `## What works now`: fixed bugs.
- `## What looks different`: changes to how a screen looks or behaves.

Write one line per change in plain words, and end it with `(#N)` when the change came from a PR. Name the screen or action, not the module or target. Leave out empty sections.

Leave out refactors and `chore`, CI, build, test, and docs changes unless they change what a user sees. Leave out Renovate's dependency updates unless the PR or the dependency's changelog describes a change that users would notice. For example, if a swift-nio-ssl update fixes a TLS bug that stopped some clusters from connecting, add a line under **What works now**.

Put `## Before you upgrade` above the other sections when a change from step 1 needs the user to act. Say what changed and what to do.

End the notes with this footer, and fill in the version:

````markdown
## Install

Download `Binnacle-X.Y.Z-macos-arm64.zip` and its `.sha256` file from this release, then check them:

```sh
shasum -a 256 -c Binnacle-X.Y.Z-macos-arm64.zip.sha256
gh attestation verify Binnacle-X.Y.Z-macos-arm64.zip --repo bojanrajkovic/binnacle
```

The second command succeeds only when this repository's Release workflow built that exact zip.
````

The repository is public. Never put real cluster names, context names, hostnames, namespaces, or user names in the notes. Use the invented data that `BINNACLE_DEMO=1` shows, as the screenshots and docs do.

Propose a version. Before 1.0, bump the minor version when the release has a **Before you upgrade** section or a large new feature, and bump the patch version otherwise. The first release is `0.1.0`.

Show the maintainer the version and the notes. Revise them until the maintainer approves. Write to GitHub only after that.

## 3. Bump VERSION

When `VERSION` on `main` already contains the new version, as it does for `0.1.0`, skip to step 4.

Otherwise, create a branch from `origin/main`, change only `VERSION`, and open a PR titled `Release X.Y.Z`. In the PR body, say that this PR must merge before the `vX.Y.Z` release can build, because the build checks `VERSION` against the tag.

## 4. Create the draft release

Save the notes to a file, then create the draft:

```sh
gh release create vX.Y.Z --draft --target main --title "Binnacle X.Y.Z" --notes-file <file>
```

GitHub creates a draft's tag when the draft is published, on the draft's target commit. `--target main` is a placeholder until step 5 pins the draft to a commit.

If you skipped step 3, go straight to step 5. Otherwise, ask the maintainer whether you should merge the bump PR. If they say no, wait for them to tell you that the bump PR has merged. If they say yes, wait for the bump PR's checks to finish, then squash-merge it:

```sh
ci-wait <N>                  # exits 0 when every check passes
gh pr merge <N> --squash
```

If a check fails, show the maintainer the failure and stop.

## 5. Pin the draft

After the bump PR merges, list the commits that merged since you drafted the notes, then pin the draft to the tip of `origin/main`:

```sh
git fetch origin main
git log --format='%h %s' <covered-sha>..origin/main   # the bump PR, plus any commits merged after you drafted the notes
gh release edit vX.Y.Z --target <sha of origin/main>
```

If a user-visible change merged after `<covered-sha>`, add it to the notes and update the draft with `gh release edit vX.Y.Z --notes-file <file>`. Show the maintainer what you added.

Because the draft is pinned, publishing tags the commit that the notes describe, even if another PR merges first. Tell the maintainer the draft is ready to publish.
