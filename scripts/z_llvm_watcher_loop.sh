#!/usr/bin/env bash
set -euo pipefail
exec "${ZIG:-zig}" run "$(dirname -- "$0")/../tools/z_llvm_watcher_loop.zig" -- "$@"
