#!/usr/bin/env bash
# The console's whole test suite: the service's, then the app's, then a
# build. One command, so a plan's task can name it and a person can run it.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

echo "== backend"
(cd "$ROOT/console/backend" && uv run pytest -q)

echo "== frontend"
(cd "$ROOT/console/frontend" && npx vitest run --passWithNoTests)

echo "== build"
(cd "$ROOT/console/frontend" && npm run build >/dev/null)
echo "console: all green"
