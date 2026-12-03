#!/bin/bash
# Build TDengine's pure-Go community tool (taoskeeper, metrics exporter on 6043).
#
# taoskeeper uses the taosRestful driver and is built with CGO_ENABLED=0, so it
# is a static binary: no libtaos/libtaosnative, no CentOS 7 container required.
# It runs in parallel with build-core.sh in the workflow.
#
# taosAdapter is NOT built here: it cgo-links against libtaosnative/taos.h, so it
# is produced by build-core.sh next to the libraries it needs.
#
# Usage: bash .github/scripts/build-go.sh
# Requires: go on PATH (>= the version in tools/keeper/go.mod).
# Output: debug/build/bin/taoskeeper

set -euxo pipefail

TD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if ! command -v go >/dev/null 2>&1; then
  echo "ERROR: go not found on PATH; install Go or use actions/setup-go" >&2
  exit 1
fi
go version

mkdir -p "${TD_ROOT}/debug/build/bin"
CGO_ENABLED=0 go -C "${TD_ROOT}/tools/keeper" build -trimpath -buildvcs=false \
  -o "${TD_ROOT}/debug/build/bin/taoskeeper" .

echo ">>> Smoke test taoskeeper"
timeout 15 "${TD_ROOT}/debug/build/bin/taoskeeper" -V

echo ">>> Done (Go tools):"
ls -lh "${TD_ROOT}/debug/build/bin/taoskeeper"
