#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

. ${WORKDIR}/tp2.sh

fc_disk_finalize ${WORKDIR}/../snapshots
fc_disk_setup ${WORKDIR}/../snapshots


for t in `seq 1 5`
do
    echo -n "Provision test $t: "
    fc_disk_provision 5
    if test -b /dev/dm-105
    then
        echo "PASS"
    else
        echo "FAILED"
    fi
    
    echo -n "Deprovision test $t: "
    fc_disk_deprovision 5
    if test -b /dev/dm-105
    then
        echo "FAILED"
    else
        echo "PASS"
    fi
done

if true
then
    n=100
    echo -n "Provisioning timing ($n tries): "
    start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_disk_provision ${vmno}
    done
    end_time=$(date +%s%N)
    storage_provision=$(((end_time-start_time)/n/1000))
    echo "${storage_provision} usec/item"
        
    echo -n "Deprovisioning timing: "
    start_time=$(date +%s%N)
    for vmno in `seq 1 ${n}`
    do
        fc_disk_deprovision ${vmno}
    done    
    end_time=$(date +%s%N)
    storage_destroy=$(((end_time-start_time)/n/1000))
    echo "${storage_destroy} usec/item"
fi



fc_disk_finalize ${WORKDIR}/../snapshots
