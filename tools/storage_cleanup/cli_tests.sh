#!/usr/bin/env bash
set -euo pipefail
project=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
export ZLLVM_PROJECT_ROOT="${ZLLVM_PROJECT_ROOT:-$project}"
"${ZIG:-zig}" run "$project/tools/storage_product_cli_tests.zig" -- collection "$@"
exec "${ZIG:-zig}" run "$project/tools/storage_product_cli_tests.zig" -- generated "$@"
