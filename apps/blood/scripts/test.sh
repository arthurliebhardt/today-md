#!/bin/bash
# Non-interactive checks only. The optional Accessibility test is separate.
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/blood.sh test "$@"
bash scripts/check-layout.sh "$@"
