#!/usr/bin/env bash
# Deletes the binnacle-test kind cluster and the build/kind directory.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
kind=$(mise which kind 2>/dev/null || command -v kind)

"$kind" delete cluster --name binnacle-test
rm -rf "$root/build/kind"
