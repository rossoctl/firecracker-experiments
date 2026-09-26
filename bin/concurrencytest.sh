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
RESULTSDIR=${WORKDIR}/../results
mkdir -p ${RESULTSDIR}
RUNDATE=$(date +%Y%m%d-%H%M%S)

CONCURRENCY_LEVELS=${CONCURRENCY_LEVELS:-"1 2 4 8 16 32 64"}
VMS_PER_SLOT=${VMS_PER_SLOT:-10}          # number of VMs each concurrent process creates sequentially
DATAFILE=${DATAFILE:-${RESULTSDIR}/concurrencytest_${RUNDATE}_data.csv}
SUMMARYFILE=${SUMMARYFILE:-${RESULTSDIR}/concurrencytest_${RUNDATE}_summary.csv}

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

# ───────────────────────────────────────────────────────────
# Per-slot worker: create N VMs sequentially and record each latency
#   Arguments: <slot> <conc> <n> <results_dir>
#   VM numbers: slot*n+1 .. slot*n+n  (0-based slot)
# This runs as a subprocess. Writes one latency file per VM.
#
# Each .lat file contains: stor_prov_us,vm_create_us,total_us
# ───────────────────────────────────────────────────────────

function slot_worker() {
    local slot=$1
    local conc=$2
    local n=$3
    local results_dir=$4

    local base_vmno=$(( slot * n + 1 ))
    for (( i = 0; i < n; i++ )); do
        local vmno=$(( base_vmno + i ))
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        local fc_thinvolume=/dev/dm-$((vmno+100))
        local t0 t1 t2 t3

        # phase 1: storage provision
        t0=$(date +%s%N)
        fc_disk_provision ${fc_dir} ${vmno}
        t1=$(date +%s%N)

        # phase 2: VM create + resume
        fc_microvm_create ${fc_dir}
        fc_microvm_resume ${fc_dir} ${SNAPSHOT_FILE} ${SNAPSHOT_MEM} ${fc_thinvolume}
        t2=$(date +%s%N)

        local stor_prov_us=$(( (t1 - t0) / 1000 ))
        local vm_create_us=$(( (t2 - t1) / 1000 ))
        local total_us=$(( (t2 - t0) / 1000 ))
        echo "${stor_prov_us},${vm_create_us},${total_us}" > "${results_dir}/${vmno}.lat"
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
    results_dir=$(mktemp -d /tmp/concurrencytest.XXXXXX)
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

    # Collect per-VM arrival latencies (stor_prov, vm_create, total)
    local total_stor_prov=0 total_vm_create=0 total_lat=0
    local count=0
    for (( vmno = 1; vmno <= total_vms; vmno++ )); do
        local latfile="${results_dir}/${vmno}.lat"
        if [[ -f "$latfile" ]]; then
            IFS=',' read -r stor_prov vm_create total < "$latfile"
            echo "${conc},${vmno},arrival,stor_prov,${stor_prov}" >> "${DATAFILE}"
            echo "${conc},${vmno},arrival,vm_create,${vm_create}" >> "${DATAFILE}"
            echo "${conc},${vmno},arrival,total,${total}" >> "${DATAFILE}"
            total_stor_prov=$((total_stor_prov + stor_prov))
            total_vm_create=$((total_vm_create + vm_create))
            total_lat=$((total_lat + total))
            ((count++)) || true
        fi
    done

    # Throughput: VMs created per second (based on wall-clock for entire batch)
    local throughput
    if (( batch_wall_us > 0 )); then
        throughput=$(awk "BEGIN { printf \"%.2f\", ${count} / (${batch_wall_us} / 1000000.0) }")
    else
        throughput="inf"
    fi

    local mean_stor_prov=0 mean_vm_create=0 mean_lat=0
    if (( count > 0 )); then
        mean_stor_prov=$((total_stor_prov / count))
        mean_vm_create=$((total_vm_create / count))
        mean_lat=$((total_lat / count))
    fi

    printf "  concurrency=%d: %d/%d succeeded, wall=%d us, mean: stor_prov=%d vm_create=%d total=%d us, throughput=%s VMs/sec\n" \
        "$conc" "$count" "$total_vms" "$batch_wall_us" "$mean_stor_prov" "$mean_vm_create" "$mean_lat" "$throughput"

    # ── Cleanup: tear down all VMs, timing departure phases ──
    echo "  concurrency=${conc}: cleaning up..."
    local total_vm_destroy=0 total_stor_deprov=0 dep_count=0
    for (( vmno = 1; vmno <= total_vms; vmno++ )); do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        local t0 t1 t2
        t0=$(date +%s%N)
        fc_microvm_wait ${fc_dir} 2>/dev/null || true
        fc_microvm_destroy ${fc_dir} 2>/dev/null || true
        t1=$(date +%s%N)
        fc_disk_deprovision ${vmno} 2>/dev/null || true
        t2=$(date +%s%N)
        local vm_destroy_us=$(( (t1 - t0) / 1000 ))
        local stor_deprov_us=$(( (t2 - t1) / 1000 ))
        echo "${conc},${vmno},departure,vm_destroy,${vm_destroy_us}" >> "${DATAFILE}"
        echo "${conc},${vmno},departure,stor_deprov,${stor_deprov_us}" >> "${DATAFILE}"
        total_vm_destroy=$((total_vm_destroy + vm_destroy_us))
        total_stor_deprov=$((total_stor_deprov + stor_deprov_us))
        ((dep_count++)) || true
    done

    local mean_vm_destroy=0 mean_stor_deprov=0
    if (( dep_count > 0 )); then
        mean_vm_destroy=$((total_vm_destroy / dep_count))
        mean_stor_deprov=$((total_stor_deprov / dep_count))
    fi

    echo "${conc},${count},${failures},${batch_wall_us},${mean_stor_prov},${mean_vm_create},${mean_lat},${mean_vm_destroy},${mean_stor_deprov},${throughput}" >> "${SUMMARYFILE}"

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
# Gnuplot: throughput (VMs/sec) vs concurrency (threads)
# ───────────────────────────────────────────────────────────

function generate_throughput_gnuplot() {
    local sumfile=${1:-$SUMMARYFILE}
    local base="${sumfile%.csv}_throughput"
    local datfile="${base}.dat"
    local gpfile="${base}.gnuplot"
    local pngfile="${base}.png"

    # summary columns: conc,count,failures,wall_us,mean_stor_prov,mean_vm_create,mean_total,mean_vm_destroy,mean_stor_deprov,throughput
    awk -F',' '
        NF >= 10 && $1+0 > 0 {
            printf "%8d %12s\n", $1, $10
        }
    ' "$sumfile" > "$datfile"

    cat > "$gpfile" <<GNUPLOT_EOF
set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "${pngfile}"

set title "VM Throughput vs Concurrency"
set xlabel "Concurrent threads"
set ylabel "Throughput (VMs/sec)"
set grid
set key top left

set logscale x 2
set xtics auto

plot "${datfile}" using 1:2 with linespoints title "throughput" lw 2 pt 7 ps 1.0 lc rgb "#cc2222"
GNUPLOT_EOF

    echo "concurrencytest: wrote ${datfile}"
    echo "concurrencytest: wrote ${gpfile}"

    if command -v gnuplot &>/dev/null; then
        gnuplot "$gpfile"
        echo "concurrencytest: wrote ${pngfile}"
    else
        echo "concurrencytest: gnuplot not found — run: gnuplot ${gpfile}"
    fi
}

function generate_latency_gnuplot() {
    local sumfile=${1:-$SUMMARYFILE}
    local base="${sumfile%.csv}_latency"
    local datfile="${base}.dat"
    local gpfile="${base}.gnuplot"
    local pngfile="${base}.png"

    # summary columns: conc,count,failures,wall_us,mean_stor_prov,mean_vm_create,mean_total,mean_vm_destroy,mean_stor_deprov,throughput
    # emit: conc  stor_prov  vm_create  vm_destroy  stor_deprov  (all in ms for readability)
    awk -F',' '
        NF >= 10 && $1+0 > 0 {
            printf "%8d %12.1f %12.1f %12.1f %12.1f\n", $1, $5/1000.0, $6/1000.0, $8/1000.0, $9/1000.0
        }
    ' "$sumfile" > "$datfile"

    cat > "$gpfile" <<GNUPLOT_EOF
set terminal pngcairo size 900,500 enhanced font "sans,11"
set output "${pngfile}"

set title "Per-Operation Latency vs Concurrency"
set xlabel "Concurrent threads"
set ylabel "Mean latency (ms)"
set grid
set key top left

set logscale x 2
set xtics auto

plot "${datfile}" using 1:2 with linespoints title "storage provision" lw 2 pt 7 ps 0.8 lc rgb "#4488cc", \\
     "${datfile}" using 1:3 with linespoints title "VM create+resume"  lw 2 pt 9 ps 0.8 lc rgb "#cc2222", \\
     "${datfile}" using 1:4 with linespoints title "VM wait+destroy"   lw 2 pt 5 ps 0.8 lc rgb "#22aa44", \\
     "${datfile}" using 1:5 with linespoints title "storage deprov"    lw 2 pt 3 ps 0.8 lc rgb "#cc8800"
GNUPLOT_EOF

    echo "concurrencytest: wrote ${datfile}"
    echo "concurrencytest: wrote ${gpfile}"

    if command -v gnuplot &>/dev/null; then
        gnuplot "$gpfile"
        echo "concurrencytest: wrote ${pngfile}"
    else
        echo "concurrencytest: gnuplot not found — run: gnuplot ${gpfile}"
    fi
}

# ───────────────────────────────────────────────────────────
# Usage / CLI
# ───────────────────────────────────────────────────────────

function usage() {
    cat <<'EOF'
Usage: concurrencytest.sh [OPTIONS]

Measure microVM creation latency and throughput as a function of concurrency.

Options:
  -c "LEVELS"     Space-separated concurrency levels (default: "1 2 4 8 16 32 64")
  -n N            VMs created sequentially per concurrent slot (default: 10)
  -o FILE         Output CSV for per-VM latency data
  -s FILE         Output CSV for summary data
  -r              Report only — skip test, process existing summary file
  -h              Show this help

Each concurrency level C launches C parallel processes, each creating N VMs
sequentially (C*N total). VM numbers are unique across all slots.

Examples:
  # Test concurrency 1 through 128, 20 VMs per slot
  ./concurrencytest.sh -c "1 2 4 8 16 32 64 128" -n 20

  # Quick test with just a few levels
  ./concurrencytest.sh -c "1 4 16" -n 5

  # Re-generate gnuplot from existing summary
  ./concurrencytest.sh -r -s results/concurrencytest_20260925_summary.csv
EOF
}

# ───────────────────────────────────────────────────────────
# Parse command-line arguments
# ───────────────────────────────────────────────────────────

REPORT_ONLY=0

while getopts "c:n:o:s:rh" opt; do
    case $opt in
        c) CONCURRENCY_LEVELS=$OPTARG ;;
        n) VMS_PER_SLOT=$OPTARG ;;
        o) DATAFILE=$OPTARG ;;
        s) SUMMARYFILE=$OPTARG ;;
        r) REPORT_ONLY=1 ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

# ───────────────────────────────────────────────────────────
# Run
# ───────────────────────────────────────────────────────────

if [[ $REPORT_ONLY -eq 0 ]]; then
    echo "concurrency,vm_number,direction,phase,latency_us" > "${DATAFILE}"
    : > "${SUMMARYFILE}"

    echo "concurrencytest: concurrency levels: ${CONCURRENCY_LEVELS}"
    echo "concurrencytest: writing per-VM latency data to ${DATAFILE}"
    echo "concurrencytest: writing summary to ${SUMMARYFILE}"
    echo ""

    do_setup

    for conc in ${CONCURRENCY_LEVELS}; do
       run_concurrency_level "$conc"
    done

    do_teardown

    echo ""
    echo "concurrencytest: all concurrency levels complete."
else
    if [[ ! -f "$SUMMARYFILE" ]]; then
        echo "concurrencytest: error: ${SUMMARYFILE} not found (use -s to specify)" >&2
        exit 1
    fi
    echo "concurrencytest: report-only mode, reading ${SUMMARYFILE}"
fi

generate_throughput_gnuplot
generate_latency_gnuplot
