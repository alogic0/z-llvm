#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
exec "${ZIG:-zig}" run tools/run_abi_differential.zig -- "$@"
