#!/bin/bash
#
# Benchmark: CPU performance inside microVMs.
#
# Measures single-core, multi-core workloads, and exec round-trip overhead
# via both CLI and HTTP API paths. Host exec baseline for comparison.
#
# Usage: ./smolbench/bench_cpu.sh [iterations]
# Output: JSON to stdout

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/common.sh"

ITERATIONS="${1:-${ITERATIONS:-5}}"
EXEC_ITERATIONS=50
VM_NAME="bench-cpu-$$"

init_bench

log_header "CPU Performance Benchmarks"
log "Iterations:      $ITERATIONS"
log "Exec iterations: $EXEC_ITERATIONS"

# Shell-based CPU workloads — no sysbench dependency.
CPU_WORKLOAD_SINGLE='i=0; while [ $i -lt 50000 ]; do i=$((i+1)); done; echo done'
CPU_WORKLOAD_MULTI='for p in 1 2 3 4; do (i=0; while [ $i -lt 50000 ]; do i=$((i+1)); done) & done; wait; echo done'

# -- Host: Exec round-trip baseline

log ""
log "  [Host] Exec round-trip baseline ($EXEC_ITERATIONS iterations)"

declare -a host_exec_times=()

for i in $(seq 1 "$EXEC_ITERATIONS"); do
    duration=$(timed echo x)
    host_exec_times+=("$duration")
done

log "    Completed $EXEC_ITERATIONS iterations"

# -- CLI: Setup

log "Setting up microVM for CLI tests..."
new_machine "$VM_NAME" --cpus 4 --mem 1024
machine start --name "$VM_NAME"

# -- CLI: Single-core CPU workload

log ""
log "  [CLI] Single-core CPU workload"

declare -a cli_single_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "$CPU_WORKLOAD_SINGLE")
    expect_out "done"
    cli_single_times+=("$duration")
    log_result "$i" "$duration"
done

# -- CLI: Multi-core CPU workload

log ""
log "  [CLI] Multi-core CPU workload (4 parallel)"

declare -a cli_multi_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "$CPU_WORKLOAD_MULTI")
    expect_out "done"
    cli_multi_times+=("$duration")
    log_result "$i" "$duration"
done

# -- CLI: Exec round-trip overhead

log ""
log "  [CLI] Exec round-trip overhead ($EXEC_ITERATIONS iterations)"

declare -a cli_exec_times=()

for i in $(seq 1 "$EXEC_ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- echo x)
    expect_out x
    cli_exec_times+=("$duration")
done

log "    Completed $EXEC_ITERATIONS iterations"

machine delete --name "$VM_NAME" -f

# -- API: Setup

start_server

API_VM_NAME="bench-cpuapi-$$"

log ""
log "Setting up microVM for API tests..."
new_api_machine "$API_VM_NAME" '"cpus":4,"memoryMb":1024'
api_timed "/$API_VM_NAME/start" > /dev/null

# -- API: Single-core CPU workload

log ""
log "  [API] Single-core CPU workload"

declare -a api_single_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" sh -c "$CPU_WORKLOAD_SINGLE")
    expect_out "done"
    api_single_times+=("$duration")
    log_result "$i" "$duration"
done

# -- API: Multi-core CPU workload

log ""
log "  [API] Multi-core CPU workload (4 parallel)"

declare -a api_multi_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" sh -c "$CPU_WORKLOAD_MULTI")
    expect_out "done"
    api_multi_times+=("$duration")
    log_result "$i" "$duration"
done

# -- API: Exec round-trip overhead

log ""
log "  [API] Exec round-trip overhead ($EXEC_ITERATIONS iterations)"

declare -a api_exec_times=()

for i in $(seq 1 "$EXEC_ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" echo x)
    expect_out x
    api_exec_times+=("$duration")
done

log "    Completed $EXEC_ITERATIONS iterations"

# -- JSON output

host_exec_stats=$(stats "${host_exec_times[@]}")
cli_single_stats=$(stats "${cli_single_times[@]}")
cli_multi_stats=$(stats "${cli_multi_times[@]}")
cli_exec_stats=$(stats "${cli_exec_times[@]}")
api_single_stats=$(stats "${api_single_times[@]}")
api_multi_stats=$(stats "${api_multi_times[@]}")
api_exec_stats=$(stats "${api_exec_times[@]}")

python3 -c "
import json
result = {
    'cpu': {
        'host': {
            'execRoundTrip': $host_exec_stats
        },
        'cli': {
            'singleCore': $cli_single_stats,
            'multiCore': $cli_multi_stats,
            'execRoundTrip': $cli_exec_stats
        },
        'api': {
            'singleCore': $api_single_stats,
            'multiCore': $api_multi_stats,
            'execRoundTrip': $api_exec_stats
        }
    }
}
print(json.dumps(result))
"

log ""
log "CPU benchmarks complete."
