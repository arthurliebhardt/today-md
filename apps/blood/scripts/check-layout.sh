#!/bin/bash
# Keep the test-only FFI out of the shipped executable. The fixture constructs
# detached NSViews. It never creates an application, a window or an input event.
set -euo pipefail
cd "$(dirname "$0")/.."
compiler=$(bash scripts/blood.sh --print-path)
mkdir -p .build
work=$(mktemp -d .build/layout.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/native" "$work/src"
cp package.blood "$work/"
cp native/*.h native/*.m "$work/native/"
cp src/*.blood tests/layout_tests.blood "$work/src/"
cat native/appkit.m tests/layout.m > "$work/native/appkit.m"
(cd "$work"; "$compiler" --db "$PWD/.blood" test src/layout_tests.blood --engine native "$@")
