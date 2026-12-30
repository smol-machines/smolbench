#!/bin/bash
#
# Shared utilities for smolbench.
#
# Source this in bench scripts:
#   source "$(dirname "$0")/common.sh"

set -euo pipefail

BENCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$BENCH_DIR/.." && pwd)"
RESULTS_DIR="$BENCH_DIR/results"
BENCH_API_PORT="${BENCH_API_PORT:-18099}"
BENCH_API_URL="http://127.0.0.1:$BENCH_API_PORT"
ITERATIONS="${ITERATIONS:-5}"

_BENCH_SERVER_PID=""
_BENCH_MACHINES=()

# --- Binary resolution ---

init_smolvm() {
    SMOLVM="${SMOLVM:-}"

    if [[ -z "$SMOLVM" ]] || [[ ! -x "$SMOLVM" ]]; then
        for candidate in "$PROJECT_ROOT/target/release/smolvm" "$PROJECT_ROOT/target/debug/smolvm"; do
            if [[ -x "$candidate" ]]; then
                SMOLVM="$candidate"
                break
            fi
        done
    fi

    if [[ -z "$SMOLVM" ]]; then
        echo "Error: Could not find smolvm binary. Build with: cargo build --release" >&2
        exit 1
    fi

    [[ "$SMOLVM" != /* ]] && SMOLVM="$(cd "$(dirname "$SMOLVM")" && pwd)/$(basename "$SMOLVM")"

    if [[ "$(uname -s)" == "Darwin" ]]; then
        local lib_dir="$PROJECT_ROOT/lib"
        if [[ -d "$lib_dir" ]]; then
            export DYLD_LIBRARY_PATH="${lib_dir}${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
        fi
    else
        local lib_dir="$PROJECT_ROOT/lib/linux-$(uname -m)"
        if [[ -d "$lib_dir" ]]; then
            export LD_LIBRARY_PATH="${lib_dir}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        fi
    fi
}

# --- Timing ---

# Run a command and print how long it took in ms, measured inside one python
# process so interpreter startup is not part of the sample. Its stdout goes
# to $WORK/out. A failing command fails the suite.
timed() {
    python3 - "$WORK/out" "$@" << 'PYEOF'
import subprocess, sys, time
out, cmd = sys.argv[1], sys.argv[2:]
start = time.perf_counter()
proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
ms = (time.perf_counter() - start) * 1000
open(out, "wb").write(proc.stdout)
if proc.returncode != 0:
    sys.stderr.write(f"{' '.join(cmd)} exited {proc.returncode}: {(proc.stdout + proc.stderr).decode(errors='replace')[-400:]}\n")
    sys.exit(1)
print(round(ms, 1))
PYEOF
}

# Fail the suite unless the last timed command printed exactly $1.
expect_out() {
    local got
    got="$(tr -d '\r' < "$WORK/out" | sed -e 's/[[:space:]]*$//')"
    if [[ "$got" != "$1" ]]; then
        log "    expected '$1', got '$got'"
        exit 1
    fi
}

add_ms() {
    python3 -c "print(round($1 + $2, 1))"
}

# --- Stats ---

# Input: comma-separated numbers. Output: JSON object.
calc_stats() {
    python3 -c "
import json, statistics
samples = [$1]
n = len(samples)
if n == 0:
    r = {'min': 0, 'max': 0, 'avg': 0, 'stdDev': 0, 'median': 0, 'samples': []}
elif n == 1:
    r = {'min': samples[0], 'max': samples[0], 'avg': samples[0], 'stdDev': 0, 'median': samples[0], 'samples': samples}
else:
    r = {'min': min(samples), 'max': max(samples), 'avg': round(statistics.mean(samples), 1),
         'stdDev': round(statistics.stdev(samples), 1), 'median': round(statistics.median(samples), 1), 'samples': samples}
print(json.dumps(r))
"
}

stats() {
    calc_stats "$(IFS=,; echo "$*")"
}

# --- System info ---

collect_system_info() {
    python3 -c "
import json, subprocess, platform
from datetime import datetime, timezone

def cmd(args):
    try: return subprocess.check_output(args, stderr=subprocess.DEVNULL).decode().strip()
    except: return 'unknown'

os_name = platform.system()
info = {
    'hostname': platform.node(),
    'os': os_name,
    'osVersion': platform.release(),
    'arch': platform.machine(),
    'timestamp': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
}

if os_name == 'Linux':
    for line in cmd(['lscpu']).splitlines():
        if 'Model name' in line:
            info['cpu'] = line.split(':', 1)[1].strip()
            break
    else:
        info['cpu'] = 'unknown'
    info['cpuCores'] = int(cmd(['nproc']) or 0)
    try:
        with open('/proc/meminfo') as f:
            for line in f:
                if line.startswith('MemTotal:'):
                    info['memoryMb'] = int(line.split()[1]) // 1024
                    break
    except:
        info['memoryMb'] = 0
elif os_name == 'Darwin':
    info['cpu'] = cmd(['sysctl', '-n', 'machdep.cpu.brand_string'])
    info['cpuCores'] = int(cmd(['sysctl', '-n', 'hw.ncpu']) or 0)
    info['memoryMb'] = int(cmd(['sysctl', '-n', 'hw.memsize']) or 0) // 1048576

info['smolvmVersion'] = cmd(['$SMOLVM', '--version']).split()[-1] if '$SMOLVM' else 'unknown'
print(json.dumps(info))
"
}

# --- API server ---

start_server() {
    if curl -s "$BENCH_API_URL/health" > /dev/null; then
        log "Port $BENCH_API_PORT is already in use; set BENCH_API_PORT to a free one"
        exit 1
    fi

    log "Starting smolvm serve on port $BENCH_API_PORT..."
    $SMOLVM serve start -l "127.0.0.1:$BENCH_API_PORT" > "$WORK/serve.log" 2>&1 &
    _BENCH_SERVER_PID=$!

    for _ in $(seq 1 30); do
        sleep 1
        curl -sf "$BENCH_API_URL/health" > /dev/null && return 0
        kill -0 "$_BENCH_SERVER_PID" 2> /dev/null || break
    done
    log "smolvm serve did not become healthy: $(tail -c 400 "$WORK/serve.log")"
    exit 1
}

# --- API helpers ---

# Time a POST to the machines API and leave the response in $WORK/out.
api_timed() {
    local empty='{}'
    timed curl -sS --fail-with-body -X POST "$BENCH_API_URL/api/v1/machines$1" \
        -H "Content-Type: application/json" -d "${2:-$empty}"
}

api_delete() {
    timed curl -sS --fail-with-body -X DELETE "$BENCH_API_URL/api/v1/machines/$1" > /dev/null
}

# Time a command in a machine and leave its stdout in $WORK/out. The API
# answers 200 whatever the command did, so its exit code is checked here.
api_exec_timed() {
    local body
    body=$(python3 -c 'import json, sys; print(json.dumps({"command": sys.argv[1:]}))' "${@:2}")
    api_timed "/$1/exec" "$body" && python3 - "$WORK/out" << 'PYEOF'
import json, sys
resp = json.load(open(sys.argv[1]))
if resp["exitCode"] != 0:
    sys.exit(f"API exec exited {resp['exitCode']}: {resp['stderr'][-400:]}")
open(sys.argv[1], "w").write(resp["stdout"])
PYEOF
}

# --- Machines ---

machine() {
    timed $SMOLVM machine "$@" > /dev/null
}

new_machine() {
    _BENCH_MACHINES+=("$1")
    machine create --name "$1" "${@:2}"
}

# $2: more JSON fields for the create request, such as '"cpus":4'.
new_api_machine() {
    _BENCH_MACHINES+=("$1")
    api_timed "" "{\"name\":\"$1\"${2:+,$2}}" > /dev/null
}

# --- Setup and cleanup ---

init_bench() {
    init_smolvm
    WORK="$(mktemp -d)"
    trap cleanup_bench EXIT
}

# A machine the server started is deleted through the server: the CLI can
# refuse it while the server still holds its process.
cleanup_bench() {
    local vm
    for vm in "${_BENCH_MACHINES[@]:-}"; do
        [[ -z "$vm" ]] && continue
        [[ -n "$_BENCH_SERVER_PID" ]] && { api_delete "$vm" 2> /dev/null || true; }
        machine delete --name "$vm" --cascade 2> /dev/null || true
        machine delete --name "$vm" -f 2> /dev/null || true
    done
    if [[ -n "$_BENCH_SERVER_PID" ]]; then
        kill "$_BENCH_SERVER_PID" 2> /dev/null || true
        wait "$_BENCH_SERVER_PID" 2> /dev/null || true
    fi
    rm -rf "$WORK"
}

# --- Output (all to stderr, stdout reserved for JSON) ---

log()        { echo "$@" >&2; }
log_header() { log ""; log "== $1 =="; log ""; }
log_result() { log "    Run $1: ${2}ms"; }
