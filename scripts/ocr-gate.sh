#!/usr/bin/env bash
# ocr gate for one commit: resolve the review scope and rules with ocr
# (no LLM), then print the diff the reviewer must read. Exit 0 when ocr
# finds reviewable files and the diff is produced; the review itself is
# the reviewer's job, recorded in the commit's gate log.
#
# Usage: scripts/ocr-gate.sh <commit>     # one commit vs its parent
#        scripts/ocr-gate.sh <from> <to>  # a range
# Env:   OCR_GATE_LOG (default: git rev-parse --git-dir)/ocr-gate/<sha>.log
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

if [[ $# -eq 1 ]]; then
    RANGE_ARGS=(--commit "$1")
    GIT_RANGE=("$1~1" "$1")
    LABEL="$1"
elif [[ $# -eq 2 ]]; then
    RANGE_ARGS=(--from "$1" --to "$2")
    GIT_RANGE=("$1" "$2")
    LABEL="$1..$2"
else
    echo "usage: $0 <commit> | <from> <to>" >&2
    exit 2
fi

command -v ocr >/dev/null || { echo "ocr is required" >&2; exit 2; }

OUT="$(git rev-parse --git-dir)/ocr-gate"
mkdir -p "$OUT"
SHA=$(git rev-parse --short "$LABEL" 2>/dev/null || echo "$LABEL" | tr '..' '-')
LOG="$OUT/${SHA}.log"

{
    echo "# ocr gate — $LABEL"
    echo "# date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo
    echo "## scope"
    ocr delegate preview "${RANGE_ARGS[@]}" --format text 2>&1
    echo
    echo "## rules (resolved per file)"
    # one rule resolution per reviewable file, so the reviewer sees the
    # exact rules ocr would have applied
    ocr delegate preview "${RANGE_ARGS[@]}" --format json 2>/dev/null \
        | python3 -c '
import json,sys
d=json.load(sys.stdin)
for f in d.get("reviewable_files",[]):
    sys.stdout.write(f["path"]+"\0")' \
        | xargs -0 -r ocr delegate rule "${RANGE_ARGS[@]}" 2>&1 || true
    echo
    echo "## diff"
    git --no-pager diff --no-ext-diff "${GIT_RANGE[@]}" -- . ':(exclude)*.md' 2>&1
} > "$LOG"

echo "gate log: $LOG"
grep -oE '^# Files \([0-9]+ reviewable' "$LOG" | grep -oE '[0-9]+' | xargs -I{} echo "reviewable files: {}"
