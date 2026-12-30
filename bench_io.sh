#!/bin/bash
#
# Benchmark: IO throughput inside microVMs.
#
# Measures sequential read/write and small random IO via dd.
# Host baselines show the overhead of the virtual disk.
#
# Usage: ./smolbench/bench_io.sh [iterations]
# Output: JSON to stdout

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/common.sh"

ITERATIONS="${1:-${ITERATIONS:-3}}"
VM_NAME="bench-io-$$"
DD_COUNT=128  # MiB

RANDOM_IO='j=0; while [ $j -lt 1000 ]; do dd if=/dev/zero of=$0_$j bs=4096 count=1 2>/dev/null || exit 1; j=$((j+1)); done'

init_bench

log_header "IO Throughput Benchmarks"
log "Iterations: $ITERATIONS"
log "Block size: ${DD_COUNT}MiB"

# Print the MB/s dd reported in $WORK/out. GNU and busybox dd say "copied",
# macOS dd says "transferred in".
dd_mbps() {
    python3 - "$WORK/out" << 'PYEOF'
import re, sys
text = open(sys.argv[1]).read()
m = re.search(r'(\d+) bytes.*(?:copied,|transferred in) ([\d.e-]+) s', text)
if not m:
    sys.exit(f"no dd throughput in: {text}")
print(f"{int(m.group(1)) / float(m.group(2)) / 1048576:.1f}")
PYEOF
}

# -- Host: Sequential write

log ""
log "  [Host] Sequential write (dd, ${DD_COUNT}MiB)"

declare -a host_write_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    timed sh -c "dd if=/dev/zero of=$WORK/write bs=1048576 count=$DD_COUNT conv=fsync 2>&1" > /dev/null
    mbps=$(dd_mbps)
    host_write_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- Host: Sequential read

log ""
log "  [Host] Sequential read (dd, ${DD_COUNT}MiB)"

declare -a host_read_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    sh -c 'echo 3 > /proc/sys/vm/drop_caches' 2>/dev/null || true
    timed sh -c "dd if=$WORK/write of=/dev/null bs=1048576 2>&1" > /dev/null
    mbps=$(dd_mbps)
    host_read_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- Host: Small random IO

log ""
log "  [Host] Small random IO (4K writes x 1000)"

declare -a host_random_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed sh -c "$RANDOM_IO" "$WORK/rand")
    host_random_times+=("$duration")
    log_result "$i" "$duration"
done

# -- CLI: Setup

log "Setting up microVM for CLI tests..."
new_machine "$VM_NAME"
machine start --name "$VM_NAME"

# -- CLI: Sequential write

log ""
log "  [CLI] Sequential write (dd, ${DD_COUNT}MiB)"

declare -a cli_write_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "dd if=/dev/zero of=/tmp/bench_write bs=1048576 count=$DD_COUNT conv=fsync 2>&1" > /dev/null
    mbps=$(dd_mbps)
    cli_write_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- CLI: Sequential read

log ""
log "  [CLI] Sequential read (dd, ${DD_COUNT}MiB)"

declare -a cli_read_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "echo 3 > /proc/sys/vm/drop_caches" > /dev/null
    timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "dd if=/tmp/bench_write of=/dev/null bs=1048576 2>&1" > /dev/null
    mbps=$(dd_mbps)
    cli_read_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- CLI: Small random IO

log ""
log "  [CLI] Small random IO (4K writes x 1000)"

declare -a cli_random_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "$RANDOM_IO" /tmp/rand)
    cli_random_times+=("$duration")
    log_result "$i" "$duration"
done

machine delete --name "$VM_NAME" -f

# -- API: Setup

start_server

API_VM_NAME="bench-ioapi-$$"

log ""
log "Setting up microVM for API tests..."
new_api_machine "$API_VM_NAME"
api_timed "/$API_VM_NAME/start" > /dev/null

# -- API: Sequential write

log ""
log "  [API] Sequential write (dd, ${DD_COUNT}MiB)"

declare -a api_write_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    api_exec_timed "$API_VM_NAME" sh -c "dd if=/dev/zero of=/tmp/bench_write bs=1048576 count=$DD_COUNT conv=fsync 2>&1" > /dev/null
    mbps=$(dd_mbps)
    api_write_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- API: Sequential read

log ""
log "  [API] Sequential read (dd, ${DD_COUNT}MiB)"

declare -a api_read_mbps=()

for i in $(seq 1 "$ITERATIONS"); do
    api_exec_timed "$API_VM_NAME" sh -c "echo 3 > /proc/sys/vm/drop_caches" > /dev/null
    api_exec_timed "$API_VM_NAME" sh -c "dd if=/tmp/bench_write of=/dev/null bs=1048576 2>&1" > /dev/null
    mbps=$(dd_mbps)
    api_read_mbps+=("$mbps")
    log "    Run $i: ${mbps} MB/s"
done

# -- API: Small random IO

log ""
log "  [API] Small random IO (4K writes x 1000)"

declare -a api_random_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" sh -c "$RANDOM_IO" /tmp/rand)
    api_random_times+=("$duration")
    log_result "$i" "$duration"
done

# -- JSON output

host_write_stats=$(stats "${host_write_mbps[@]}")
host_read_stats=$(stats "${host_read_mbps[@]}")
host_random_stats=$(stats "${host_random_times[@]}")
cli_write_stats=$(stats "${cli_write_mbps[@]}")
cli_read_stats=$(stats "${cli_read_mbps[@]}")
cli_random_stats=$(stats "${cli_random_times[@]}")
api_write_stats=$(stats "${api_write_mbps[@]}")
api_read_stats=$(stats "${api_read_mbps[@]}")
api_random_stats=$(stats "${api_random_times[@]}")

python3 -c "
import json
result = {
    'io': {
        'host': {
            'sequentialWriteMBps': $host_write_stats,
            'sequentialReadMBps': $host_read_stats,
            'randomIo4kMs': $host_random_stats
        },
        'cli': {
            'sequentialWriteMBps': $cli_write_stats,
            'sequentialReadMBps': $cli_read_stats,
            'randomIo4kMs': $cli_random_stats
        },
        'api': {
            'sequentialWriteMBps': $api_write_stats,
            'sequentialReadMBps': $api_read_stats,
            'randomIo4kMs': $api_random_stats
        },
        'config': {
            'blockSizeMb': $DD_COUNT,
            'randomWriteCount': 1000,
            'randomBlockSize': 4096
        }
    }
}
print(json.dumps(result))
"

log ""
log "IO benchmarks complete."
