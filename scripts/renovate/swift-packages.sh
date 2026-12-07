#!/usr/bin/env bash
# Renovate runs this after a Swift package update. Renovate changes only Package.swift, so this
# script moves the pin in Package.resolved for each updated package to the commit that the new
# tag points to. Run it from the repo root.
#
# The script reads tag commits with `git ls-remote` and never runs Swift or package code.
# `swift package resolve` would run the updated package's manifest, and Renovate's worker has a
# key that can write to every repo. The script changes only the pins of packages that
# Package.swift declares. If an update also needs a transitive dependency to move, CI's build
# fails. Run `swift package resolve` on the branch and push the result.
set -euo pipefail

exec node --input-type=module - <<'EOF'
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";

const manifest = readFileSync("Package.swift", "utf8");
const resolved = JSON.parse(readFileSync("Package.resolved", "utf8"));

function fail(message) {
  console.error(`swift-packages: ${message}`);
  process.exit(1);
}

/** Returns whether version `a` is older than `b`. Compares the dotted numbers and ignores any prerelease suffix. */
function older(a, b) {
  const [x, y] = [a, b].map((v) => v.split("-")[0].split(".").map(Number));
  for (let i = 0; i < Math.max(x.length, y.length); i += 1) {
    if ((x[i] ?? 0) !== (y[i] ?? 0)) {
      return (x[i] ?? 0) < (y[i] ?? 0);
    }
  }
  return false;
}

/** Returns the commit that the tag for `version` points to, with or without a `v` prefix. For an annotated tag, `git ls-remote` lists the commit under the ref with a `^{}` suffix. Exits if neither tag exists. */
function commitOf(url, version) {
  const refs = [version, `v${version}`].flatMap((tag) => [`refs/tags/${tag}`, `refs/tags/${tag}^{}`]);
  const lines = execFileSync("git", ["ls-remote", url, ...refs], { encoding: "utf8" }).trim().split("\n");
  const found = lines.filter((line) => line !== "").map((line) => line.split("\t"));
  const commit = found.find(([, ref]) => ref.endsWith("^{}")) ?? found[0];
  if (commit === undefined) {
    fail(`${url} has no tag for ${version}`);
  }
  return commit[0];
}

let moved = 0;
const packages = manifest.matchAll(/\.package\(url: "([^"]+)", (exact|from): "([^"]+)"\)/g);
for (const [, url, requirement, version] of packages) {
  const identity = url.split("/").at(-1).replace(/\.git$/, "").toLowerCase();
  const pin = resolved.pins.find((candidate) => candidate.identity === identity);
  if (pin === undefined) {
    fail(`Package.resolved has no pin for ${identity}. Run \`swift package resolve\`.`);
  }

  // For a `from:` requirement, move the pin only when the pinned version is older than the required one.
  const satisfied =
    requirement === "exact" ? pin.state.version === version : !older(pin.state.version, version);
  if (satisfied) {
    continue;
  }

  pin.state = { revision: commitOf(url, version), version };
  moved += 1;
  console.log(`swift-packages: ${identity} is now ${version} (${pin.state.revision})`);
}

// Like SwiftPM, skip writing Package.resolved when every pin already satisfies the manifest.
if (moved === 0) {
  process.exit(0);
}

// Match SwiftPM's output. Set `originHash` to the SHA-256 of Package.swift, and put a space before
// each key's colon.
resolved.originHash = createHash("sha256").update(manifest).digest("hex");
const text = JSON.stringify(resolved, null, 2).replace(/^(\s*"[^"]+"):/gm, "$1 :");
writeFileSync("Package.resolved", `${text}\n`);
EOF
