#!/usr/bin/env bash
# Runs the Benchmarks package's tests built against the base SDK and against the head SDK, interleaved on one simulator,
# so that each round of the two sees the same simulator state. The order flips every round, so neither side always runs
# first. Each run's output goes to <out>/<side>/<round>.log.
#   $1 the base build's derived data folder, or "-" to run the head alone
#   $2 the head build's derived data folder
#   $3 simulator UDID
#   $4 output directory
#   $5 number of rounds
# BASE_SDK is the base SDK checkout the base build was made from, BENCH_ITERATIONS the iterations of each benchmark,
# BENCH_CONFIGURATION the build configuration (Release when unset), SANITIZER a sanitizer the builds were made with,
# such as Thread for Thread Sanitizer, RUN_LIMIT the seconds one run may take, and WORK_ROUNDS the rounds that also count
# work (every round when unset): the counts are exact, so a few rounds show they hold.
set -euo pipefail
base_build=$1
head_build=$2
udid=$3
out=$4
rounds=$5
package=$(cd "$(dirname "$0")/../../Benchmarks" && pwd)

# Runs one side's tests once, stopping them after RUN_LIMIT seconds (15 minutes when unset).
#   $1 side name, $2 derived data folder, $3 round number
run_tests() {
  (
    cd "$package"
    if [ "$1" = base ]; then export COUNTLY_SDK_PATH="$BASE_SDK"; fi
    sanitizer=()
    if [ -n "${SANITIZER:-}" ]; then sanitizer=("-enable${SANITIZER}Sanitizer" YES); fi
    if [ -n "${WORK_ROUNDS:-}" ] && [ "$3" -gt "$WORK_ROUNDS" ]; then
      sanitizer+=(-skip-testing:CountlyBenchmarks/WorkCountBenchmarks)
    fi
    perl -e 'alarm shift; exec @ARGV' "${RUN_LIMIT:-900}" env TEST_RUNNER_BENCH_ITERATIONS="${BENCH_ITERATIONS:-10}" \
      xcodebuild test-without-building -scheme CountlyBenchmarks-Package -configuration "${BENCH_CONFIGURATION:-Release}" \
      -destination "id=$udid" -derivedDataPath "$2" -parallel-testing-enabled NO -collect-test-diagnostics never \
      ${sanitizer[@]+"${sanitizer[@]}"}
  )
}

# Runs one side's tests and keeps the output in <out>/<side>/<round>.log. A run that fails, hangs or has to restart the
# test process is tried once more, since a simulator sometimes stalls a test run that would pass.
#   $1 side name, $2 derived data folder, $3 round number
run_side() {
  local log="$out/$1/$3.log"
  mkdir -p "$out/$1"
  for attempt in 1 2; do
    if run_tests "$1" "$2" "$3" > "$log" 2>&1 && ! grep -q 'Restarting after unexpected exit' "$log"; then
      echo "round $3 $1: $(grep -c 'COUNTLY_BENCH' "$log") timings, $(grep -c 'COUNTLY_WORK' "$log") work counts"
      return 0
    fi
    grep -E 'error|failed|Restarting' "$log" | tail -n 20 || tail -n 20 "$log"
    echo "::warning::The $1 benchmarks did not finish in round $3, attempt $attempt"
  done
  echo "::error::The $1 benchmarks failed twice in round $3"
  exit 1
}

for round in $(seq 1 "$rounds"); do
  if [ "$base_build" = "-" ]; then
    run_side head "$head_build" "$round"
  elif [ $((round % 2)) -eq 1 ]; then
    run_side base "$base_build" "$round"
    run_side head "$head_build" "$round"
  else
    run_side head "$head_build" "$round"
    run_side base "$base_build" "$round"
  fi
done
