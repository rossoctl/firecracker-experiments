#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

. ${WORKDIR}/../tp2/tp2.sh
. ${WORKDIR}/../microvm/microvm.sh

export SNAPSHOTDIR=${WORKDIR}/../snapshots
export BASEROOTIMG=${SNAPSHOTDIR}/rootfs.ext4
export SNAPSHOT_FILE=${SNAPSHOTDIR}/snapshot_file.latest
export SNAPSHOT_MEM=${SNAPSHOTDIR}/snapshot_mem.latest


function run_experiment() {
    local n=${1:-10}

    # initialize snapshotting system
    fc_tp2_setup ${SNAPSHOTDIR} ${BASEROOTIMG}

    # create snapshot images (to be replaced by thin pools)
    local start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        fc_tp2_provision ${fc_dir} ${vmno}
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
        fc_tp2_deprovision ${vmno}
    done    
    local end_time=$(date +%s%N)
    local storage_destroy=$(((end_time-start_time)/n/1000))

    # final cleanup
    fc_tp2_destroy ${SNAPSHOTDIR}
    for vmno in `seq 1 ${n}`
    do
        local fc_dir=${SNAPSHOTDIR}/temp-${vmno}
        rm -rf ${fc_dir}
    done
    
    printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%s|\n" $n ${storage_provision} ${fc_create} ${fc_resume} ${fc_wait} ${fc_destroy} ${storage_destroy} "*"
    
}



#n=${1:-10}
echo "firecracker creation and deletion latency test: $n repetitions"
echo ""
printf "|%6.6s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|%10.10s|*|\n" N stor_prov fc_crt fc_resume fc_wait dc_del stor_del
printf "|------|----------|----------|----------|----------|----------|----------|-|\n"
run_experiment ${n}

run_experiment 10
run_experiment 30
run_experiment 100
run_experiment 300
run_experiment 1000
run_experiment 3000
run_experiment 9000
