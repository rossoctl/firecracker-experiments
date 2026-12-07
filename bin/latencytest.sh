#!/bin/bash

# TODO: Modernize latencytest to produce output consistent with poptest and scaletest.
#
# Current state: latencytest measures 6 phases of the VM lifecycle (storage
# provision, fc create, fc resume, fc wait, fc destroy, storage deprovision)
# at different batch sizes N, but only emits a printf markdown table to
# stdout. There is no per-VM CSV, no post-processing, no gnuplot, and no
# report-only mode.
#
# Recommended changes:
#   1. Emit per-VM, per-phase CSV data instead of (or in addition to) the
#      aggregate table. Format: N,vmno,phase,latency_us — one row per
#      measurement. This gives 6 rows per VM (one per phase). The phase
#      column should be one of: stor_prov, fc_crt, fc_resume, fc_wait,
#      fc_destroy, stor_del.
#   2. Move the per-VM timing inside each loop body (currently only the
#      whole-batch elapsed time is recorded and divided by N, which hides
#      variance). Wrap each fc_disk_provision / fc_vm_create / etc.
#      call in a per-iteration start/end timer and write one CSV row.
#   3. Add summary statistics and gnuplot generation reusing the same awk
#      bucketing pattern from poptest (print_summary / generate_gnuplot).
#      The x-axis would be N (batch size) and the y-axis latency, with
#      one series per phase.
#   4. Add -o FILE and -r (report-only) flags matching poptest/scaletest
#      CLI conventions.
#   5. Default output goes to results/latencytest_${RUNDATE}_data.csv
#      (already done below for the table capture).

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

RESULTSDIR=${WORKDIR}/../results
mkdir -p ${RESULTSDIR}
RUNDATE=$(date +%Y%m%d-%H%M%S)

export SNAPSHOTDIR=${WORKDIR}/../snapshots

# ───────────────────────────────────────────────────────────
# Usage / CLI
# ───────────────────────────────────────────────────────────

function usage() {
    cat <<'EOF'
Usage: latencytest.sh [OPTIONS]

Measure per-phase VM lifecycle latency at different batch sizes.

Batch sizes grow logarithmically (10, 30, 100, 300, ...) and the test
stops after the first step whose VM memory use exceeds the limit.

Options:
  -b BACKEND      Backend: "fc" (default), "qemu", "kata", "smolvm", "gvisor", "e2b", "space"
  -m GB           Stop when VM memory use exceeds this many GB (default: 50)
  -h              Show this help
EOF
}

BACKEND=fc
MAXMEM_GB=${MAXMEM_GB:-50}

while getopts "b:m:h" opt; do
    case $opt in
        b) BACKEND=$OPTARG ;;
        m) MAXMEM_GB=$OPTARG ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

MAXMEM_MB=$(( MAXMEM_GB * 1024 ))

case ${BACKEND} in
    fc)
        . ${WORKDIR}/../tp2/tp2.sh
        . ${WORKDIR}/../microvm/microvm.sh
        OUTFILE=${RESULTSDIR}/latencytest_fc_${RUNDATE}.txt
        ;;
    qemu)
        . ${WORKDIR}/../qcow2/qcow2.sh
        . ${WORKDIR}/../qemu/qemu.sh
        OUTFILE=${RESULTSDIR}/latencytest_qemu_${RUNDATE}.txt
        ;;
    kata)
        . ${WORKDIR}/../kata/kata.sh
        . ${WORKDIR}/../nostore/nostore.sh
        OUTFILE=${RESULTSDIR}/latencytest_kata_${RUNDATE}.txt
        ;;
    smol*)
        . ${WORKDIR}/../smolvm/smolvm.sh
        . ${WORKDIR}/../nostore/nostore.sh
        OUTFILE=${RESULTSDIR}/latencytest_smolvm_${RUNDATE}.txt
        ;;
    gvisor)
        . ${WORKDIR}/../gvisor/gvisor.sh
        . ${WORKDIR}/../nostore/nostore.sh
        OUTFILE=${RESULTSDIR}/latencytest_gvisor_${RUNDATE}.txt
        ;;
    e2b)
        . ${WORKDIR}/../e2b/e2b.sh
        . ${WORKDIR}/../nostore/nostore.sh
        OUTFILE=${RESULTSDIR}/latencytest_e2b_${RUNDATE}.txt
        ;;
    space)
        . ${WORKDIR}/../space/space.sh
        . ${WORKDIR}/../nostore/nostore.sh
        OUTFILE=${RESULTSDIR}/latencytest_space_${RUNDATE}.txt
        ;;
    *)
        echo "latencytest: unknown backend '${BACKEND}'" >&2
        exit 1
        ;;
esac

function memuse() {
    if declare -F fc_memuse > /dev/null ; then
        # backend hook: remote backends (e2b) run their VMs elsewhere,
        # where the local free(1) below cannot see their memory
        fc_memuse
    else
        free -m -L | awk '{ print $6 }'
    fi
}

function run_experiment() {
    local n=${1:-10}

    # initialize snapshotting system
    fc_disk_setup ${SNAPSHOTDIR}
    fc_vm_setup ${SNAPSHOTDIR}

    local membase=$(memuse)

    # create snapshot images
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_disk_provision ${vmno}
    done
    local end_time=$(date +%s%N)
    local storage_provision=$(((end_time-start_time)/n/1000))

    # start firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_vm_create ${vmno}
    done
    local end_time=$(date +%s%N)
    local fc_create=$(((end_time-start_time)/n/1000))

    # resume firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_vm_resume ${vmno}
    done
    local end_time=$(date +%s%N)
    local fc_resume=$(((end_time-start_time)/n/1000))

    # wait for firecrackers to finish processing
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_vm_wait ${vmno}
    done
    local end_time=$(date +%s%N)
    local fc_wait=$(((end_time-start_time)/n/1000))

    local memmax=$(memuse)
    local fc_memuse=$((memmax-membase))
    LAST_MEMUSE_MB=${fc_memuse}
    
    # destroy firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_vm_destroy ${vmno}
    done
    local end_time=$(date +%s%N)
    local fc_destroy=$(((end_time-start_time)/n/1000))

    # destroy overlays

    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_disk_deprovision ${vmno}
    done
    local end_time=$(date +%s%N)
    local storage_destroy=$(((end_time-start_time)/n/1000))

    # final cleanup
    fc_vm_destroyall
    fc_disk_finalize ${SNAPSHOTDIR}

    printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%s|\n" $n ${storage_provision} ${fc_create} ${fc_resume} ${fc_wait} ${fc_destroy} ${storage_destroy} ${fc_memuse} "*"

}

{
echo "firecracker creation and deletion latency test"
echo "date: ${RUNDATE}"
echo "backend: ${BACKEND}    memory limit: ${MAXMEM_GB} GB"
echo ""
printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|*|\n" N stor_prov fc_crt fc_resume fc_wait fc_del stor_del memuse
printf "|------|----------|----------|----------|----------|----------|----------|----------|-|\n"
n=10
while true
do
    run_experiment ${n}
    if (( ${LAST_MEMUSE_MB} > ${MAXMEM_MB} )) ; then
        echo ""
        echo "memory limit ${MAXMEM_GB} GB exceeded at N=${n} (memuse ${LAST_MEMUSE_MB} MB) — stopping"
        break
    fi
    n=$(( n * 3 ))
done
} | tee ${OUTFILE}

echo ""
echo "latencytest: results saved to ${OUTFILE}"
