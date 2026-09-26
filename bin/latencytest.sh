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
#      variance). Wrap each fc_disk_provision / fc_microvm_create / etc.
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
OUTFILE=${RESULTSDIR}/latencytest_${RUNDATE}.txt

. ${WORKDIR}/../tp2/tp2.sh
. ${WORKDIR}/../microvm/microvm.sh

export SNAPSHOTDIR=${WORKDIR}/../snapshots
export BASEROOTIMG=${SNAPSHOTDIR}/rootfs.ext4
export SNAPSHOT_FILE=${SNAPSHOTDIR}/snapshot_file.latest
export SNAPSHOT_MEM=${SNAPSHOTDIR}/snapshot_mem.latest


function run_experiment() {
    local n=${1:-10}

    # initialize snapshotting system
    fc_disk_setup ${SNAPSHOTDIR} ${BASEROOTIMG}

    # create snapshot images (to be replaced by thin pools)
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_disk_provision ${fc_dir} ${vmno}
    done
    local end_time=$(date +%s%N)
    local storage_provision=$(((end_time-start_time)/n/1000))

    # start firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_microvm_create ${fc_dir}
    done
    local end_time=$(date +%s%N)
    local fc_create=$(((end_time-start_time)/n/1000))

    # resume firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        local fc_thinvolume=/dev/dm-$((vmno+100))
        fc_microvm_resume ${fc_dir} ${SNAPSHOT_FILE} ${SNAPSHOT_MEM} ${fc_thinvolume}
    done
    local end_time=$(date +%s%N)
    local fc_resume=$(((end_time-start_time)/n/1000))

    # wait for firecrackers to finish processing
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_microvm_wait ${fc_dir}
    done
    local end_time=$(date +%s%N)
    local fc_wait=$(((end_time-start_time)/n/1000))

    # destroy firecrackers
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_microvm_destroy ${fc_dir}
    done
    local end_time=$(date +%s%N)
    local fc_destroy=$(((end_time-start_time)/n/1000))

    # destroy overlays

    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_disk_deprovision ${fc_dir} ${vmno}
    done
    local end_time=$(date +%s%N)
    local storage_destroy=$(((end_time-start_time)/n/1000))

    # final cleanup
    fc_disk_destroy ${SNAPSHOTDIR}
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        rm -rf ${fc_dir}
    done

    printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%s|\n" $n ${storage_provision} ${fc_create} ${fc_resume} ${fc_wait} ${fc_destroy} ${storage_destroy} "*"

}

{
echo "firecracker creation and deletion latency test"
echo "date: ${RUNDATE}"
echo ""
printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|*|\n" N stor_prov fc_crt fc_resume fc_wait fc_del stor_del
printf "|------|----------|----------|----------|----------|----------|----------|-|\n"
for n in 10 30 90
#for n in 1000 3000 9000
do
    run_experiment ${n}
done
} | tee ${OUTFILE}

echo ""
echo "latencytest: results saved to ${OUTFILE}"
