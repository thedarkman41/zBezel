#!/bin/zsh
# Unit test for the BezelAgent health classification + self-heal decision
# (AgentHealth.swift). This repo builds via swiftc and has no test target, so
# this compiles the pure, dependency-free logic together with the test and runs
# it. Exits non-zero if any check fails.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
[[ -f "$REPO/Sources/AgentHealth.swift" ]] || { echo "not the Bezel repo: $REPO" >&2; exit 1; }

# Build scratch stays on the repo volume (Faraday), not the internal disk, and
# is removed on exit.
OUT="$REPO/build/selftest"
rm -rf "$OUT"; mkdir -p "$OUT"
trap 'rm -rf "$OUT"' EXIT

# The test carries top-level code, which swiftc only allows in a file named
# main.swift once more than one file is compiled, so stage it under that name.
cp "$REPO/Sources/AgentHealth.swift" "$OUT/AgentHealth.swift"
cp "$REPO/Tests/bezel-health-selftest.swift" "$OUT/main.swift"

swiftc -o "$OUT/selftest" "$OUT/AgentHealth.swift" "$OUT/main.swift"
"$OUT/selftest"

# PC→Mac drag: remote-path escaping and agent JSON parsing (MacDragReceive.swift).
cp "$REPO/Sources/MacDragReceive.swift" "$OUT/MacDragReceive.swift"
cp "$REPO/Tests/pc2mac-selftest.swift" "$OUT/main.swift"
swiftc -o "$OUT/pc2mac-selftest" "$OUT/MacDragReceive.swift" "$OUT/main.swift"
"$OUT/pc2mac-selftest"
