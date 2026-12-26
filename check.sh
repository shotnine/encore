#!/usr/bin/env bash
# Tests the sorting, naming, lyrics timing and queue code (the sections run side by side).
set -uo pipefail
cd "$(dirname "$0")/Dev"
export PATH=~/.local/share/swiftly/bin:$HOME/.local/bin:$PATH
swift build -c release 2>&1 | grep -E 'error|Compiling|omplete' | tail -15
[[ ${PIPESTATUS[0]} == 0 ]] || exit 1
export ENCORE_CACHE=${ENCORE_CACHE:-$(mktemp -d)}
timeout 50 .build/release/encore-dev fetch   # once, so the sections share it
out=$(mktemp -d); pids=(); bad=0
for s in sort name timing basics speed edit; do timeout 60 .build/release/encore-dev $s >"$out/$s" 2>&1 & pids+=($!); done
for p in "${pids[@]}"; do wait "$p" || bad=1; done
cat "$out"/{sort,name,timing,basics,speed,edit}; rm -r "$out"; exit $bad
