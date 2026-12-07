#!/bin/bash

# Concurrency test: measure microVM lifecycle latency as a function of
# concurrency (how many operations are in flight simultaneously).
#
# For each concurrency level C, we launch C slot workers in parallel.
# Each worker runs the full VM lifecycle sequentially for its VMs:
#   provision → create → resume → wait → destroy → deprovision
# All phases run within the same subprocess so that fc_vm_wait
# can block on the sed child it spawned during fc_vm_create.
#
# Latencies are split into four phases (storage provision, VM create+resume,
# VM wait+destroy, storage deprovision) and recorded per-VM in the data CSV.
# The summary CSV has per-concurrency-level means plus throughput.

#set -euo pipefail

if [ "$0" != "-bash" ] ; then
    pushd "$(dirname "$0")" > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ "$0" != "-bash" ] ; then
    popd > /dev/null 2>&1
fi

export SNAPSHOTDIR=${WORKDIR}/../snapshots

# ───────────────────────────────────────────────────────────
# Configuration (override via environment or command-line)
# ───────────────────────────────────────────────────────────
RESULTSDIR=${WORKDIR}/../results
mkdir -p ${RESULTSDIR}
RUNDATE=$(date +%Y%m%d-%H%M%S)

BACKEND=${BACKEND:-fc}
CONCURRENCY_LEVELS=${CONCURRENCY_LEVELS:-"1 2 4 8 16 32 64"}
VMS_PER_SLOT=${VMS_PER_SLOT:-10}          # number of VMs each concurrent process creates sequentially

# ───────────────────────────────────────────────────────────
# Per-slot worker: full VM lifecycle per VM within this subshell.
#   Arguments: <slot> <conc> <n> <results_dir>
#   VM numbers: slot*n+1 .. slot*n+n  (0-based slot)
#
# Each VM goes through: provision → create → resume → wait →
# destroy → deprovision, all within this subprocess so that
# fc_vm_wait can actually wait on the sed child it spawned.
#
# Each .lat file contains:
#   stor_prov_us,vm_create_us,vm_destroy_us,stor_deprov_us
# ───────────────────────────────────────────────────────────

function slot_worker() {
    local slot=$1
    local conc=$2
    local n=$3
    local results_dir=$4

    local base_vmno=$(( slot * n + 1 ))
    for (( i = 0; i < n; i++ )); do
        local vmno=$(( base_vmno + i ))

        # arrival: storage provision
        local t0=$(date +%s%N)
        fc_disk_provision ${vmno}
        local t1=$(date +%s%N)

        # arrival: VM create + resume
        fc_vm_create ${vmno}
        fc_vm_resume ${vmno}
        local t2=$(date +%s%N)

        # wait for VM workload to complete (blocks on sed child)
        fc_vm_wait ${vmno}

        # departure: VM destroy
        local t3=$(date +%s%N)
        fc_vm_destroy ${vmno}
        local t4=$(date +%s%N)

        # departure: storage deprovision
        fc_disk_deprovision ${vmno}
        local t5=$(date +%s%N)

        local stor_prov_us=$(( (t1 - t0) / 1000 ))
        local vm_create_us=$(( (t2 - t1) / 1000 ))
        local vm_destroy_us=$(( (t4 - t3) / 1000 ))
        local stor_deprov_us=$(( (t5 - t4) / 1000 ))
        echo "${stor_prov_us},${vm_create_us},${vm_destroy_us},${stor_deprov_us}" > "${results_dir}/${vmno}.lat"
    done
}

# ───────────────────────────────────────────────────────────
# Run one concurrency level
#   Launches $conc slot workers in parallel, each running the
#   full arrive-wait-depart cycle for its VMs. Collects per-VM
#   phase timings after all workers finish.
# ───────────────────────────────────────────────────────────

function run_concurrency_level() {
    local conc=$1
    local n=${VMS_PER_SLOT}
    local total_vms=$(( conc * n ))
    local results_dir
    results_dir=$(mktemp -d /tmp/concurrencytest.XXXXXX)
    echo "  concurrency=${conc}: ${conc} slots x ${n} VMs = ${total_vms} VMs total..."

    local batch_t0 batch_t1 batch_wall_us
    batch_t0=$(date +%s%N)

    local pids=()
    for (( slot = 0; slot < conc; slot++ )); do
        slot_worker "${slot}" "${conc}" "${n}" "${results_dir}" &
        pids+=($!)
    done

    local failures=0
    for pid in "${pids[@]}"; do
        if ! wait "$pid"; then
            ((failures++)) || true
        fi
    done

    batch_t1=$(date +%s%N)
    batch_wall_us=$(( (batch_t1 - batch_t0) / 1000 ))

    # Collect per-VM phase latencies from .lat files
    local total_stor_prov=0 total_vm_create=0
    local total_vm_destroy=0 total_stor_deprov=0
    local count=0
    for (( vmno = 1; vmno <= total_vms; vmno++ )); do
        local latfile="${results_dir}/${vmno}.lat"
        if [[ -f "$latfile" ]]; then
            IFS=',' read -r stor_prov vm_create vm_destroy stor_deprov < "$latfile"
            echo "${conc},${vmno},arrival,stor_prov,${stor_prov}" >> "${DATAFILE}"
            echo "${conc},${vmno},arrival,vm_create,${vm_create}" >> "${DATAFILE}"
            echo "${conc},${vmno},departure,vm_destroy,${vm_destroy}" >> "${DATAFILE}"
            echo "${conc},${vmno},departure,stor_deprov,${stor_deprov}" >> "${DATAFILE}"
            total_stor_prov=$((total_stor_prov + stor_prov))
            total_vm_create=$((total_vm_create + vm_create))
            total_vm_destroy=$((total_vm_destroy + vm_destroy))
            total_stor_deprov=$((total_stor_deprov + stor_deprov))
            ((count++)) || true
        fi
    done

    local mean_stor_prov=0 mean_vm_create=0 mean_total=0
    local mean_vm_destroy=0 mean_stor_deprov=0
    if (( count > 0 )); then
        mean_stor_prov=$((total_stor_prov / count))
        mean_vm_create=$((total_vm_create / count))
        mean_total=$((mean_stor_prov + mean_vm_create))
        mean_vm_destroy=$((total_vm_destroy / count))
        mean_stor_deprov=$((total_stor_deprov / count))
    fi

    local throughput
    if (( batch_wall_us > 0 )); then
        throughput=$(awk "BEGIN { printf \"%.2f\", ${count} / (${batch_wall_us} / 1000000.0) }")
    else
        throughput="inf"
    fi

    printf "  concurrency=%d: %d/%d ok, wall=%d us, arrive: sp=%d vc=%d, depart: vd=%d sd=%d us, %s VMs/sec\n" \
        "$conc" "$count" "$total_vms" "$batch_wall_us" \
        "$mean_stor_prov" "$mean_vm_create" "$mean_vm_destroy" "$mean_stor_deprov" "$throughput"

    echo "${conc},${count},${failures},${batch_wall_us},${mean_stor_prov},${mean_vm_create},${mean_total},${mean_vm_destroy},${mean_stor_deprov},${throughput}" >> "${SUMMARYFILE}"

    rm -rf "${results_dir}"
}

# ───────────────────────────────────────────────────────────
# Infrastructure setup/teardown wrappers
# ───────────────────────────────────────────────────────────

function do_setup() {
    fc_disk_setup ${SNAPSHOTDIR}
    fc_vm_setup ${SNAPSHOTDIR}
}

function do_teardown() {
    fc_disk_finalize ${SNAPSHOTDIR}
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

Measure VM creation latency and throughput as a function of concurrency.

Options:
  -b BACKEND      Backend: "fc" (default), "qemu", "kata", "smolvm", "gvisor", "e2b", "space"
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

  # Quick test with just a few levels, qemu backend
  ./concurrencytest.sh -b qemu -c "1 4 16" -n 5

  # Re-generate gnuplot from existing summary
  ./concurrencytest.sh -r -s results/concurrencytest_20260925_summary.csv
EOF
}

# ───────────────────────────────────────────────────────────
# Parse command-line arguments
# ───────────────────────────────────────────────────────────

REPORT_ONLY=0

while getopts "b:c:n:o:s:rh" opt; do
    case $opt in
        b) BACKEND=$OPTARG ;;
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
# Source backend implementation
# ───────────────────────────────────────────────────────────

case ${BACKEND} in
    fc)
        . ${WORKDIR}/../tp2/tp2.sh
        . ${WORKDIR}/../microvm/microvm.sh
        ;;
    qemu)
        . ${WORKDIR}/../qcow2/qcow2.sh
        . ${WORKDIR}/../qemu/qemu.sh
        ;;
    kata)
        . ${WORKDIR}/../kata/kata.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    smol*)
        . ${WORKDIR}/../smolvm/smolvm.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    gvisor)
        . ${WORKDIR}/../gvisor/gvisor.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    e2b)
        . ${WORKDIR}/../e2b/e2b.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    space)
        . ${WORKDIR}/../space/space.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    *)
        echo "concurrencytest: unknown backend '${BACKEND}'" >&2
        exit 1
        ;;
esac

DATAFILE=${DATAFILE:-${RESULTSDIR}/concurrencytest_${BACKEND}_${RUNDATE}_data.csv}
SUMMARYFILE=${SUMMARYFILE:-${RESULTSDIR}/concurrencytest_${BACKEND}_${RUNDATE}_summary.csv}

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
