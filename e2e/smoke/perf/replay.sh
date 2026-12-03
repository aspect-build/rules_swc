#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || $1 != /* || $2 != /* || ! -x $1 || -e $2 || -L $2 ]]; then
  printf 'Usage: %s /absolute/path/to/clone-private-bazel /new/absolute/results-dir\n' "$0" >&2
  exit 2
fi

binary=$1
results=$2
workspace=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
if [[ $results == "$workspace"/* ]]; then
  printf 'Results must be outside the source workspace\n' >&2
  exit 2
fi
mkdir -p "$results"
base="$results/output-base"
cd "$workspace"
if ! awk '/^      "@swc\/core":$/ {
    getline
    getline
    if ($0 == "        version: 1.11.16") found = 1
  } END {exit !found}' pnpm-lock.yaml ||
    ! grep -Fqx '  "@swc/core@1.11.16":' pnpm-lock.yaml; then
  printf 'Expected pinned @swc/core@1.11.16 in the smoke lockfile\n' >&2
  exit 1
fi
shasum -a 256 "$binary" > "$results/bazel.sha256"

check_resources() {
  local free swap
  free=$(memory_pressure -Q | sed -nE 's/.*free percentage: ([0-9]+)%.*/\1/p')
  swap=$(sysctl vm.swapusage | sed -nE 's/.*free = ([0-9]+)(\.[0-9]+)?M.*/\1/p')
  # macOS may retain swap allocation after memory pressure has subsided.
  if [[ ! $free =~ ^[0-9]+$ || ! $swap =~ ^[0-9]+$ ]] ||
      ((free < 50 || swap < 512)); then
    printf 'Refusing to run under memory pressure (free=%s%%, swap=%s MiB; need >=50%% and >=512 MiB)\n' "$free" "$swap" >&2
    return 1
  fi
}

run_arm() {
  local arm=$1 round=$2 target=//perf:$1
  check_resources
  if ! "$binary" --host_jvm_args=-Xmx2048m --output_base="$base" \
      build "$target" --jobs=2 --enable_bzlmod --noenable_workspace --lockfile_mode=off \
      --experimental_darwin_sandbox_clone_private_workers \
      --noexperimental_darwin_sandbox_clone_inputs \
      --strategy=SWCCompile=darwin-sandbox --strategy=SWCWorkerCompile=worker \
      --modify_execution_info='SWCCompile=-no-sandbox' \
      --modify_execution_info='SWCCompile=+no-cache' \
      --modify_execution_info='SWCWorkerCompile=+no-cache' \
      --profile="$results/$arm-$round.profile.gz" \
      >"$results/$arm-$round.log" 2>&1; then
    printf 'Bazel failed: %s\n' "$results/$arm-$round.log" >&2
    return 1
  fi
  if [[ $round != prime ]]; then
    grep -Eq "^INFO: Analyzed target $target \\(0 packages loaded, 0 targets configured\\)\\.$" \
      "$results/$arm-$round.log" || {
      printf 'Target reconfigured: %s %s\n' "$arm" "$round" >&2
      return 1
    }
    local strategy=darwin-sandbox
    if [[ $arm == worker ]]; then strategy=worker; fi
    if ! grep -Eq "^INFO: (103 processes: 103|104 processes: 1 internal, 103) $strategy\.$" \
        "$results/$arm-$round.log" ||
        [[ $(grep -Ec '^INFO: [0-9]+ processes:' "$results/$arm-$round.log") != 1 ]]; then
      printf 'Expected exactly 103 %s actions: %s %s\n' "$arm" "$arm" "$round" >&2
      return 1
    fi
  fi
  grep -E 'Elapsed time:|processes:' "$results/$arm-$round.log"
}

count_outputs() {
  local root=$1
  [[ -d $root && ! -L $root ]] || return 1
  [[ $(find "$root" -type f -name '*.js' | wc -l | tr -d ' ') == 103 ]] || return 1
  [[ $(find "$root" ! -type d ! -type f | wc -l | tr -d ' ') == 0 ]] || return 1
  [[ $(find "$root" -type f | wc -l | tr -d ' ') == 103 ]]
}

compare_outputs() {
  local left=$1 right=$2 i name
  count_outputs "$left" && count_outputs "$right" || {
    printf 'Missing or extra JS outputs: %s %s\n' "$left" "$right" >&2
    return 1
  }
  for ((i=1; i<=103; i++)); do
    printf -v name 'unit%03d.js' "$i"
    cmp "$left/$name" "$right/$name" || return 1
  done
}

preserve_outputs() {
  local arm=$1 round=$2 root backup
  if [[ $arm == cli ]]; then root=$cli; else root=$worker; fi
  backup="$results/$arm-$round-preserved"
  count_outputs "$root" || { printf 'Cannot preserve incomplete %s outputs\n' "$arm" >&2; return 1; }
  [[ ! -e $backup && ! -L $backup ]] || return 1
  mkdir "$backup"
  mv "$root"/*.js "$backup/"
  count_outputs "$backup" || return 1
}

worker_ids() {
  gzip -cd "$results/worker-$1.profile.gz" | grep -oE 'Worker #[0-9]+' | LC_ALL=C sort -u
}

median() {
  local arm=$1 round seconds
  for round in 1 2 3 4; do
    seconds=$(sed -nE 's/^INFO: Elapsed time: ([0-9]+(\.[0-9]+)?)s,.*/\1/p' \
      "$results/$arm-$round.log")
    [[ $seconds =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
    printf '%s\n' "$seconds"
  done | LC_ALL=C sort -n | awk 'NR == 2 {lower = $1} NR == 3 {printf "%.4f", (lower + $1) / 2}'
}

run_arm cli prime
run_arm worker prime
bin=$(readlink "$workspace/bazel-bin")
[[ $bin == "$base"/execroot/*/bazel-out/*/bin && -d $bin ]] || {
  printf 'Bazel output link does not point into the replay output base\n' >&2
  exit 1
}
cli="$bin/perf/cli/src"
worker="$bin/perf/worker/src"
compare_outputs "$cli" "$worker"
mkdir "$results/reference"
cp "$cli"/*.js "$results/reference/"
baseline_ids=$(worker_ids prime)
[[ -n $baseline_ids ]] || { printf 'No worker identity in prime profile\n' >&2; exit 1; }

for round in 1 2 3 4; do
  if ((round % 2)); then arms=(cli worker); else arms=(worker cli); fi
  for arm in "${arms[@]}"; do
    preserve_outputs "$arm" "$round"
    run_arm "$arm" "$round"
    compare_outputs "$cli" "$worker"
    if [[ $arm == cli ]]; then
      compare_outputs "$results/$arm-$round-preserved" "$cli"
    else
      compare_outputs "$results/$arm-$round-preserved" "$worker"
    fi
    compare_outputs "$results/reference" "$cli"
    if [[ $arm == worker && $(worker_ids "$round") != "$baseline_ids" ]]; then
      printf 'Worker profile labels changed in round %s\n' "$round" >&2
      exit 1
    fi
  done
done
cli_median=$(median cli)
worker_median=$(median worker)
awk -v cli="$cli_median" -v worker="$worker_median" 'BEGIN {
  if (cli <= 0) exit 1
  printf "Four balanced warm pairs passed full JS parity. CLI median %.4fs, worker median %.4fs (%.2f%% reduction).\n", cli, worker, 100 * (cli - worker) / cli
  if (worker > cli * 0.90) {
    print "Warm worker median did not beat the symlinked CLI by at least 10%." > "/dev/stderr"
    exit 1
  }
}'
printf 'Logs and profiles: %s\n' "$results"
