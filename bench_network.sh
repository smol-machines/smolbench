#!/bin/bash
#
# Benchmark: Network performance inside microVMs (requires --net).
#
# Measures DNS resolution and HTTP round-trip latency via CLI and API.
# Host baselines show virtual network stack overhead.
# Gracefully skips VM tests if network is unavailable inside the guest.
#
# Usage: ./smolbench/bench_network.sh [iterations]
# Output: JSON to stdout

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/common.sh"

ITERATIONS="${1:-${ITERATIONS:-5}}"
VM_NAME="bench-net-$$"

DNS_TARGET="example.com"
HTTP_TARGET="http://example.com"

init_bench

log_header "Network Benchmarks"
log "Iterations: $ITERATIONS"

# -- Host: DNS resolution (baseline)

log ""
log "  [Host] DNS resolution (nslookup $DNS_TARGET)"

declare -a host_dns_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed sh -c "nslookup $DNS_TARGET > /dev/null 2>&1 || getent hosts $DNS_TARGET > /dev/null 2>&1")
    host_dns_times+=("$duration")
    log_result "$i" "$duration"
done

# -- Host: HTTP round-trip (baseline)

log ""
log "  [Host] HTTP round-trip (wget $HTTP_TARGET)"

declare -a host_http_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed wget -q -O /dev/null --timeout=10 "$HTTP_TARGET")
    host_http_times+=("$duration")
    log_result "$i" "$duration"
done

# -- Setup: Create VM with networking

log "Setting up microVM with networking..."
new_machine "$VM_NAME" --net
machine start --name "$VM_NAME"

# -- Check VM network connectivity

log "Checking network connectivity..."
timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c "wget -q -O /dev/null --timeout=5 $HTTP_TARGET && echo ok || echo fail" > /dev/null

if [[ "$(cat "$WORK/out")" == "fail" ]]; then
    log "  Network unavailable inside VM - skipping VM benchmarks"

    host_dns_stats=$(stats "${host_dns_times[@]}")
    host_http_stats=$(stats "${host_http_times[@]}")

    python3 -c "
import json
result = {
    'network': {
        'skipped': False,
        'host': {
            'dnsResolutionMs': $host_dns_stats,
            'httpRoundTripMs': $host_http_stats
        },
        'cli': {},
        'api': {},
        'config': {
            'dnsTarget': '$DNS_TARGET',
            'httpTarget': '$HTTP_TARGET',
            'vmNetworkUnavailable': True
        }
    }
}
print(json.dumps(result))
"
    exit 0
fi

expect_out ok
log "  Network available"

# -- CLI: DNS resolution

log ""
log "  [CLI] DNS resolution (nslookup $DNS_TARGET)"

declare -a cli_dns_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- sh -c \
        "nslookup $DNS_TARGET > /dev/null 2>&1 || getent hosts $DNS_TARGET > /dev/null 2>&1")
    cli_dns_times+=("$duration")
    log_result "$i" "$duration"
done

# -- CLI: HTTP round-trip

log ""
log "  [CLI] HTTP round-trip (wget $HTTP_TARGET)"

declare -a cli_http_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(timed $SMOLVM machine exec --name "$VM_NAME" -- \
        wget -q -O /dev/null --timeout=10 "$HTTP_TARGET")
    cli_http_times+=("$duration")
    log_result "$i" "$duration"
done

machine delete --name "$VM_NAME" -f

# -- API: Setup

start_server

API_VM_NAME="bench-netapi-$$"

log ""
log "Setting up microVM for API tests..."
new_api_machine "$API_VM_NAME" '"network":true'
api_timed "/$API_VM_NAME/start" > /dev/null

# -- API: DNS resolution

log ""
log "  [API] DNS resolution"

declare -a api_dns_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" sh -c \
        "nslookup $DNS_TARGET > /dev/null 2>&1 || getent hosts $DNS_TARGET > /dev/null 2>&1")
    api_dns_times+=("$duration")
    log_result "$i" "$duration"
done

# -- API: HTTP round-trip

log ""
log "  [API] HTTP round-trip"

declare -a api_http_times=()

for i in $(seq 1 "$ITERATIONS"); do
    duration=$(api_exec_timed "$API_VM_NAME" \
        wget -q -O /dev/null --timeout=10 "$HTTP_TARGET")
    api_http_times+=("$duration")
    log_result "$i" "$duration"
done

# -- JSON output

host_dns_stats=$(stats "${host_dns_times[@]}")
host_http_stats=$(stats "${host_http_times[@]}")
cli_dns_stats=$(stats "${cli_dns_times[@]}")
cli_http_stats=$(stats "${cli_http_times[@]}")
api_dns_stats=$(stats "${api_dns_times[@]}")
api_http_stats=$(stats "${api_http_times[@]}")

python3 -c "
import json
result = {
    'network': {
        'skipped': False,
        'host': {
            'dnsResolutionMs': $host_dns_stats,
            'httpRoundTripMs': $host_http_stats
        },
        'cli': {
            'dnsResolutionMs': $cli_dns_stats,
            'httpRoundTripMs': $cli_http_stats
        },
        'api': {
            'dnsResolutionMs': $api_dns_stats,
            'httpRoundTripMs': $api_http_stats
        },
        'config': {
            'dnsTarget': '$DNS_TARGET',
            'httpTarget': '$HTTP_TARGET'
        }
    }
}
print(json.dumps(result))
"

log ""
log "Network benchmarks complete."
