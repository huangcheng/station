#!/usr/bin/env bash
# The deployment's own checks, in one command: the container entry point,
# then the live upgrade rehearsal. What the Erlang suite cannot see, because
# it never runs the release.
set -euo pipefail
cd -P "$(dirname "$0")/.."

./scripts/test-entrypoint.sh
./scripts/test-upgrade.sh
