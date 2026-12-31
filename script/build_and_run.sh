#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../apps/blood"
app="$PWD/dist/Today MD.app"
mode="${1:-run}"
case "$mode" in
    --verify)
        bash scripts/test.sh
        bash scripts/build.sh --release
        exit 0 ;;
    run|--debug|--logs|--telemetry) ;;
    *) echo "Usage: $0 [--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac

# A development restart must never discard an open draft.
for pid in $(pgrep -x TodayMD || true); do
    if [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/TodayMD" ]]; then
        echo "This copy of Today MD is open. Quit it before rebuilding." >&2
        exit 1
    fi
done
bash scripts/build.sh --dev
if [[ "$mode" == --debug ]]; then exec lldb -- "$app/Contents/MacOS/TodayMD"; fi
open -n "$app"
case "$mode" in
    --logs|--telemetry) /usr/bin/log stream --style compact --info --predicate 'process == "TodayMD"' ;;
esac
