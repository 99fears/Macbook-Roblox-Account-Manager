#!/bin/bash
# Compiles the app sources with Tests/main.swift and runs the checks. Nothing is installed.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# App.swift holds the app's own entry point, so it's left out.
SOURCES=()
for f in Sources/MacAccountManager/*.swift; do
  [ "$(basename "$f")" = App.swift ] || SOURCES+=("$f")
done

swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" "${SOURCES[@]}" Tests/main.swift -o "$TMP/tests"
RAM_DATA_DIR="$TMP/data" "$TMP/tests"   # never the real accounts folder
