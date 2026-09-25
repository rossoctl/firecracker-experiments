#!/bin/bash

# Concurrency test: measure microVM creation latency as a function of
# concurrency (how many create operations are in flight simultaneously).
#
# For each concurrency level C, we launch C subprocesses in parallel,
# each creating one microVM. We measure wall-clock time for the entire
# batch and per-VM latencies. After measurement, all VMs are cleaned up.
#
# The primary output is a CSV with per-VM latencies tagged by concurrency
# level, plus a summary showing average achievable throughput (VMs/sec).

#set -euo pipefail

if [ "$0" != "-bash" ] ; then
    pushd "$(dirname "$0")" > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ "$0" != "-bash" ] ; then
    popd > /dev/null 2>&1
fi

# ───────────────────────────────────────────────────────────
# firecracker environment
# ───────────────────────────────────────────────────────────

. ${WORKDIR}/../tp2/tp2.sh
. ${WORKDIR}/../microvm/microvm.sh

export SNAPSHOTDIR=${WORKDIR}/../snapshots
export BASEROOTIMG=${SNAPSHOTDIR}/rootfs.ext4
export SNAPSHOT_FILE=${SNAPSHOTDIR}/snapshot_file.latest
export SNAPSHOT_MEM=${SNAPSHOTDIR}/snapshot_mem.latest

# ───────────────────────────────────────────────────────────
# Configuration (override via environment or command-line)
# ───────────────────────────────────────────────────────────
CONCURRENCY_LEVELS=${CONCURRENCY_LEVELS:-"1 2 4 8 16 32 64"}
VMS_PER_SLOT=${VMS_PER_SLOT:-10}          # number of VMs each concurrent process creates sequentially
DATAFILE=${DATAFILE:-scaletest_data.csv}
SUMMARYFILE=${SUMMARYFILE:-scaletest_summary.csv}

# ───────────────────────────────────────────────────────────
# USER-SUPPLIED FUNCTIONS (stubs — fill these in)
#
# do_arrival <process_number>
#   Called to create microVM <process_number>.
#   Must return 0 on success.
#
# do_departure <process_number>
#   Called to tear down microVM <process_number>.
#   Must return 0 on success.
# ───────────────────────────────────────────────────────────

function do_arrival() {
    local vmno=$1
    local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
    local fc_thinvolume=/dev/dm-$((vmno+100))
    fc_disk_provision ${fc_dir} ${vmno}
    fc_microvm_create ${fc_dir}
    fc_microvm_resume ${fc_dir} ${SNAPSHOT_FILE} ${SNAPSHOT_MEM} ${fc_thinvolume}
    true
}

function do_departure() {
    local vmno=$1
    local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
    fc_microvm_wait ${fc_dir}
    fc_microvm_destroy ${fc_dir}
    fc_disk_deprovision ${vmno}
    true
}

# ───────────────────────────────────────────────────────────
# Per-slot worker: create N VMs sequentially and record each latency
#   Arguments: <slot> <conc> <n> <results_dir>
#   VM numbers: slot*n+1 .. slot*n+n  (0-based slot)
# This runs as a subprocess. Writes one latency file per VM.
# ───────────────────────────────────────────────────────────

function slot_worker() {
    local slot=$1
    local conc=$2
    local n=$3
    local results_dir=$4

    local base_vmno=$(( slot * n + 1 ))
    for (( i = 0; i < n; i++ )); do
        local vmno=$(( base_vmno + i ))
        local t0 t1 latency_us
        t0=$(date +%s%N)
        do_arrival "$vmno"
        t1=$(date +%s%N)
        latency_us=$(( (t1 - t0) / 1000 ))
        echo "${latency_us}" > "${results_dir}/${vmno}.lat"
    done
}

# ───────────────────────────────────────────────────────────
# Run one concurrency level
#   Launches $conc VMs in parallel, measures total wall time
#   and individual latencies, then cleans up all VMs.
# ───────────────────────────────────────────────────────────

function run_concurrency_level() {
    local conc=$1
    local n=${VMS_PER_SLOT}
    local total_vms=$(( conc * n ))
    local results_dir
    results_dir=$(mktemp -d /tmp/scaletest.XXXXXX)
    echo "  concurrency=${conc}: ${conc} slots x ${n} VMs = ${total_vms} VMs total..."

    # Launch all slot workers simultaneously
    local batch_t0 batch_t1 batch_wall_us
    batch_t0=$(date +%s%N)

    local pids=()
    for (( slot = 0; slot < conc; slot++ )); do
        slot_worker "${slot}" "${conc}" "${n}" "${results_dir}" &
        pids+=($!)
    done

    # Wait for all workers
    local failures=0
    for pid in "${pids[@]}"; do
        if ! wait "$pid"; then
            ((failures++)) || true
        fi
    done

    batch_t1=$(date +%s%N)
    batch_wall_us=$(( (batch_t1 - batch_t0) / 1000 ))

    # Collect per-VM latencies and write to CSV
    local total_lat=0
    local count=0
    local min_lat max_lat
    for (( vmno = 1; vmno <= total_vms; vmno++ )); do
        local latfile="${results_dir}/${vmno}.lat"
        if [[ -f "$latfile" ]]; then
            local lat
            lat=$(cat "$latfile")
            echo "${conc},${vmno},${lat}" >> "${DATAFILE}"
            total_lat=$((total_lat + lat))
            ((count++)) || true
            if [[ -z "${min_lat:-}" ]] || (( lat < min_lat )); then
                min_lat=$lat
            fi
            if [[ -z "${max_lat:-}" ]] || (( lat > max_lat )); then
                max_lat=$lat
            fi
        fi
    done

    # Compute summary stats
    local mean_lat=0
    if (( count > 0 )); then
        mean_lat=$((total_lat / count))
    fi

    # Throughput: VMs created per second (based on wall-clock for entire batch)
    local throughput
    if (( batch_wall_us > 0 )); then
        throughput=$(awk "BEGIN { printf \"%.2f\", ${count} / (${batch_wall_us} / 1000000.0) }")
    else
        throughput="inf"
    fi

    echo "${conc},${count},${failures},${batch_wall_us},${mean_lat},${min_lat:-0},${max_lat:-0},${throughput}" >> "${SUMMARYFILE}"

    printf "  concurrency=%d: %d/%d succeeded, wall=%d us, mean_lat=%d us, throughput=%s VMs/sec\n" \
        "$conc" "$count" "$total_vms" "$batch_wall_us" "$mean_lat" "$throughput"

    # ── Cleanup: tear down all VMs that were created ──
    echo "  concurrency=${conc}: cleaning up..."
    for (( vmno = 1; vmno <= total_vms; vmno++ )); do
        do_departure "${vmno}" 2>/dev/null || true
    done

    rm -rf "${results_dir}"
}

# ───────────────────────────────────────────────────────────
# Infrastructure setup/teardown wrappers
# ───────────────────────────────────────────────────────────

function do_setup() {
    fc_disk_setup ${SNAPSHOTDIR} ${BASEROOTIMG}
}

function do_teardown() {
    fc_disk_destroy ${SNAPSHOTDIR}
    rm -rf ${SNAPSHOTDIR}/temp-*
}

# ───────────────────────────────────────────────────────────
# Usage / CLI
# ───────────────────────────────────────────────────────────

function usage() {
    cat <<'EOF'
Usage: scaletest.sh [OPTIONS]

Measure microVM creation latency and throughput as a function of concurrency.

Options:
  -c "LEVELS"     Space-separated concurrency levels (default: "1 2 4 8 16 32 64")
  -n N            VMs created sequentially per concurrent slot (default: 10)
  -o FILE         Output CSV for per-VM latency data (default: scaletest_data.csv)
  -s FILE         Output CSV for summary data (default: scaletest_summary.csv)
  -h              Show this help

Each concurrency level C launches C parallel processes, each creating N VMs
sequentially (C*N total). VM numbers are unique across all slots.

Examples:
  # Test concurrency 1 through 128, 20 VMs per slot
  ./scaletest.sh -c "1 2 4 8 16 32 64 128" -n 20

  # Quick test with just a few levels
  ./scaletest.sh -c "1 4 16" -n 5
EOF
}

# ───────────────────────────────────────────────────────────
# Parse command-line arguments
# ───────────────────────────────────────────────────────────

while getopts "c:n:o:s:h" opt; do
    case $opt in
        c) CONCURRENCY_LEVELS=$OPTARG ;;
        n) VMS_PER_SLOT=$OPTARG ;;
        o) DATAFILE=$OPTARG ;;
        s) SUMMARYFILE=$OPTARG ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

# ───────────────────────────────────────────────────────────
# Run
# ───────────────────────────────────────────────────────────

echo "concurrency,vm_number,latency_us" > "${DATAFILE}"
: > "${SUMMARYFILE}"

echo "scaletest: concurrency levels: ${CONCURRENCY_LEVELS}"
echo "scaletest: writing per-VM latency data to ${DATAFILE}"
echo "scaletest: writing summary to ${SUMMARYFILE}"
echo ""

do_setup

for conc in ${CONCURRENCY_LEVELS}; do
   run_concurrency_level "$conc"
done

do_teardown

echo ""
echo "scaletest: all concurrency levels complete."
