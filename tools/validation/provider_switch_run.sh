#!/usr/bin/env bash
set -euo pipefail
repo=${ZLLVM_PROJECT_ROOT:?}
out=${ZLLVM_RUN_ROOT:?}
work=${ZLLVM_TEMP_ROOT:?}
batch=$repo/local-state/validations/zig-object-emission-20261121/batch-01
mode=$1 input=$2 digest=$3
exec 5>"$out/native-launch.log"
export BASH_XTRACEFD=5
set -x
mkdir -p -- "$out/commands"
driver=$work/provider-switch
"$ZIG" build-exe -O ReleaseFast "$repo/tools/provider_switch.zig" "-femit-bin=$driver"
"$driver" identity "$mode" "$input" "$digest"
if [[ $mode == report ]]; then
    exec "$driver" report "$input" "$digest"
fi
[[ $mode == link || $mode == measure ]]
export SWITCH_ARCHIVED_PROVIDER
SWITCH_ARCHIVED_PROVIDER=$(jqz -er '.providers.unchanged.path' "$batch/g3-inputs-01/providers.json")
export SWITCH_RANGE_INPUTS_SHA256=$digest
export SWITCH_ARCHIVED_OBJECT="$repo/local-state/tmp/validations/pointer-constants-compile-time-20261120/batch-01/g3-baseline-01/.workspaces/checks/build/local/o/09ade2befa690b94873a94ccf619a646/z_llvm_zcu.o"
export SWITCH_CANDIDATE_PROVIDER="$work/candidate"
mkdir -p -- "$out/link" "$work/link"
cp -- "$input" "$out/inputs.json"
if [[ $mode == link ]]; then exec "$driver" link; fi
mkdir -p -- "$out/pmu" "$out/products"
prior=$batch/provider-instruction-cost-01/measure-01/identities.txt
export SWITCH_HISTORICAL_COHORT
SWITCH_HISTORICAL_COHORT=$(awk '$1=="76f196afbfcf4d408b91e2f1650932de2c3c834a1344467752b25f032fa171b2" {print $2; n++} END {if(n!=1) exit 1}' "$prior")
jqz -pe 'each | where(.argv[0]=="/usr/lib/llvm-22/bin/llvm-extract") | .argv' "$batch/provider-cost-screen-01/screen-02/commands.json" > "$work/extract.json"
exec /usr/bin/taskset -c 6 "$driver" measure
