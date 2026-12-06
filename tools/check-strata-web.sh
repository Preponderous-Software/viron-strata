#!/usr/bin/env bash
# Fails (exit 1) if the vendored Strata web files differ from what their pins
# in web/strata-kit/ (PIN, SOURCES, patches/) produce, or if the web pin and
# the engine pin disagree. Changes nothing. A single self-contained step for
# CI: `tools/check-strata-web.sh`. See web/strata-kit/update.sh --help.
set -euo pipefail
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/web/strata-kit/update.sh" --check "$@"
