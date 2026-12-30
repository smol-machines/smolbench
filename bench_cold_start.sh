#!/bin/bash
#
# Benchmark: Cold start times for microVMs.
#
# Measures startup latency via both CLI and HTTP API paths.
#
# Usage: ./smolbench/bench_cold_start.sh [iterations]
# Output: JSON to stdout

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/common.sh"

ITERATIONS="${1:-${ITERATIONS:-5}}"
VM_NAME="bench-cs-$$"

init_bench

log_header "Cold Start Benchmarks"
log "Iterations: $ITERATIONS"
log "Binary:     $SMOLVM"

# -- CLI: MicroVM cold start (stop -> start)

log ""
log "  [CLI] MicroVM cold start (stop -> start)"
log "  Measures: fork -> kernel boot -> init -> agent ready"

declare -a cli_vm_start_times=()

new_machine "$VM_NAME"
machine start --name "$VM_NAME"

for i in $(seq 1 "$ITERATIONS"); do
    machine stop --name "$VM_NAME"
    duration=$(timed $SMOLVM machine start --name "$VM_NAME")
    timed $SMOLVM machine exec --name "$VM_NAME" -- echo up > /dev/null
    expect_out up
    cli_vm_start_times+=("$duration")
    log_result "$i" "$duration"
done

# -- CLI: MicroVM start + first exec

log ""
log "  [CLI] MicroVM start + first exec"
log "  Measures: cold start + first vsock round-trip"

declare -a cli_vm_exec_times=()

for i in $(seq 1 "$ITERATIONS"); do
    machine stop --name "$VM_NAME"
    a=$(timed $SMOLVM machine start --name "$VM_NAME")
    b=$(timed $SMOLVM machine exec --name "$VM_NAME" -- echo hello)
    expect_out hello
    duration=$(add_ms "$a" "$b")
    cli_vm_exec_times+=("$duration")
    log_result "$i" "$duration"
done

machine delete --name "$VM_NAME" -f

# -- CLI: MicroVM create + start

log ""
log "  [CLI] MicroVM create + start"

declare -a cli_vm_create_times=()

for i in $(seq 1 "$ITERATIONS"); do
    a=$(timed $SMOLVM machine create --name "$VM_NAME")
    b=$(timed $SMOLVM machine start --name "$VM_NAME")
    timed $SMOLVM machine exec --name "$VM_NAME" -- echo up > /dev/null
    expect_out up
    machine delete --name "$VM_NAME" -f
    duration=$(add_ms "$a" "$b")
    cli_vm_create_times+=("$duration")
    log_result "$i" "$duration"
done

# -- API: MicroVM cold start (stop -> start)

start_server

API_VM_NAME="bench-csapi-$$"

log ""
log "  [API] MicroVM cold start (stop -> start)"

declare -a api_vm_start_times=()

new_api_machine "$API_VM_NAME"
api_timed "/$API_VM_NAME/start" > /dev/null

for i in $(seq 1 "$ITERATIONS"); do
    api_timed "/$API_VM_NAME/stop" > /dev/null
    duration=$(api_timed "/$API_VM_NAME/start")
    api_exec_timed "$API_VM_NAME" echo up > /dev/null
    expect_out up
    api_vm_start_times+=("$duration")
    log_result "$i" "$duration"
done

# -- API: MicroVM start + first exec

log ""
log "  [API] MicroVM start + first exec"

declare -a api_vm_exec_times=()

for i in $(seq 1 "$ITERATIONS"); do
    api_timed "/$API_VM_NAME/stop" > /dev/null
    a=$(api_timed "/$API_VM_NAME/start")
    b=$(api_exec_timed "$API_VM_NAME" echo hello)
    expect_out hello
    duration=$(add_ms "$a" "$b")
    api_vm_exec_times+=("$duration")
    log_result "$i" "$duration"
done

api_delete "$API_VM_NAME"

# -- API: MicroVM create + start

log ""
log "  [API] MicroVM create + start"

declare -a api_vm_create_times=()

for i in $(seq 1 "$ITERATIONS"); do
    a=$(api_timed "" "{\"name\":\"$API_VM_NAME\"}")
    b=$(api_timed "/$API_VM_NAME/start")
    api_exec_timed "$API_VM_NAME" echo up > /dev/null
    expect_out up
    api_delete "$API_VM_NAME"
    duration=$(add_ms "$a" "$b")
    api_vm_create_times+=("$duration")
    log_result "$i" "$duration"
done

# -- JSON output

cli_vm_start_stats=$(stats "${cli_vm_start_times[@]}")
cli_vm_exec_stats=$(stats "${cli_vm_exec_times[@]}")
cli_vm_create_stats=$(stats "${cli_vm_create_times[@]}")
api_vm_start_stats=$(stats "${api_vm_start_times[@]}")
api_vm_exec_stats=$(stats "${api_vm_exec_times[@]}")
api_vm_create_stats=$(stats "${api_vm_create_times[@]}")

python3 -c "
import json
result = {
    'coldStart': {
        'cli': {
            'microvmStart': $cli_vm_start_stats,
            'microvmStartExec': $cli_vm_exec_stats,
            'microvmCreateStart': $cli_vm_create_stats
        },
        'api': {
            'microvmStart': $api_vm_start_stats,
            'microvmStartExec': $api_vm_exec_stats,
            'microvmCreateStart': $api_vm_create_stats
        }
    }
}
print(json.dumps(result))
"

log ""
log "Cold start benchmarks complete."
